//
//  LockedCaptureView.swift
//  root2 basic
//
//  The extension's scene while the device is locked: a shutter button,
//  hardware-button capture support, and a handoff to the main app.
//

import AVFoundation
import AVKit
import LockedCameraCapture
import SwiftUI

struct LockedCaptureView: View {

    private let session: LockedCameraCaptureSession

    @State private var controller: LockedCaptureController
    @State private var statusMessage: String?
    @State private var isCapturing = false

    init(session: LockedCameraCaptureSession) {
        self.session = session
        _controller = State(initialValue: LockedCaptureController(session: session))
    }

    var body: some View {
        VStack(spacing: 20) {
            Spacer()

            Text("root2 basic")
                .font(.headline)

            if let statusMessage {
                Text(statusMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }

            Spacer()

            Button {
                capture()
            } label: {
                Text("Capture")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
            }
            .buttonBorderShape(.capsule)
            .buttonStyle(.borderedProminent)
            .disabled(isCapturing)
            .padding(.horizontal, 40)

            Button("Open in root2 basic") {
                openApp()
            }
            .padding(.bottom, 30)
        }
        // Camera Control / hardware button presses also fire the shutter,
        // matching the main app.
        .onCameraCaptureEvent(isEnabled: !isCapturing) { event in
            if event.phase == .ended {
                capture()
            }
        }
    }

    // MARK: - Actions

    private func capture() {
        guard !isCapturing else { return }
        isCapturing = true
        statusMessage = nil
        Task {
            do {
                try await controller.capturePhoto()
                statusMessage = "Captured."
            } catch {
                statusMessage = error.localizedDescription
            }
            isCapturing = false
        }
    }

    private func openApp() {
        Task {
            do {
                let activity = NSUserActivity(activityType: NSUserActivityTypeLockedCameraCapture)
                try await session.openApplication(for: activity)
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Capture controller

/// A barebones ProRAW capture pipeline for the extension: the wide camera at
/// its maximum resolution, Apple ProRAW flattened to DNG and stored in the
/// session's content directory. The system copies that directory into the main
/// app's container, which saves the photo to the photo library.
@MainActor
final class LockedCaptureController: NSObject, AVCapturePhotoCaptureDelegate {

    enum CaptureError: LocalizedError {
        case noCamera
        case noProRAW

        var errorDescription: String? {
            switch self {
            case .noCamera: "No back camera was found."
            case .noProRAW: "Apple ProRAW is not available on this camera."
            }
        }
    }

    private let session: LockedCameraCaptureSession
    private let captureSession = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()
    private var device: AVCaptureDevice?
    private var isConfigured = false

    init(session: LockedCameraCaptureSession) {
        self.session = session
    }

    /// Captures one ProRAW photo at the sensor's maximum resolution and
    /// writes it to the session content directory.
    func capturePhoto() async throws {
        try configureIfNeeded()

        // Apple ProRAW is the only format this app shoots.
        guard let rawType = photoOutput.availableRawPhotoPixelFormatTypes.first(where: {
            AVCapturePhotoOutput.isAppleProRAWPixelFormat($0)
        }) else {
            throw CaptureError.noProRAW
        }

        let settings = AVCapturePhotoSettings(rawPixelFormatType: rawType)
        // Quality prioritization unlocks the sensor's full-resolution readout.
        settings.photoQualityPrioritization = .quality
        settings.flashMode = .off
        // Ask for the sensor's maximum resolution for this capture.
        if let device,
           let dimensions = device.activeFormat.supportedMaxPhotoDimensions
               .max(by: { ($0.width * $0.height) < ($1.width * $1.height) }) {
            settings.maxPhotoDimensions = dimensions
        }

        let data = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            // Store the continuation before starting the capture so the
            // delegate can never fire before it is stored.
            self.pendingContinuation = continuation
            photoOutput.capturePhoto(with: settings, delegate: self)
        }

        // A unique name per capture: the session content directory can survive
        // across extension relaunches, so a counter would overwrite earlier
        // files and hand the app duplicates.
        let url = session.sessionContentURL
            .appendingPathComponent("capture-\(UUID().uuidString).dng")
        try data.write(to: url, options: .atomic)
    }

    // MARK: - Session setup

    private func configureIfNeeded() throws {
        guard !isConfigured else { return }

        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera],
            mediaType: .video,
            position: .back
        )
        guard let device = discovery.devices.first,
              let input = try? AVCaptureDeviceInput(device: device) else {
            throw CaptureError.noCamera
        }

        captureSession.beginConfiguration()
        captureSession.sessionPreset = .photo
        guard captureSession.canAddInput(input), captureSession.canAddOutput(photoOutput) else {
            captureSession.commitConfiguration()
            throw CaptureError.noCamera
        }
        captureSession.addInput(input)
        captureSession.addOutput(photoOutput)
        // Shoot only Apple ProRAW. Quality prioritization unlocks the sensor's
        // full-resolution readout; the dimensions request is re-applied after
        // the configuration commits, once the format list has settled.
        photoOutput.maxPhotoQualityPrioritization = .quality
        photoOutput.isAppleProRAWEnabled = photoOutput.isAppleProRAWSupported
        captureSession.commitConfiguration()
        if let dimensions = device.activeFormat.supportedMaxPhotoDimensions
            .max(by: { ($0.width * $0.height) < ($1.width * $1.height) }) {
            photoOutput.maxPhotoDimensions = dimensions
        }

        self.device = device
        isConfigured = true
        let sessionToRun = captureSession
        Task.detached { sessionToRun.startRunning() }
    }

    // MARK: - AVCapturePhotoCaptureDelegate

    private nonisolated(unsafe) var pendingContinuation: CheckedContinuation<Data, Error>?

    nonisolated func photoOutput(_ output: AVCapturePhotoOutput,
                                 didFinishProcessingPhoto photo: AVCapturePhoto,
                                 error: (any Error)?) {
        let continuation = pendingContinuation
        pendingContinuation = nil
        guard let continuation else { return }

        if let error {
            continuation.resume(throwing: error)
            return
        }
        // Flatten to DNG: strip the embedded thumbnail and keep lossless
        // compression at the sensor's max bit depth.
        let customizer = BarebonesRAWCustomizer()
        guard let data = photo.fileDataRepresentation(with: customizer) else {
            continuation.resume(throwing: CaptureError.noProRAW)
            return
        }
        continuation.resume(returning: data)
    }
}

/// Strips optional extras when flattening a capture to DNG while leaving
/// calibration/color metadata intact so decoders can read the RAW image.
/// Non-isolated: the capture delegate calls it on a background queue.
private nonisolated final class BarebonesRAWCustomizer: NSObject, AVCapturePhotoFileDataRepresentationCustomizer {

    func replacementEmbeddedThumbnailPixelBuffer(
        withPhotoFormat replacementEmbeddedThumbnailPhotoFormatOut: AutoreleasingUnsafeMutablePointer<NSDictionary?>,
        for photo: AVCapturePhoto
    ) -> Unmanaged<CVPixelBuffer>? {
        replacementEmbeddedThumbnailPhotoFormatOut.pointee = nil
        return nil
    }

    func replacementAppleProRAWCompressionSettings(
        for photo: AVCapturePhoto,
        defaultSettings: [String: Any],
        maximumBitDepth: Int
    ) -> [String: Any] {
        var settings = defaultSettings
        settings[AVVideoQualityKey] = 1.0 // lossless
        settings[AVVideoAppleProRAWBitDepthKey] = maximumBitDepth
        return settings
    }
}
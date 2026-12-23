//
//  CameraManager.swift
//  root2 basic
//
//  Owns the AVCaptureSession, shoots Apple ProRAW photos at the highest
//  resolution the sensor supports, and saves them to the photo library.
//

import AVFoundation
import Photos
import Combine

/// A selectable lens: a physical device, or a "virtual" lens made by
/// cropping a physical one to reach a longer 35mm-equivalent focal length.
struct LensOption: Identifiable {
    let device: AVCaptureDevice   // the sensor the image comes from
    let focalLength: Int          // 35mm-equivalent label
    let zoomFactor: CGFloat       // 1.0 for a physical lens
    /// A physical device can have the same nominal focal length as another
    /// device, so the focal-length label alone is not a stable SwiftUI ID.
    var id: String { "\(device.uniqueID)-\(zoomFactor)" }
    var isVirtual: Bool { zoomFactor > 1.001 }
}

@MainActor
final class CameraManager: NSObject, ObservableObject {

    // MARK: - Published state

    /// The selectable lenses, sorted by focal length: physical sensors plus
    /// virtual 35mm/70mm crops of the wide lens.
    @Published private(set) var lenses: [LensOption] = []
    @Published var selectedLensIndex = 0
    @Published var didSave = false
    @Published private(set) var statusMessage: String?
    @Published private(set) var session: AVCaptureSession?
    @Published private(set) var isAuthorized = false
    /// Briefly true right after the shutter fires — drives the viewfinder pulse.
    @Published private(set) var isCapturing = false
    /// Covers the complete capture and save operation, not just the shutter
    /// animation. Keeping this published prevents a failed save from leaving
    /// the shutter visually disabled.
    @Published private(set) var isProcessing = false
    /// The DNG compression quality for captures — lossless by default.
    @Published var photoQuality = PhotoQuality.lossless
    /// The photo resolutions the selected lens reports, largest first.
    @Published private(set) var resolutionTiers: [CMVideoDimensions] = []
    /// Index into `resolutionTiers` for the next capture — 0 is the largest.
    @Published var selectedResolutionIndex = 0

    private let photoOutput = AVCapturePhotoOutput()
    /// Cached inputs so switching lenses doesn't pay device-input setup cost.
    private var lensInputs: [ObjectIdentifier: AVCaptureDeviceInput] = [:]
    /// The customizer for the in-flight capture. The delegate callback runs on
    /// a background queue, so it is built on the main actor when the shutter
    /// fires and consumed there.
    nonisolated(unsafe) private var pendingRAWCustomizer: BarebonesRAWCustomizer?

    // MARK: - Camera permission

    /// Asks for camera permission (if needed) and configures the session.
    func prepare() {
        isAuthorized = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configure()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                Task { @MainActor in
                    self.isAuthorized = granted
                    if granted { self.configure() }
                }
            }
        default:
            break // denied — the UI shows a message
        }
    }

    /// Resumes the preview after the app returns to the foreground.
    func startSession() {
        guard let session, isAuthorized, !session.isRunning else { return }
        Task.detached { session.startRunning() }
    }

    /// Releases the camera while the app is inactive or off screen.
    func stopSession() {
        guard let session, session.isRunning else { return }
        Task.detached { session.stopRunning() }
    }

    func clearStatusMessage(_ message: String) {
        guard statusMessage == message else { return }
        statusMessage = nil
    }

    // MARK: - Session setup

    private func configure() {
        guard session == nil else {
            startSession()
            return
        }

        // Discover the built-in lenses.
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInUltraWideCamera, .builtInWideAngleCamera, .builtInTelephotoCamera],
            mediaType: .video,
            position: .back
        )

        var options = discovery.devices.map {
            LensOption(device: $0, focalLength: focalLength(of: $0), zoomFactor: 1)
        }
        lenses = options.sorted { $0.focalLength < $1.focalLength }

        guard !lenses.isEmpty else {
            statusMessage = "No supported back camera was found."
            return
        }

        // Pre-create every lens' input so switching is as cheap as possible.
        for option in lenses { _ = input(for: option.device) }

        let session = AVCaptureSession()
        session.beginConfiguration()
        session.sessionPreset = .photo

        if let input = input(for: lenses[defaultLensIndex].device), session.canAddInput(input) {
            session.addInput(input)
        }
        if session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
            // Quality prioritization is what unlocks the sensor's full-resolution
            // readout (48MP on 48MP-sensor iPhones) — the .speed path stays on
            // the fast, binned low-resolution readout. ProRAW stays scene-referred
            // RAW either way.
            photoOutput.maxPhotoQualityPrioritization = .quality
            if photoOutput.isContentAwareDistortionCorrectionSupported {
                photoOutput.isContentAwareDistortionCorrectionEnabled = false
            }
            if #available(iOS 17.0, *) {
                if photoOutput.isAutoDeferredPhotoDeliverySupported {
                    photoOutput.isAutoDeferredPhotoDeliveryEnabled = false
                }
                if photoOutput.isResponsiveCaptureSupported {
                    photoOutput.isResponsiveCaptureEnabled = false
                }
                if photoOutput.isZeroShutterLagSupported {
                    photoOutput.isZeroShutterLagEnabled = false
                }
            }
            // Apple ProRAW is the only capture format this app shoots. Enable it
            // inside the initial configuration block so the session commits once
            // with ProRAW ready before startRunning().
            enableProRAWIfSupported()
        }

        session.commitConfiguration()
        // Re-check after commit in case isAppleProRAWSupported updates late.
        enableProRAWIfSupported()
        // The sensor's supported-dimensions list can settle only after the
        // configuration commits and ProRAW is on. Request the maximum resolution
        // again now, before the session starts — the output-level maximum caps
        // every capture.
        applyMaxPhotoDimensions(for: lenses[defaultLensIndex].device)
        updateResolutionTiers(for: lenses[defaultLensIndex].device)
        disableDeviceProcessing(on: lenses[defaultLensIndex].device)
        logLensCapabilities()

        // Virtual lenses are centered digital crops of the wide lens. ProRAW's
        // rules allow zoom, so the crop survives into the captured file.
        if let wide = discovery.devices.first(where: { $0.deviceType == .builtInWideAngleCamera }) {
            let base = focalLength(of: wide)
            let maximumZoom = wide.activeFormat.videoMaxZoomFactor
            for focal in [35, 70] where !options.contains(where: { $0.focalLength == focal }) {
                let zoom = CGFloat(focal) / CGFloat(base)
                guard zoom <= maximumZoom else { continue }
                options.append(LensOption(device: wide, focalLength: focal, zoomFactor: zoom))
            }
        }

        lenses = options.sorted { $0.focalLength < $1.focalLength }
        selectedLensIndex = defaultLensIndex
        self.session = session

        startSession()
    }

    /// The lens we start on — the physical wide lens if available, else the first.
    private var defaultLensIndex: Int {
        lenses.firstIndex { !$0.isVirtual && $0.device.deviceType == .builtInWideAngleCamera } ?? 0
    }

    /// Returns (and caches) the input for a lens.
    private func input(for lens: AVCaptureDevice) -> AVCaptureDeviceInput? {
        if let cached = lensInputs[ObjectIdentifier(lens)] { return cached }
        guard let input = try? AVCaptureDeviceInput(device: lens) else { return nil }
        lensInputs[ObjectIdentifier(lens)] = input
        return input
    }

    // MARK: - Lens switching

    /// The 35mm-equivalent focal length shown on the lens buttons.
    func focalLength(of lens: AVCaptureDevice) -> Int {
        if #available(iOS 26.0, *) {
            return Int(lens.nominalFocalLengthIn35mmFilm)
        }
        // Fallback: rough 35mm-equivalent guesses per device type.
        switch lens.deviceType {
        case .builtInUltraWideCamera: return 13
        case .builtInTelephotoCamera: return 77
        default: return 24
        }
    }

    /// Switches to a lens: swaps the session input if the sensor changes,
    /// then applies the lens' zoom (virtual lenses are crops of their base).
    func selectLens(at index: Int) {
        guard let session,
              lenses.indices.contains(index),
              index != selectedLensIndex else { return }

        let option = lenses[index]

        // Only reconfigure the session when the sensor itself changes —
        // moving between virtual lenses of the same sensor is instant.
        if currentVideoDevice != option.device,
           let input = input(for: option.device) {
            var switched = false
            session.beginConfiguration()
            let currentInputs = session.inputs.compactMap { $0 as? AVCaptureDeviceInput }
            for current in currentInputs
            where current.device.hasMediaType(.video) {
                session.removeInput(current)
            }
            if session.canAddInput(input) {
                session.addInput(input)
                // The new sensor may support a different maximum resolution.
                applyMaxPhotoDimensions(for: option.device)
                switched = true
            } else {
                // Never leave a running preview without an input if a device
                // becomes unavailable during a lens switch.
                for current in currentInputs where session.canAddInput(current) {
                    session.addInput(current)
                }
            }
            // Removing/swapping video inputs can reset isAppleProRAWEnabled.
            enableProRAWIfSupported()
            session.commitConfiguration()
            // Re-check after commit in case isAppleProRAWSupported updates late.
            enableProRAWIfSupported()
            // Re-request the new sensor's maximum resolution after the swap.
            applyMaxPhotoDimensions(for: option.device)
            updateResolutionTiers(for: option.device)
            guard switched else { return }
        }

        disableDeviceProcessing(on: option.device)
        applyZoom(option.zoomFactor, to: option.device)
        selectedLensIndex = index
    }
    // MARK: Focusing
    private var videoDevice: AVCaptureDevice?
    // Keep a reference to your preview layer to convert coordinates accurately
    var previewLayer: AVCaptureVideoPreviewLayer?

    func focus(at point: CGPoint) {
        guard let device = videoDevice,
              let previewLayer = previewLayer else { return }
        
        // Convert UI point to normalized camera sensor point (0,0 top-left to 1,1 bottom-right)
        let focusPoint = previewLayer.captureDevicePointConverted(fromLayerPoint: point)
        
        do {
            try device.lockForConfiguration()
            
            if device.isFocusPointOfInterestSupported && device.isFocusModeSupported(.autoFocus) {
                device.focusPointOfInterest = focusPoint
                device.focusMode = .autoFocus
            }
            
            if device.isExposurePointOfInterestSupported && device.isExposureModeSupported(.autoExpose) {
                device.exposurePointOfInterest = focusPoint
                device.exposureMode = .autoExpose
            }
            
            device.unlockForConfiguration()
        } catch {
            print("Failed to lock device for focus configuration: \(error)")
        }
    }

    /// The device currently feeding the session, if any.
    private var currentVideoDevice: AVCaptureDevice? {
        session?.inputs
            .compactMap { ($0 as? AVCaptureDeviceInput)?.device }
            .first
    }

    /// Lets the photo output deliver images up to the sensor's maximum
    /// resolution. The output-level maximum caps every capture.
    private func applyMaxPhotoDimensions(for device: AVCaptureDevice) {
        guard let dimensions = CameraManager.largestPhotoDimensions(for: device) else { return }
        photoOutput.maxPhotoDimensions = dimensions
    }

    /// The largest photo resolution the device's active format supports.
    private static func largestPhotoDimensions(for device: AVCaptureDevice) -> CMVideoDimensions? {
        device.activeFormat.supportedMaxPhotoDimensions
            .max { ($0.width * $0.height) < ($1.width * $1.height) }
    }

    /// The device's supported photo resolutions, largest first, minus the
    /// sizes Apple ProRAW cannot service. The SDK singles out 24MP
    /// (5712×4284) as a processed-image size — requesting it with a RAW pixel
    /// format silently downgrades, so the tier list omits it.
    private static func sortedTiers(for device: AVCaptureDevice) -> [CMVideoDimensions] {
        device.activeFormat.supportedMaxPhotoDimensions
            .filter { !($0.width == 5712 && $0.height == 4284) }
            .sorted { pixels($0) > pixels($1) }
    }

    /// A resolution's pixel count.
    private static func pixels(_ dimensions: CMVideoDimensions) -> Int {
        Int(dimensions.width) * Int(dimensions.height)
    }

    /// Refreshes the resolution tiers for the UI and clamps the selection.
    private func updateResolutionTiers(for device: AVCaptureDevice) {
        resolutionTiers = CameraManager.sortedTiers(for: device)
        if selectedResolutionIndex >= resolutionTiers.count {
            selectedResolutionIndex = 0
        }
    }

    /// Prints what each lens can do, to diagnose resolution on-device. The
    /// active format may lag until a lens is first activated as the session
    /// input, so report the largest dimensions any of the lens's formats
    /// offers — its true capability.
    private func logLensCapabilities() {
        for option in lenses {
            let largest = option.device.formats
                .flatMap { $0.supportedMaxPhotoDimensions }
                .max { CameraManager.pixels($0) < CameraManager.pixels($1) }
            let label = largest.map {
                "\($0.width)x\($0.height)/\($0.width * $0.height / 1_000_000)MP"
            } ?? "none"
            print("[root2] \(option.focalLength)mm \(option.device.deviceType.rawValue): "
                + "maxPhoto=\(label) "
                + "proRAW supported=\(photoOutput.isAppleProRAWSupported) enabled=\(photoOutput.isAppleProRAWEnabled)")
        }
        print("[root2] output max=\(photoOutput.maxPhotoDimensions.width)x\(photoOutput.maxPhotoDimensions.height) "
            + "quality=\(photoOutput.maxPhotoQualityPrioritization.rawValue) "
            + "rawTypes=\(photoOutput.availableRawPhotoPixelFormatTypes)")
    }

    /// Sets the device's zoom factor — virtual lenses are centered crops.
    private func applyZoom(_ factor: CGFloat, to device: AVCaptureDevice) {
        do {
            try device.lockForConfiguration()
            let upper = max(device.activeFormat.videoMaxZoomFactor, 1)
            device.videoZoomFactor = min(max(factor, 1), upper)
            device.unlockForConfiguration()
        } catch {
            // Device busy — the next selection will retry.
        }
    }

    /// Turns off optional device-level image processing (HDR, global tone
    /// mapping, and geometric distortion correction) when supported.
    private func disableDeviceProcessing(on device: AVCaptureDevice) {
        do {
            try device.lockForConfiguration()
            if device.activeFormat.isVideoHDRSupported {
                device.automaticallyAdjustsVideoHDREnabled = false
                device.isVideoHDREnabled = false
            }
            if device.activeFormat.isGlobalToneMappingSupported {
                device.isGlobalToneMappingEnabled = false
            }
            if device.isGeometricDistortionCorrectionSupported {
                device.isGeometricDistortionCorrectionEnabled = false
            }
            device.unlockForConfiguration()
        } catch {
            // Device busy — leave current configuration.
        }
    }

    /// Enables Apple ProRAW whenever the current session configuration supports
    /// it. Removing or swapping video inputs can reset this flag.
    private func enableProRAWIfSupported() {
        guard photoOutput.isAppleProRAWSupported, !photoOutput.isAppleProRAWEnabled else { return }
        photoOutput.isAppleProRAWEnabled = true
    }

    // MARK: - Capture

    var isReady: Bool { session != nil && !isProcessing }

    /// Cycles to the next resolution tier of the selected lens.
    func cycleResolution() {
        guard !resolutionTiers.isEmpty else { return }
        selectedResolutionIndex = (selectedResolutionIndex + 1) % resolutionTiers.count
    }

    /// The resolution the next capture will request for the selected lens.
    var selectedResolution: CMVideoDimensions? {
        guard lenses.indices.contains(selectedLensIndex) else { return nil }
        let tiers = CameraManager.sortedTiers(for: lenses[selectedLensIndex].device)
        guard !tiers.isEmpty else { return nil }
        return tiers[min(selectedResolutionIndex, tiers.count - 1)]
    }

    /// Megapixels of the selected resolution — the resolution button's label.
    var selectedResolutionMP: Int {
        guard let dimensions = selectedResolution else { return 0 }
        return CameraManager.pixels(dimensions) / 1_000_000
    }

    /// Captures a ProRAW photo at the selected resolution and saves
    /// it as a DNG to the photo library.
    func capturePhoto() {
        guard isReady, lenses.indices.contains(selectedLensIndex) else { return }

        let option = lenses[selectedLensIndex]

        // Apple ProRAW is the only format this app shoots. Its rules allow the
        // digital crop that virtual lenses rely on and carry the sensor's data.
        let rawType = photoOutput.availableRawPhotoPixelFormatTypes.first {
            AVCapturePhotoOutput.isAppleProRAWPixelFormat($0)
        }
        guard let rawType else {
            statusMessage = "Apple ProRAW is not available on this camera."
            return
        }

        isProcessing = true
        didSave = false
        statusMessage = nil

        // The output-level maximum caps every capture — keep it at the sensor's
        // ceiling so switching resolution tiers never reconfigures the session.
        let ceiling = CameraManager.largestPhotoDimensions(for: option.device)
        if let ceiling, session != nil,
           photoOutput.maxPhotoDimensions.width != ceiling.width
            || photoOutput.maxPhotoDimensions.height != ceiling.height {
            session!.beginConfiguration()
            photoOutput.maxPhotoDimensions = ceiling
            session!.commitConfiguration()
        }

        // The selected tier for this capture.
        let requested = selectedResolution ?? ceiling

        // Pulse the viewfinder like a pressed button.
        isCapturing = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.2))
            isCapturing = false
        }

        let settings = AVCapturePhotoSettings(rawPixelFormatType: rawType)
        // Quality prioritization unlocks the sensor's full-resolution readout.
        settings.photoQualityPrioritization = .quality
        settings.flashMode = .off
        // Ask for the selected resolution tier for this capture.
        if let dimensions = requested {
            settings.maxPhotoDimensions = dimensions
        }
        pendingRAWCustomizer = BarebonesRAWCustomizer(quality: photoQuality)
        print("[root2] capture: lens=\(option.focalLength)mm virtual=\(option.isVirtual) "
            + "requested=\(requested.map { "\(Int($0.width))x\(Int($0.height))" } ?? "nil") "
            + "outputMax=\(photoOutput.maxPhotoDimensions.width)x\(photoOutput.maxPhotoDimensions.height) "
            + "rawType=\(rawType) "
              + "photoQuality=\(photoQuality.value)")
        photoOutput.capturePhoto(with: settings, delegate: self)
    }

    // MARK: - Saving

    private func save(_ data: Data) {
        Task {
            var status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
            if status == .notDetermined {
                status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            }
            guard status == .authorized || status == .limited else {
                isProcessing = false
                statusMessage = "Photo Library access is needed to save photos."
                return
            }

            let result: Result<Bool, Error> = await withCheckedContinuation { continuation in
                PHPhotoLibrary.shared().performChanges {
                    let request = PHAssetCreationRequest.forAsset()
                    request.addResource(with: .photo, data: data, options: nil)
                } completionHandler: { success, error in
                    if let error {
                        continuation.resume(returning: .failure(error))
                    } else {
                        continuation.resume(returning: .success(success))
                    }
                }
            }

            isProcessing = false
            switch result {
            case .success(true):
                didSave = true
            case .success:
                didSave = false
                statusMessage = "Couldn’t save the photo."
            case .failure(let error):
                didSave = false
                statusMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - AVCapturePhotoCaptureDelegate

extension CameraManager: AVCapturePhotoCaptureDelegate {

    nonisolated func photoOutput(_ output: AVCapturePhotoOutput,
                                 didFinishProcessingPhoto photo: AVCapturePhoto,
                                 error: (any Error)?) {
        let resolved = photo.resolvedSettings
        print("[root2] resolved: photo=\(resolved.photoDimensions.width)x\(resolved.photoDimensions.height) "
            + "raw=\(resolved.rawPhotoDimensions.width)x\(resolved.rawPhotoDimensions.height)")
        // A ProRAW capture flattens to DNG data. Keep the system's small
        // embedded preview; compression follows the chosen quality.
        let customizer = pendingRAWCustomizer ?? BarebonesRAWCustomizer(quality: .lossless)
        pendingRAWCustomizer = nil
        guard error == nil, let data = photo.fileDataRepresentation(with: customizer) else {
            Task { @MainActor in
                self.isProcessing = false
                self.statusMessage = error?.localizedDescription ?? "Couldn’t process the RAW photo."
            }
            return
        }
        Task { @MainActor in
            self.save(data)
        }
    }
}

/// Keeps the flattened DNG lean: the system's small embedded JPEG preview is
/// preserved (not implemented = kept, so Photos renders the grid without
/// demosaicing the full image), while the RAW data is compressed at the chosen
/// quality and the sensor's max bit depth.
/// Non-isolated: the capture delegate calls it on a background queue.
private nonisolated final class BarebonesRAWCustomizer: NSObject, AVCapturePhotoFileDataRepresentationCustomizer {

    /// 1.0 is lossless; lower values trade fidelity for file size.
    private let qualityValue: Double

    init(quality: PhotoQuality) {
        self.qualityValue = quality.value
        super.init()
    }

    func replacementAppleProRAWCompressionSettings(
        for photo: AVCapturePhoto,
        defaultSettings: [String: Any],
        maximumBitDepth: Int
    ) -> [String: Any] {
        var settings = defaultSettings
        settings[AVVideoQualityKey] = qualityValue
        settings[AVVideoAppleProRAWBitDepthKey] = maximumBitDepth
        return settings
    }
}

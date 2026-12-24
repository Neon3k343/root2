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
import CoreImage
import CoreLocation
import CoreMotion
import ImageIO
import UIKit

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
    @Published var photoQuality = PhotoQuality.high
    /// The photo resolutions the selected lens reports, largest first.
    @Published private(set) var resolutionTiers: [CMVideoDimensions] = []
    /// Index into `resolutionTiers` for the next capture — 0 is the largest.
    @Published var selectedResolutionIndex = 0
    /// Captures single-frame Bayer RAW and develops it via `CIRAWFilter`
    /// with minimal processing when enabled.
    @Published var isNaturalProcessing = false {
        didSet {
            if !isNaturalProcessing {
                isNaturalPreview = false
                livePreviewImage = nil
                cachedLiveLUTName = nil
                cachedLiveCube = nil
            }
            if isNaturalProcessing,
               lenses.indices.contains(selectedLensIndex),
               lenses[selectedLensIndex].isVirtual {
                selectLens(at: defaultLensIndex)
            }
        }
    }
    /// Whether the LUT-graded live view is shown over the camera preview.
    @Published var isNaturalPreview = false {
        didSet {
            if !isNaturalPreview { livePreviewImage = nil }
        }
    }
    /// Optional `.cube` filename (without extension) in the app bundle to apply
    /// automatically as a 3D LUT during development.
    @Published var selectedLUTName: String? = "LClassic Neo Gold 200"
    /// Whether to save geolocation (GPS) data into the metadata of captured photos.
    @Published var saveGeoLocation = true {
        didSet {
            guard saveGeoLocation != oldValue else { return }
            if saveGeoLocation {
                startLocationUpdates()
            } else {
                locationManager.stopUpdatingLocation()
                currentLocation = nil
            }
        }
    }

    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let livePreviewQueue = DispatchQueue(label: "root2.live-lut-preview", qos: .userInitiated)
    private var liveVideoDelegate: LiveLUTVideoDelegate?
    private let liveCIContext = CIContext(options: [.priorityRequestLow: true])
    private var cachedLiveLUTName: String?
    private var cachedLiveCube: (dimension: Int, data: Data)?
    private var lastLiveFrameTime: CFTimeInterval = 0
    @Published private(set) var livePreviewImage: CGImage?
    /// Cached inputs so switching lenses doesn't pay device-input setup cost.
    private var lensInputs: [ObjectIdentifier: AVCaptureDeviceInput] = [:]
    /// The customizer for the in-flight capture. The delegate callback runs on
    /// a background queue, so it is built on the main actor when the shutter
    /// fires and consumed there.
    nonisolated(unsafe) private var pendingRAWCustomizer: BarebonesRAWCustomizer?
    nonisolated(unsafe) private var pendingNaturalCapture = false
    private let motionManager = CMMotionManager()
    private let locationManager = CLLocationManager()
    private var currentLocation: CLLocation?
    private var filteredAccX: Double = 0
    private var filteredAccY: Double = -1
    @Published private(set) var physicalRotationAngle: CGFloat = 90
    /// UI rotation (degrees) to keep the horizon level aligned with the physical device orientation.
    var levelBaseRotation: Double {
        switch physicalRotationAngle {
        case 0: return 90
        case 180: return -90
        case 270: return 180
        default: return 0
        }
    }
    /// Signed tilt offset from the nearest 90° horizon, in degrees.
    @Published private(set) var levelAngleDegrees: Double = 0
    /// True when within 1° of level (releases past 1.2° to avoid flickering).
    @Published private(set) var isLevelSnapped = false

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
        startMotionUpdates()
        startLocationUpdates()
        guard let session, isAuthorized, !session.isRunning else { return }
        Task.detached { session.startRunning() }
    }

    /// Releases the camera while the app is inactive or off screen.
    func stopSession() {
        motionManager.stopAccelerometerUpdates()
        locationManager.stopUpdatingLocation()
        guard let session, session.isRunning else { return }
        Task.detached { session.stopRunning() }
    }

    private func startLocationUpdates() {
        guard saveGeoLocation else { return }
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBest
        switch locationManager.authorizationStatus {
        case .notDetermined:
            locationManager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            locationManager.startUpdatingLocation()
        default:
            break
        }
    }

    private func startMotionUpdates() {
        guard motionManager.isAccelerometerAvailable, !motionManager.isAccelerometerActive else { return }
        motionManager.accelerometerUpdateInterval = 0.05
        motionManager.startAccelerometerUpdates(to: .main) { [weak self] data, _ in
            guard let self, let acc = data?.acceleration else { return }
            let alpha = 0.2
            self.filteredAccX += alpha * (acc.x - self.filteredAccX)
            self.filteredAccY += alpha * (acc.y - self.filteredAccY)
            let ax = self.filteredAccX
            let ay = self.filteredAccY

            if abs(ax) > abs(ay) {
                self.physicalRotationAngle = ax < 0 ? 0 : 180
            } else {
                self.physicalRotationAngle = ay < 0 ? 90 : 270
            }

            // Angle in degrees relative to the nearest cardinal orientation.
            let rawAngle = atan2(ax, -ay) * 180.0 / .pi
            let nearest = (rawAngle / 90.0).rounded() * 90.0
            let offset = rawAngle - nearest
            self.levelAngleDegrees = offset
            if self.isLevelSnapped {
                if abs(offset) > 0.5 { self.isLevelSnapped = false }
            } else {
                if abs(offset) <= 0.25 { self.isLevelSnapped = true }
            }
        }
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
        if session.canAddOutput(videoOutput) {
            videoOutput.alwaysDiscardsLateVideoFrames = true
            videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            let delegate = LiveLUTVideoDelegate { [weak self] buffer in
                var copy: CMSampleBuffer?
                guard CMSampleBufferCreateCopy(allocator: kCFAllocatorDefault, sampleBuffer: buffer,
                                               sampleBufferOut: &copy) == noErr, let copy else { return }
                Task { @MainActor in
                    guard let self, let image = self.processLiveFrame(copy) else { return }
                    self.livePreviewImage = image
                }
            }
            liveVideoDelegate = delegate
            videoOutput.setSampleBufferDelegate(delegate, queue: livePreviewQueue)
            session.addOutput(videoOutput)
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
        guard !(isNaturalProcessing && option.isVirtual) else { return }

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
    // Keep a reference to the preview layer to convert coordinates accurately
    var previewLayer: AVCaptureVideoPreviewLayer?

    func focus(at point: CGPoint) {
        guard let device = currentVideoDevice,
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

    private func processLiveFrame(_ buffer: CMSampleBuffer) -> CGImage? {
        let now = CACurrentMediaTime()
        guard now - lastLiveFrameTime >= (1.0 / 120.0) else { return nil }
        lastLiveFrameTime = now
        guard isNaturalProcessing, isNaturalPreview,
              let pixelBuffer = CMSampleBufferGetImageBuffer(buffer),
              let lutName = selectedLUTName else { return nil }
        if cachedLiveLUTName != lutName {
            cachedLiveLUTName = lutName
            if let cube = LUTCubeLoader.loadCube(named: lutName) {
                cachedLiveCube = (dimension: cube.dimension, data: cube.data)
            } else {
                cachedLiveCube = nil
            }
        }
        guard let cube = cachedLiveCube,
              let filter = CIFilter(name: "CIColorCubeWithColorSpace") else { return nil }
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        let colorSpace = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        filter.setValue(cube.dimension, forKey: "inputCubeDimension")
        filter.setValue(cube.data, forKey: "inputCubeData")
        filter.setValue(colorSpace, forKey: "inputColorSpace")
        filter.setValue(image, forKey: kCIInputImageKey)
        guard let output = filter.outputImage else { return nil }
        return liveCIContext.createCGImage(output, from: output.extent)
    }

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

    /// Captures a ProRAW photo at the selected resolution, crops its DNG metadata
    /// to `aspectRatio`, and saves it to the photo library.
    func capturePhoto(aspectRatio: AspectRatio = ._2x3) {
        guard isReady, lenses.indices.contains(selectedLensIndex) else { return }

        let option = lenses[selectedLensIndex]
        let useNatural = isNaturalProcessing && !option.isVirtual

        // Step 1: Natural Processing uses single-frame Bayer RAW; standard mode uses Apple ProRAW.
        let rawType: OSType?
        if useNatural {
            rawType = photoOutput.availableRawPhotoPixelFormatTypes.first {
                AVCapturePhotoOutput.isBayerRAWPixelFormat($0)
            }
            guard rawType != nil else {
                statusMessage = "Bayer RAW is not available on this camera."
                return
            }
        } else {
            rawType = photoOutput.availableRawPhotoPixelFormatTypes.first {
                AVCapturePhotoOutput.isAppleProRAWPixelFormat($0)
            }
            guard rawType != nil else {
                statusMessage = "Apple ProRAW is not available on this camera."
                return
            }
        }
        guard let rawType else { return }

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
        // Quality prioritization is only supported for Apple ProRAW, not Bayer RAW.
        if !useNatural {
            settings.photoQualityPrioritization = .quality
        }
        settings.flashMode = .off
        // Ask for the selected resolution tier for this capture.
        if let dimensions = requested {
            settings.maxPhotoDimensions = dimensions
        }
        pendingNaturalCapture = useNatural
        pendingRAWCustomizer = BarebonesRAWCustomizer(
            quality: photoQuality,
            aspectRatio: aspectRatio,
            location: saveGeoLocation ? currentLocation : nil
        )
        print("[root2] capture: lens=\(option.focalLength)mm virtual=\(option.isVirtual) natural=\(useNatural) "
            + "requested=\(requested.map { "\(Int($0.width))x\(Int($0.height))" } ?? "nil") "
            + "outputMax=\(photoOutput.maxPhotoDimensions.width)x\(photoOutput.maxPhotoDimensions.height) "
            + "rawType=\(rawType) "
            + "photoQuality=\(photoQuality.value) "
            + "aspectRatio=\(aspectRatio.name)")
        applyCaptureOrientation()
        photoOutput.capturePhoto(with: settings, delegate: self)
    }

    private func applyCaptureOrientation() {
        guard let connection = photoOutput.connection(with: .video) else { return }
        let angle = physicalRotationAngle
        if #available(iOS 17.0, *) {
            if connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
        } else if connection.isVideoOrientationSupported {
            switch angle {
            case 0: connection.videoOrientation = .landscapeRight
            case 180: connection.videoOrientation = .landscapeLeft
            case 270: connection.videoOrientation = .portraitUpsideDown
            default: connection.videoOrientation = .portrait
            }
        }
    }

    // MARK: - Saving

    private func save(_ data: Data, aspectRatio: AspectRatio, developNatural: Bool = false) {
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

            var createdID: String?
            let captureLocation = saveGeoLocation ? currentLocation : nil
            let result: Result<Bool, Error> = await withCheckedContinuation { continuation in
                PHPhotoLibrary.shared().performChanges {
                    let request = PHAssetCreationRequest.forAsset()
                    request.addResource(with: .photo, data: data, options: nil)
                    if let captureLocation {
                        request.location = captureLocation
                    }
                    createdID = request.placeholderForCreatedAsset?.localIdentifier
                } completionHandler: { success, error in
                    if let error {
                        continuation.resume(returning: .failure(error))
                    } else {
                        continuation.resume(returning: .success(success))
                    }
                }
            }

            switch result {
            case .success(true):
                if let id = createdID {
                    await applyCropEdit(to: id, sourceData: data, aspectRatio: aspectRatio, developNatural: developNatural)
                }
                isProcessing = false
                didSave = true
            case .success:
                isProcessing = false
                didSave = false
                statusMessage = "Couldn’t save the photo."
            case .failure(let error):
                isProcessing = false
                didSave = false
                statusMessage = error.localizedDescription
            }
        }
    }

    private func applyCropEdit(to localIdentifier: String, sourceData: Data, aspectRatio: AspectRatio, developNatural: Bool = false) async {
        // Modifying an existing asset requires readWrite authorization.
        var rwStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if rwStatus == .notDetermined {
            rwStatus = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        guard rwStatus == .authorized || rwStatus == .limited else { return }

        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject else {
            return
        }

        let input: PHContentEditingInput? = await withCheckedContinuation { continuation in
            asset.requestContentEditingInput(with: nil) { input, _ in
                continuation.resume(returning: input)
            }
        }
        guard let input else { return }

        let output = PHContentEditingOutput(contentEditingInput: input)
        output.adjustmentData = PHAdjustmentData(
            formatIdentifier: developNatural ? "com.root2-basic.natural-crop" : "com.root2-basic.crop",
            formatVersion: "1.0",
            data: Data(aspectRatio.name.utf8)
        )

        // Step 2: When developing Bayer RAW, use CIRAWFilter with minimal processing
        // and render in 16-bit half-float (kCIFormatRGBAh) linear space.
        let image: CIImage?
        let ciContext: CIContext
        if developNatural, let rawFilter = CIRAWFilter(imageData: sourceData) {
            let zeroSettings: [String: Float] = [
                "inputBoost": 0.0,
                "inputBoostShadowAmount": 0.0,
                "inputSharpnessAmount": 0.0,
                "inputLuminanceNoiseReductionAmount": 0.0
            ]
            for (key, value) in zeroSettings where rawFilter.inputKeys.contains(key) {
                rawFilter.setValue(value, forKey: key)
            }
            ciContext = CIContext(options: [.workingFormat: CIFormat.RGBAh])
            image = rawFilter.outputImage
        } else {
            ciContext = CIContext()
            image = CIImage(data: sourceData, options: [.applyOrientationProperty: true])
        }
        guard let image else { return }
        let extent = image.extent
        let targetRatio = extent.width > extent.height ? (1.0 / aspectRatio.value) : aspectRatio.value
        let currentRatio = extent.width / extent.height

        let cropRect: CGRect
        if currentRatio > targetRatio {
            let newWidth = (extent.height * targetRatio).rounded(.down)
            cropRect = CGRect(
                x: extent.minX + ((extent.width - newWidth) / 2.0).rounded(.down),
                y: extent.minY,
                width: newWidth,
                height: extent.height
            )
        } else {
            let newHeight = (extent.width / targetRatio).rounded(.down)
            cropRect = CGRect(
                x: extent.minX,
                y: extent.minY + ((extent.height - newHeight) / 2.0).rounded(.down),
                width: extent.width,
                height: newHeight
            )
        }

        let cropped = image.cropped(to: cropRect)
            .transformed(by: CGAffineTransform(translationX: -cropRect.minX, y: -cropRect.minY))
        let colorSpace = image.colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

        // Apply optional 3D LUT (.cube) preset if configured and present in the bundle.
        let finalImage: CIImage
        if let lutName = selectedLUTName,
           let cube = LUTCubeLoader.loadCube(named: lutName),
           let lutFilter = CIFilter(name: "CIColorCubeWithColorSpace") {
            lutFilter.setValue(cube.dimension, forKey: "inputCubeDimension")
            lutFilter.setValue(cube.data, forKey: "inputCubeData")
            lutFilter.setValue(colorSpace, forKey: "inputColorSpace")
            lutFilter.setValue(cropped, forKey: kCIInputImageKey)
            finalImage = lutFilter.outputImage ?? cropped
        } else {
            finalImage = cropped
        }

        do {
            try ciContext.writeJPEGRepresentation(
                of: finalImage,
                to: output.renderedContentURL,
                colorSpace: colorSpace,
                options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.95]
            )
            try await PHPhotoLibrary.shared().performChanges {
                let changeRequest = PHAssetChangeRequest(for: asset)
                changeRequest.contentEditingOutput = output
            }
        } catch {
            print("[root2] crop edit failed: \(error)")
        }
    }
}

private final class LiveLUTVideoDelegate: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let handler: (CMSampleBuffer) -> Void

    init(handler: @escaping (CMSampleBuffer) -> Void) { self.handler = handler }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        handler(sampleBuffer)
    }
}

// MARK: - 3D LUT Loader

private enum LUTCubeLoader {
    struct CubeData {
        let dimension: Int
        let data: Data
    }

    static func loadCube(named name: String) -> CubeData? {
        let importedURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)
            .first?.appendingPathComponent(name).appendingPathExtension("cube")
        guard let url = Bundle.main.url(forResource: name, withExtension: "cube") ?? importedURL,
              let contents = try? String(contentsOf: url, encoding: .utf8) else {
            return nil
        }

        var dimension = 0
        var values: [Float] = []

        for rawLine in contents.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("TITLE") || line.hasPrefix("DOMAIN_") {
                continue
            }
            if line.hasPrefix("LUT_3D_SIZE") {
                let parts = line.split(whereSeparator: \.isWhitespace)
                if parts.count == 2, let size = Int(parts[1]) {
                    dimension = size
                    values.reserveCapacity(size * size * size * 4)
                }
                continue
            }
            let parts = line.split(whereSeparator: \.isWhitespace)
            if parts.count == 3,
               let r = Float(parts[0]),
               let g = Float(parts[1]),
               let b = Float(parts[2]) {
                values.append(r)
                values.append(g)
                values.append(b)
                values.append(1.0)
            }
        }

        let expectedCount = dimension * dimension * dimension * 4
        guard dimension > 0, values.count == expectedCount else { return nil }
        return values.withUnsafeBufferPointer { buffer in
            CubeData(dimension: dimension, data: Data(buffer: buffer))
        }
    }
}

// MARK: - CLLocationManagerDelegate

extension CameraManager: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            guard self.saveGeoLocation else { return }
            switch manager.authorizationStatus {
            case .authorizedWhenInUse, .authorizedAlways:
                manager.startUpdatingLocation()
            default:
                break
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last else { return }
        Task { @MainActor in
            self.currentLocation = latest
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
        let useNatural = pendingNaturalCapture
        pendingNaturalCapture = false
        let customizer = pendingRAWCustomizer ?? BarebonesRAWCustomizer(quality: .lossless, aspectRatio: ._3x4)
        pendingRAWCustomizer = nil
        let rawData: Data?
        if useNatural {
            rawData = photo.fileDataRepresentation()
        } else {
            rawData = photo.fileDataRepresentation(with: customizer)
        }
        guard error == nil, let data = rawData else {
            Task { @MainActor in
                self.isProcessing = false
                self.statusMessage = error?.localizedDescription ?? "Couldn’t process the RAW photo."
            }
            return
        }
        Task { @MainActor in
            if useNatural {
                self.save(data, aspectRatio: customizer.aspectRatio, developNatural: true)
            } else {
                self.save(data, aspectRatio: customizer.aspectRatio, developNatural: false)
            }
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
    /// Desired output aspect ratio.
    let aspectRatio: AspectRatio
    /// Optional GPS location to embed in the DNG metadata.
    private let location: CLLocation?

    init(quality: PhotoQuality, aspectRatio: AspectRatio, location: CLLocation? = nil) {
        self.qualityValue = quality.value
        self.aspectRatio = aspectRatio
        self.location = location
        super.init()
    }

    func replacementMetadata(for photo: AVCapturePhoto) -> [String: Any]? {
        guard let location else { return nil }
        var metadata = photo.metadata
        metadata[kCGImagePropertyGPSDictionary as String] = Self.gpsMetadata(for: location)
        return metadata
    }

    private static func gpsMetadata(for location: CLLocation) -> [String: Any] {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)

        formatter.dateFormat = "yyyy:MM:dd"
        let dateString = formatter.string(from: location.timestamp)
        formatter.dateFormat = "HH:mm:ss.SS"
        let timeString = formatter.string(from: location.timestamp)

        var gps: [String: Any] = [
            kCGImagePropertyGPSLatitude as String: abs(location.coordinate.latitude),
            kCGImagePropertyGPSLatitudeRef as String: location.coordinate.latitude >= 0 ? "N" : "S",
            kCGImagePropertyGPSLongitude as String: abs(location.coordinate.longitude),
            kCGImagePropertyGPSLongitudeRef as String: location.coordinate.longitude >= 0 ? "E" : "W",
            kCGImagePropertyGPSDateStamp as String: dateString,
            kCGImagePropertyGPSTimeStamp as String: timeString
        ]
        if location.verticalAccuracy >= 0 {
            gps[kCGImagePropertyGPSAltitude as String] = abs(location.altitude)
            gps[kCGImagePropertyGPSAltitudeRef as String] = location.altitude >= 0 ? 0 : 1
        }
        if location.horizontalAccuracy >= 0 {
            gps[kCGImagePropertyGPSHPositioningError as String] = location.horizontalAccuracy
        }
        return gps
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

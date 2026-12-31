import AVFoundation
import Flutter
import UIKit

/// The open camera: shows its picture in a Flutter texture and runs one sweep at a time.
///
/// Main thread: `state` and the callbacks. `sessionQueue`: camera session and device set-up. `frameQueue`:
/// camera frames and everything done with a `Sweep`.
final class PanoCamera: NSObject, FlutterTexture, AVCaptureVideoDataOutputSampleBufferDelegate {
    private enum State { case opening, ready, sweeping, saving, closed }

    static let errorCode = "CAMERA_ERROR"

    private(set) var textureId: Int64 = 0

    private let maxLen: Int
    private let stripScale: Int
    private let textures: FlutterTextureRegistry
    private let events: PanoramaCameraEvents
    private let device: AVCaptureDevice
    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "panorama_camera.session")
    private let frameQueue = DispatchQueue(label: "panorama_camera.frames", qos: .userInitiated)

    // Main thread.
    private var state = State.opening
    private var onOpen: ((Result<PreviewInfo, Error>) -> Void)?
    private var onSweep: ((Result<PanoramaPhoto?, Error>) -> Void)?
    private var sweep: Sweep?
    private var hasImage = false
    /// Clockwise degrees that turn the camera buffer upright on the screen as it is held now.
    private var rotation = 90
    private var observers: [NSObjectProtocol] = []
    private var idleTimerWasDisabled = false

    // Only on `frameQueue`. The sweep that takes frames.
    private var activeSweep: Sweep?

    // Written on `frameQueue`, read by Flutter's raster thread.
    private let latestLock = NSLock()
    private var latest: CVPixelBuffer?

    /// nil without a back camera.
    init?(maxLen: Int, stripScale: Int, textures: FlutterTextureRegistry, events: PanoramaCameraEvents) {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else { return nil }
        self.device = device
        self.maxLen = maxLen
        self.stripScale = stripScale
        self.textures = textures
        self.events = events
        super.init()
        textureId = textures.register(self)
    }

    // ---- Texture ----

    func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
        latestLock.lock()
        defer { latestLock.unlock() }
        return latest.map { Unmanaged.passRetained($0) }
    }

    // ---- Camera ----

    func open(completion: @escaping (Result<PreviewInfo, Error>) -> Void) {
        onOpen = completion
        idleTimerWasDisabled = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        observeInterruptions()
        sessionQueue.async {
            do {
                try self.configureSession()
                self.session.startRunning()
                DispatchQueue.main.async { self.didOpen() }
            } catch {
                DispatchQueue.main.async { self.fail("Cannot open camera: \(error)") }
            }
        }
    }

    private func didOpen() {
        guard state == .opening, let completion = onOpen else { return }
        onOpen = nil
        state = .ready
        rotation = Self.interfaceRotation() ?? 90
        completion(.success(previewInfo()))
    }

    private func previewInfo() -> PreviewInfo {
        let isSideways = rotation % 180 != 0
        return PreviewInfo(
            textureId: textureId, width: isSideways ? 1080 : 1920, height: isSideways ? 1920 : 1080,
            quarterTurns: Int64(rotation / 90)
        )
    }

    /// The back sensor delivers buffers that are upright with the home button side on the right.
    private static func interfaceRotation() -> Int? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        switch scenes.first(where: { $0.activationState == .foregroundActive })?.interfaceOrientation {
        case .portrait: return 90
        case .portraitUpsideDown: return 270
        case .landscapeRight: return 0
        case .landscapeLeft: return 180
        default: return nil
        }
    }

    /// On the main thread, for every frame: iOS has no notification for a turned interface.
    private func showFrame() {
        guard state != .closed else { return }
        textures.textureFrameAvailable(textureId)
        if onOpen == nil, let current = Self.interfaceRotation(), current != rotation {
            rotation = current
            events.onPreview(preview: previewInfo()) { _ in }
        }
    }

    private func configureSession() throws {
        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        ]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: frameQueue)

        do {
            session.beginConfiguration()
            defer { session.commitConfiguration() }
            guard session.canAddInput(input) else { throw PanoError(description: "camera input rejected") }
            session.addInput(input)
            guard session.canSetSessionPreset(.hd1920x1080) else { throw PanoError(description: "1080p not supported") }
            session.sessionPreset = .hd1920x1080
            guard session.canAddOutput(output) else { throw PanoError(description: "video output rejected") }
            session.addOutput(output)
        }

        // After the commit: the preset picks the active format and resets this limit.
        try device.lockForConfiguration()
        setContinuousModes()
        device.activeMaxExposureDuration = max(device.activeFormat.minExposureDuration, CMTime(value: 1, timescale: 250))
        device.unlockForConfiguration()
    }

    /// On `sessionQueue`, with the device locked for configuration.
    private func setContinuousModes() {
        if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
        if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
            device.whiteBalanceMode = .continuousAutoWhiteBalance
        }
    }

    private func lockExposureAndWhiteBalance(_ locked: Bool) {
        sessionQueue.async {
            // Not fatal: without the lock the seams may show brightness steps.
            guard (try? self.device.lockForConfiguration()) != nil else { return }
            if locked {
                if self.device.isExposureModeSupported(.locked) { self.device.exposureMode = .locked }
                if self.device.isWhiteBalanceModeSupported(.locked) { self.device.whiteBalanceMode = .locked }
            } else {
                self.setContinuousModes()
            }
            self.device.unlockForConfiguration()
        }
    }

    private func observeInterruptions() {
        let center = NotificationCenter.default
        // Interrupted while sweeping (call, background): drop the sweep, never return half an image.
        let cancelSweep: (Notification) -> Void = { [weak self] _ in
            if self?.state == .sweeping { self?.cancel() }
        }
        observers = [
            center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main, using: cancelSweep),
            center.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: .main, using: cancelSweep),
            // Not thrown anywhere else; without it the picture would stay black.
            center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: .main) { [weak self] in
                guard let self = self, self.state != .saving else { return }
                self.fail("Camera runtime error: \(String(describing: $0.userInfo?[AVCaptureSessionErrorKey]))")
            },
        ]
    }

    // ---- Sweep ----

    func sweep(completion: @escaping (Result<PanoramaPhoto?, Error>) -> Void) {
        guard state == .ready else {
            return completion(.failure(PigeonError(code: Self.errorCode, message: "Cannot start a sweep while \(state)", details: nil)))
        }
        onSweep = completion
        hasImage = false
        lockExposureAndWhiteBalance(true)
        let started = Sweep(maxLen: maxLen, stripScale: stripScale, rotation: rotation)
        sweep = started
        state = .sweeping
        frameQueue.async { self.activeSweep = started }
    }

    /// Ends the sweep and writes the photo. Does nothing while nothing is stitched yet.
    func stop() {
        guard state == .sweeping, hasImage, let ending = sweep else { return }
        state = .saving
        events.onSaving { _ in }
        frameQueue.async {
            self.activeSweep = nil
            let result = Result { try autoreleasepool { try ending.save() } }
            DispatchQueue.main.async {
                if self.sweep === ending {
                    self.endSweep(result.map { $0 }.mapError {
                        PigeonError(code: Self.errorCode, message: "Cannot save panorama: \($0)", details: nil)
                    })
                } else if case .success(let photo) = result {
                    // Cancelled while saving: nobody will pick this file up.
                    try? FileManager.default.removeItem(atPath: photo.path)
                }
            }
        }
    }

    func cancel() {
        endSweep(.success(nil))
    }

    private func endSweep(_ result: Result<PanoramaPhoto?, Error>) {
        guard let completion = onSweep else { return }
        onSweep = nil
        sweep = nil
        state = .ready
        frameQueue.async { self.activeSweep = nil }
        lockExposureAndWhiteBalance(false)
        completion(result)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        latestLock.lock()
        latest = buffer
        latestLock.unlock()
        DispatchQueue.main.async { self.showFrame() }

        guard let current = activeSweep else { return }
        do {
            let time = CMTimeConvertScale(
                CMSampleBufferGetPresentationTimeStamp(sampleBuffer), timescale: 1_000_000_000, method: .default
            )
            let frame = try current.addFrame(buffer, timestamp: time.value, exposure: device.exposureDuration)
            DispatchQueue.main.async {
                guard self.sweep === current, self.state == .sweeping else { return }
                if frame.update.columns != nil { self.hasImage = true }
                self.events.onUpdate(update: frame.update) { _ in }
                if frame.isFinished { self.stop() }
            }
        } catch {
            activeSweep = nil
            DispatchQueue.main.async { if self.sweep === current { self.fail("Cannot process frame: \(error)") } }
        }
    }

    // ---- Exit ----

    /// Calls back once the camera is free for others.
    func close(completion: @escaping () -> Void) {
        guard state != .closed else { return completion() }
        cancel()
        state = .closed
        onOpen?(.failure(PigeonError(code: Self.errorCode, message: "Closed while opening", details: nil)))
        onOpen = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        UIApplication.shared.isIdleTimerDisabled = idleTimerWasDisabled
        textures.unregisterTexture(textureId)
        sessionQueue.async {
            self.session.stopRunning()
            // The device object is shared with other camera plugins, which would keep our settings otherwise.
            if (try? self.device.lockForConfiguration()) != nil {
                self.setContinuousModes()
                self.device.activeMaxExposureDuration = .invalid // the format's default
                self.device.unlockForConfiguration()
            }
            DispatchQueue.main.async(execute: completion)
        }
    }

    private func fail(_ message: String) {
        let error = PigeonError(code: Self.errorCode, message: message, details: nil)
        if let opening = onOpen {
            onOpen = nil
            close {}
            opening(.failure(error))
        } else if onSweep != nil {
            endSweep(.failure(error))
        } else if state != .closed {
            events.onError(code: Self.errorCode, message: message) { _ in }
        }
    }
}

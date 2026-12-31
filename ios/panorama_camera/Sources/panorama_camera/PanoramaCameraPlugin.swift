import AVFoundation
import Flutter
import UIKit

public final class PanoramaCameraPlugin: NSObject, FlutterPlugin, PanoramaCameraApi {
    private let textures: FlutterTextureRegistry
    private let events: PanoramaCameraEvents
    private var camera: PanoCamera?

    private init(registrar: FlutterPluginRegistrar) {
        textures = registrar.textures()
        events = PanoramaCameraEvents(binaryMessenger: registrar.messenger())
    }

    public static func register(with registrar: FlutterPluginRegistrar) {
        let plugin = PanoramaCameraPlugin(registrar: registrar)
        PanoramaCameraApiSetup.setUp(binaryMessenger: registrar.messenger(), api: plugin)
        registrar.publish(plugin) // otherwise detachFromEngine is never called
    }

    public func detachFromEngine(for registrar: FlutterPluginRegistrar) {
        PanoramaCameraApiSetup.setUp(binaryMessenger: registrar.messenger(), api: nil)
        camera?.close {}
        camera = nil
    }

    func open(maxLength: Int64, stripScale: Int64, completion: @escaping (Result<PreviewInfo, Error>) -> Void) {
        camera?.close {}
        camera = nil
        let open = {
            // Another call may have opened one while this one waited for the permission.
            self.camera?.close {}
            self.camera = nil
            guard let camera = PanoCamera(
                maxLen: Int(maxLength), stripScale: Int(stripScale), textures: self.textures, events: self.events
            ) else {
                return completion(.failure(PigeonError(code: PanoCamera.errorCode, message: "No back camera", details: nil)))
            }
            self.camera = camera
            camera.open(completion: completion)
        }
        let deny = {
            completion(.failure(PigeonError(code: "PERMISSION_DENIED", message: "Camera permission denied", details: nil)))
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            open()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async { granted ? open() : deny() }
            }
        default:
            deny()
        }
    }

    func sweep(completion: @escaping (Result<PanoramaPhoto?, Error>) -> Void) {
        guard let camera = camera else {
            return completion(.failure(PigeonError(code: PanoCamera.errorCode, message: "The camera is closed", details: nil)))
        }
        camera.sweep(completion: completion)
    }

    func stop() {
        camera?.stop()
    }

    func cancel() {
        camera?.cancel()
    }

    func close(textureId: Int64, completion: @escaping (Result<Void, Error>) -> Void) {
        guard let camera = camera, camera.textureId == textureId else { return completion(.success(())) }
        self.camera = nil
        camera.close { completion(.success(())) }
    }
}

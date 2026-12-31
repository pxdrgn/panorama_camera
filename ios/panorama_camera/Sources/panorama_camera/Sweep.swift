import AVFoundation
import CoreImage
import Flutter
#if SWIFT_PACKAGE
import pano_core
#endif

/// `isFinished`: maximum length reached or swept back too far.
struct SweepFrame {
    let update: SweepUpdate
    let isFinished: Bool
}

/// One sweep: the stitching core and everything measured around it. Not thread-safe.
final class Sweep {
    private static let jpegQuality = 0.9

    private let maxLen: Int
    /// The preview strip is the image shrunk this many times.
    private let stripScale: Int
    /// Clockwise degrees that turn the camera buffer upright.
    private let rotation: Int
    private var core: OpaquePointer?
    // Of the upright frame.
    private var frameW = 0
    private var frameH = 0
    private var colorTags: [CFString: Any] = [:]
    private var acceptedTimestamp: Int64 = 0
    private var drift = 0
    private var sampledFrom = 0
    private var sampledTo = 0

    init(maxLen: Int, stripScale: Int, rotation: Int) {
        self.maxLen = maxLen
        self.stripScale = stripScale
        self.rotation = rotation
    }

    deinit {
        pano_destroy(core) // accepts NULL
    }

    func addFrame(_ buffer: CVPixelBuffer, timestamp: Int64, exposure: CMTime) throws -> SweepFrame {
        let core = try self.core ?? createCore(for: buffer)
        self.core = core
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let y = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
              let uv = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else {
            throw PanoError(description: "pixel buffer has no planes")
        }

        let status = pano_add_frame(
            core,
            y.assumingMemoryBound(to: UInt8.self), Int32(CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)),
            uv.assumingMemoryBound(to: UInt8.self), Int32(CVPixelBufferGetBytesPerRowOfPlane(buffer, 1))
        )

        let exposureNs = exposure.isNumeric ? Int64(exposure.seconds * 1e9) : -1
        let stats = pano_stats(core)
        // The core measures the shift from the last accepted frame, so the time counts from there too.
        // LOW_TEXTURE does not measure: last_shift is still the previous frame's.
        let isTooFast = acceptedTimestamp > 0 && status != PANO_LOW_TEXTURE && shouldSlowDown(
            shiftPx: Int(stats.last_shift), frameIntervalNs: timestamp - acceptedTimestamp,
            exposureNs: exposureNs, status: status
        )
        if status == PANO_OK || status == PANO_TOO_FAST || status == PANO_DRIFT {
            acceptedTimestamp = timestamp
            // Clamped like the core (1/8 of the upright height) so the value does not drift past the image.
            drift = min(max(drift + Int(stats.last_cross), -frameH / 8), frameH / 8)
        }
        // Read again after every frame: the valid area jumps when a right-to-left sweep locks.
        let image = pano_image(core)
        let driftFraction = Double(drift) / (Double(frameH) / 8)
        let update = SweepUpdate(
            left: Int64(image.x0), top: Int64(image.y0), right: Int64(image.x1), bottom: Int64(image.y1),
            drift: driftFraction,
            warning: warningFor(status: status, drift: driftFraction, isTooFast: isTooFast),
            columns: newColumns(of: image)
        )
        return SweepFrame(
            update: update,
            isFinished: status == PANO_FULL
                || shouldStopOnReverse(status: status, shiftPx: Int(stats.last_shift), frameW: frameW)
        )
    }

    private func createCore(for buffer: CVPixelBuffer) throws -> OpaquePointer {
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let isSideways = rotation % 180 != 0
        frameW = isSideways ? height : width
        frameH = isSideways ? width : height
        for key in [kCVImageBufferYCbCrMatrixKey, kCVImageBufferColorPrimariesKey, kCVImageBufferTransferFunctionKey] {
            if #available(iOS 15.0, *) {
                colorTags[key] = CVBufferCopyAttachment(buffer, key, nil)
            } else {
                colorTags[key] = CVBufferGetAttachment(buffer, key, nil)?.takeUnretainedValue()
            }
        }
        var config = pano_default_config()
        config.max_len = Int32(clamping: maxLen)
        guard let core = pano_create(Int32(width), Int32(height), Int32(rotation), &config) else {
            throw PanoError(description: "pano_create failed: \(width)x\(height) rotation=\(rotation) maxLen=\(maxLen)")
        }
        return core
    }

    func save() throws -> PanoramaPhoto {
        guard let core = core else { throw PanoError(description: "nothing stitched") }
        let millis = Int64(Date().timeIntervalSince1970 * 1000)
        let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("pano_\(millis).jpg")
        pano_finish(core)
        let image = pano_image(core)
        do {
            try Self.writeJPEG(image, colorTags: colorTags, to: file)
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
        return PanoramaPhoto(path: file.path, width: Int64(image.x1 - image.x0), height: Int64(image.y1 - image.y0))
    }

    /// `colorTags` are the camera's own YCbCr matrix, primaries and transfer function, so the colours decode
    /// the way the camera encoded them.
    private static func writeJPEG(_ image: PanoImage, colorTags: [CFString: Any], to file: URL) throws {
        let width = Int(image.x1 - image.x0), height = Int(image.y1 - image.y0), stride = Int(image.stride)
        let x0 = Int(image.x0), y0 = Int(image.y0)
        var created: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, nil, &created)
        guard let buffer = created else { throw PanoError(description: "no pixel buffer for \(width)x\(height)") }
        CVBufferSetAttachments(buffer, colorTags as CFDictionary, .shouldPropagate)

        CVPixelBufferLockBaseAddress(buffer, [])
        // All four edges are even, so chroma rows start at y0 / 2 and byte x0 (2 bytes per 2 pixels).
        for plane in 0...1 {
            let base: UnsafePointer<UInt8> = plane == 0 ? image.y : image.uv
            let source = base + (plane == 0 ? y0 : y0 / 2) * stride + x0
            let target = CVPixelBufferGetBaseAddressOfPlane(buffer, plane)!
            let targetStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
            for row in 0..<CVPixelBufferGetHeightOfPlane(buffer, plane) {
                memcpy(target + row * targetStride, source + row * stride, width)
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])

        // Software renderer: iOS refuses GPU work in the background, and the user may lock the phone right after stopping.
        try CIContext(options: [.useSoftwareRenderer: true]).writeJPEGRepresentation(
            of: CIImage(cvPixelBuffer: buffer),
            to: file,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
            options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: jpegQuality]
        )
    }

    /// The strip columns completed since the previous frame; nil when there are none.
    private func newColumns(of image: PanoImage) -> StripColumns? {
        let from = (Int(image.x0) + stripScale - 1) / stripScale
        let to = Int(image.x1) / stripScale
        // A right-to-left lock moves the valid area to the far end: nothing overlaps, sample it all again.
        let jumped = from >= sampledTo || to <= sampledFrom
        let start = !jumped && to > sampledTo ? sampledTo : from
        let end = !jumped && from < sampledFrom ? sampledFrom : to
        let isNew = jumped || to > sampledTo || from < sampledFrom
        sampledFrom = from
        sampledTo = to
        guard isNew, end > start else { return nil }

        var rgba = Data(count: (end - start) * (Int(image.height) / stripScale) * 4)
        rgba.withUnsafeMutableBytes {
            // The camera delivers NV12, Cb first.
            pano_shrink(core, Int32(stripScale), Int32(start), Int32(end), 0, $0.bindMemory(to: UInt8.self).baseAddress!)
        }
        return StripColumns(start: Int64(start), width: Int64(end - start), rgba: FlutterStandardTypedData(bytes: rgba))
    }
}

struct PanoError: Error, CustomStringConvertible {
    let description: String
}

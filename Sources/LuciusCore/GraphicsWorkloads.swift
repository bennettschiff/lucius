import AVFoundation
import CoreVideo
import Foundation
import Metal

enum GraphicsWorkloads {
    static let side = 256

    static func expectedRenderPixel(x: Int, y: Int) -> (UInt8, UInt8, UInt8, UInt8) {
        (x < side / 2 ? 255 : 0, y < side / 2 ? 255 : 0, (x / 32 + y / 32).isMultiple(of: 2) ? 255 : 0, 255)
    }

    static func render() -> HardwareTestResult {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            return unavailable(.render, "No accessible Metal render device.")
        }
        let source = """
        #include <metal_stdlib>
        using namespace metal;
        vertex float4 vertex_main(uint i [[vertex_id]]) {
            return float4(i == 1 ? 3.0 : -1.0, i == 2 ? 3.0 : -1.0, 0.0, 1.0);
        }
        fragment float4 fragment_main(float4 p [[position]]) {
            uint x = uint(p.x), y = uint(p.y);
            return float4(x < 128 ? 1.0 : 0.0, y < 128 ? 1.0 : 0.0,
                          ((x / 32 + y / 32) % 2 == 0) ? 1.0 : 0.0, 1.0);
        }
        """
        do {
            let library = try device.makeLibrary(source: source, options: nil)
            let pipeline = MTLRenderPipelineDescriptor()
            pipeline.vertexFunction = library.makeFunction(name: "vertex_main")
            pipeline.fragmentFunction = library.makeFunction(name: "fragment_main")
            pipeline.colorAttachments[0].pixelFormat = .rgba8Unorm
            let state = try device.makeRenderPipelineState(descriptor: pipeline)
            let size = MTLSize(width: side, height: side, depth: 1)
            let stride = side * 4
            let textureDescription = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: side, height: side, mipmapped: false)
            textureDescription.storageMode = .private
            textureDescription.usage = [.renderTarget]
            guard let texture = device.makeTexture(descriptor: textureDescription),
                  let buffer = device.makeBuffer(length: side * stride, options: .storageModeShared),
                  let command = queue.makeCommandBuffer() else { return unavailable(.render, "Could not allocate the render target and readback buffer.") }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0.2, green: 0.3, blue: 0.4, alpha: 0)
            guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
                return unavailable(.render, "Could not start the render pass.")
            }
            encoder.setRenderPipelineState(state)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            guard let blit = command.makeBlitCommandEncoder() else { return unavailable(.render, "Could not start texture readback.") }
            blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: .init(), sourceSize: size,
                      to: buffer, destinationOffset: 0, destinationBytesPerRow: stride, destinationBytesPerImage: side * stride)
            blit.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            guard command.status == .completed else {
                return unavailable(.render, command.error?.localizedDescription ?? "The render command did not complete.")
            }
            let bytes = buffer.contents().bindMemory(to: UInt8.self, capacity: side * stride)
            var mismatches = 0
            var first: String?
            for y in 0..<side {
                for x in 0..<side {
                    let i = y * stride + x * 4
                    if (bytes[i], bytes[i + 1], bytes[i + 2], bytes[i + 3]) != expectedRenderPixel(x: x, y: y) {
                        mismatches += 1
                        if first == nil { first = "\(x), \(y)" }
                    }
                }
            }
            var metrics: [HardwareMetric] = [.init("Device", device.name), .init("Pixels compared", (side * side).formatted()),
                                              .init("Pixel mismatches", mismatches.formatted())]
            if let first { metrics.append(.init("First mismatch (x, y)", first)) }
            if command.gpuStartTime > 0, command.gpuEndTime >= command.gpuStartTime {
                metrics.append(.init("GPU command time", ((command.gpuEndTime - command.gpuStartTime) * 1000).formatted(.number.precision(.fractionLength(2))) + " ms"))
            }
            return .init(test: .render, outcome: mismatches == 0 ? .passed : .failed,
                         summary: "\(side) × \(side) RGBA pixels rendered and read back from Metal.", metrics: metrics,
                         nextStep: mismatches == 0 ? "This verifies one offscreen render and readback pipeline." : "Repeat the workload. Persistent errors warrant Apple Diagnostics.")
        } catch {
            return unavailable(.render, "Could not start the Metal pipeline. \(error.localizedDescription)")
        }
    }

    static func video(_ emit: @escaping @Sendable (HardwareProgress) -> Void) async -> HardwareTestResult {
        var metrics: [HardwareMetric] = []
        var errors = 0
        var unavailable = 0
        for (index, codec) in ["h264", "hevc"].enumerated() {
            if Task.isCancelled || HardwareEngine.safetyReason() != nil {
                return .init(test: .media, outcome: .stopped, summary: "The decoder test stopped before both fixtures completed.", metrics: metrics,
                             nextStep: "Retry when memory and thermal pressure return to normal.")
            }
            let name = codec == "h264" ? "H.264" : "HEVC"
            do {
                let result = try await decode(codec)
                errors += result.errors
                metrics += [.init(name + " frames", "\(result.frames) / 8"),
                            .init(name + " sample mismatches", "\(result.errors)"),
                            .init(name + " elapsed", result.seconds.formatted(.number.precision(.fractionLength(3))) + " s")]
            } catch {
                unavailable += 1
                metrics.append(.init(name + " result", "Unavailable · \(error.localizedDescription)"))
            }
            emit(.init(.media, Double(index + 1) / 2, "\(name) fixture processed"))
        }
        if Task.isCancelled {
            return .init(test: .media, outcome: .stopped, summary: "The decoder test was stopped.", metrics: metrics, nextStep: "Run again to test both codecs.")
        }
        return .init(test: .media, outcome: errors > 0 ? .failed : unavailable > 0 ? .unavailable : .passed,
                     summary: "Decoded fixed H.264 and HEVC fixtures and checked shape, frame count, and sample pixels.",
                     metrics: metrics, nextStep: "This exercises the macOS decode path. Hardware or software decoding may be used.")
    }

    private static func decode(_ codec: String) async throws -> (frames: Int, errors: Int, seconds: Double) {
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        let bundled = executable.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Diagnostics/pattern-\(codec).mp4")
        let development = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/Diagnostics/pattern-\(codec).mp4")
        let url = FileManager.default.isReadableFile(atPath: bundled.path) ? bundled : development
        let start = ProcessInfo.processInfo.systemUptime
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw CocoaError(.fileReadCorruptFile) }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        guard reader.canAdd(output) else { throw CocoaError(.featureUnsupported) }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        defer { if reader.status == .reading { reader.cancelReading() } }
        var count = 0
        var errors = 0
        while count <= 8, let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            count += 1
            guard let image = CMSampleBufferGetImageBuffer(sample),
                  CVPixelBufferGetWidth(image) == 64, CVPixelBufferGetHeight(image) == 64,
                  CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { errors += 1; continue }
            defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
            guard let raw = CVPixelBufferGetBaseAddress(image) else { errors += 1; continue }
            let stride = CVPixelBufferGetBytesPerRow(image)
            let pixels = raw.assumingMemoryBound(to: UInt8.self)
            for (x, y) in [(8, 8), (48, 8), (8, 48), (48, 48)] {
                let offset = y * stride + x * 4
                let white = expectsWhite(frame: count - 1, x: x, y: y)
                let matches = (0..<3).allSatisfy { channel in
                    white ? pixels[offset + channel] >= 235 : pixels[offset + channel] <= 20
                }
                if !matches { errors += 1 }
            }
        }
        if reader.status == .failed { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        if count != 8 { errors += 1 }
        return (count, errors, ProcessInfo.processInfo.systemUptime - start)
    }

    static func expectsWhite(frame: Int, x: Int, y: Int) -> Bool {
        (x / 32 + y / 32 + frame / 2).isMultiple(of: 2) == false
    }

    private static func unavailable(_ test: HardwareTest, _ reason: String) -> HardwareTestResult {
        .init(test: test, outcome: .unavailable, summary: reason, nextStep: "Check macOS and device support before rerunning.")
    }
}

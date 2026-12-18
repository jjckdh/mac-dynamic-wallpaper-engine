import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation

enum SampleVideoGenerator {
    /// 纯原生 AVAssetWriter + CoreGraphics 生成轻量 H.264 演示循环视频，方便零素材测试硬件解码。
    static func generateAuroraLoop(to outputURL: URL, durationSeconds: Double = 3.0, fps: Int32 = 24) throws {
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try FileManager.default.removeItem(at: outputURL)
        }

        let width = 1280
        let height = 720
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 1_800_000,
                AVVideoMaxKeyFrameIntervalKey: Int(fps)
            ]
        ]

        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = false

        let bufferAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: bufferAttrs
        )

        guard writer.canAdd(input) else {
            throw NSError(domain: "SampleVideoGenerator", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法初始化视频编码输入"])
        }
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        let totalFrames = max(24, Int((durationSeconds * Double(fps)).rounded()))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

        for frameIdx in 0..<totalFrames {
            while !input.isReadyForMoreMediaData {
                Thread.sleep(forTimeInterval: 0.005)
            }
            guard let pool = adaptor.pixelBufferPool else { break }
            var pixelBufferOpt: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBufferOpt)
            guard let pixelBuffer = pixelBufferOpt else { continue }

            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            if let baseAddr = CVPixelBufferGetBaseAddress(pixelBuffer) {
                let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
                if let ctx = CGContext(
                    data: baseAddr,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                ) {
                    drawWaveFrame(ctx: ctx, width: CGFloat(width), height: CGFloat(height), phase: Double(frameIdx) / Double(totalFrames))
                }
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

            let pts = CMTime(value: CMTimeValue(frameIdx), timescale: fps)
            adaptor.append(pixelBuffer, withPresentationTime: pts)
        }

        input.markAsFinished()
        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting {
            sem.signal()
        }
        sem.wait()
        if writer.status == .failed {
            throw writer.error ?? NSError(domain: "SampleVideoGenerator", code: 2, userInfo: [NSLocalizedDescriptionKey: "生成示例视频失败"])
        }
    }

    private static func drawWaveFrame(ctx: CGContext, width: CGFloat, height: CGFloat, phase: Double) {
        let angle = phase * 2.0 * Double.pi
        let topColor = CGColor(red: 0.07, green: 0.11, blue: 0.17, alpha: 1.0)
        let bottomColor = CGColor(
            red: 0.12 + 0.04 * sin(angle),
            green: 0.25 + 0.06 * cos(angle),
            blue: 0.30 + 0.05 * sin(angle),
            alpha: 1.0
        )
        let colors = [topColor, bottomColor] as CFArray
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: height), end: CGPoint(x: width, y: 0), options: [])
        }

        for layer in 0..<3 {
            let offset = Double(layer) * 1.4
            let path = CGMutablePath()
            let baseY = height * (0.34 + Double(layer) * 0.16)
            path.move(to: CGPoint(x: 0, y: 0))
            path.addLine(to: CGPoint(x: 0, y: baseY))
            var x: CGFloat = 0
            while x <= width {
                let normX = Double(x / width)
                let y = baseY
                    + sin(normX * 4.5 + angle + offset) * (36.0 + Double(layer) * 10.0)
                    + cos(normX * 2.2 - angle * 2.0 + offset) * 20.0
                path.addLine(to: CGPoint(x: x, y: CGFloat(y)))
                x += 24
            }
            path.addLine(to: CGPoint(x: width, y: 0))
            path.closeSubpath()

            let alpha = 0.22 - Double(layer) * 0.04
            let r = layer == 0 ? 0.77 : (layer == 1 ? 0.18 : 0.30)
            let g = layer == 0 ? 0.35 : (layer == 1 ? 0.56 : 0.45)
            let b = layer == 0 ? 0.20 : (layer == 1 ? 0.52 : 0.68)
            ctx.setFillColor(red: r, green: g, blue: b, alpha: alpha)
            ctx.addPath(path)
            ctx.fillPath()
        }
    }
}

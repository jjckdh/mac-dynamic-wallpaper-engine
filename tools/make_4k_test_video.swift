import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Metal

struct Uniforms4K {
    var phase: Float
    var width: Float
    var height: Float
    var pad: Float
}

let mslSource = """
#include <metal_stdlib>
using namespace metal;

struct Uniforms4K {
    float phase;
    float width;
    float height;
    float pad;
};

struct VOut {
    float4 pos [[position]];
    float2 uv;
};

vertex VOut vs_main(uint vid [[vertex_id]]) {
    float2 pts[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };
    VOut o;
    o.pos = float4(pts[vid], 0.0, 1.0);
    o.uv = pts[vid] * 0.5 + 0.5;
    return o;
}

static inline float hash21(float2 p) {
    p = fract(p * float2(127.1, 311.7));
    p += dot(p, p + 34.23);
    return fract(p.x * p.y);
}

fragment float4 fs_4k_aurora(VOut in [[stage_in]], constant Uniforms4K &u [[buffer(0)]]) {
    float2 uv = in.uv;
    float aspect = u.width / max(1.0, u.height);
    float2 p = (uv - 0.5) * float2(aspect, 1.0);
    float a = u.phase * 6.2831853;

    float3 bg = mix(float3(0.03, 0.045, 0.085), float3(0.08, 0.11, 0.17), uv.y);

    float w1 = sin(p.x * 2.8 + a + 0.6 * cos(p.y * 2.1 - a)) * 0.22;
    float w2 = cos(p.x * 3.9 - a + 0.5 * sin(p.y * 2.7 + a)) * 0.18;
    float w3 = sin((p.x + p.y) * 3.2 + a * 2.0) * 0.14;

    float b1 = exp(-abs(p.y - w1 + 0.04) * 6.0);
    float b2 = exp(-abs(p.y - w2 - 0.09) * 7.0);
    float b3 = exp(-abs(p.y - w3) * 8.5);

    float3 col = bg
        + float3(0.14, 0.80, 0.68) * b1 * 0.85
        + float3(0.28, 0.50, 0.94) * b2 * 0.72
        + float3(0.84, 0.41, 0.24) * b3 * 0.45;

    float2 grid = floor(p * 46.0);
    float2 loc = fract(p * 46.0) - 0.5;
    float rnd = hash21(grid);
    if (rnd > 0.94) {
        float twinkle = 0.55 + 0.45 * sin(a + rnd * 40.0);
        col += float3(0.96, 0.94, 0.88) * smoothstep(0.16, 0.01, length(loc)) * twinkle;
    }
    return float4(clamp(col, 0.0, 1.0), 1.0);
}
"""

guard CommandLine.arguments.count > 1 else {
    fputs("Usage: make_4k_test_video <out.mp4>\n", stderr)
    exit(1)
}
let outPath = CommandLine.arguments[1]
let outURL = URL(fileURLWithPath: outPath)
try? FileManager.default.removeItem(at: outURL)

let width = 3840
let height = 2160
let fps: Int32 = 30
let totalFrames = 180 // 6.0 秒无缝循环

guard let device = MTLCreateSystemDefaultDevice(),
      let queue = device.makeCommandQueue(),
      let lib = try? device.makeLibrary(source: mslSource, options: nil),
      let vert = lib.makeFunction(name: "vs_main"),
      let frag = lib.makeFunction(name: "fs_4k_aurora") else {
    fputs("Metal initialization failed\n", stderr)
    exit(1)
}

let psoDesc = MTLRenderPipelineDescriptor()
psoDesc.vertexFunction = vert
psoDesc.fragmentFunction = frag
psoDesc.colorAttachments[0].pixelFormat = .bgra8Unorm
let pso = try device.makeRenderPipelineState(descriptor: psoDesc)

var texCacheOpt: CVMetalTextureCache?
let cacheStatus = CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &texCacheOpt)
guard cacheStatus == kCVReturnSuccess, let texCache = texCacheOpt else {
    fputs("CVMetalTextureCacheCreate failed\n", stderr)
    exit(1)
}

let writer = try AVAssetWriter(outputURL: outURL, fileType: .mp4)
let videoSettings: [String: Any] = [
    AVVideoCodecKey: AVVideoCodecType.h264,
    AVVideoWidthKey: width,
    AVVideoHeightKey: height,
    AVVideoCompressionPropertiesKey: [
        AVVideoAverageBitRateKey: 18_000_000,
        AVVideoMaxKeyFrameIntervalKey: 30
    ]
]
let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
input.expectsMediaDataInRealTime = false

let poolAttrs: [String: Any] = [
    kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
    kCVPixelBufferWidthKey as String: width,
    kCVPixelBufferHeightKey as String: height,
    kCVPixelBufferMetalCompatibilityKey as String: true,
    kCVPixelBufferIOSurfacePropertiesKey as String: [:]
]
let adaptor = AVAssetWriterInputPixelBufferAdaptor(
    assetWriterInput: input,
    sourcePixelBufferAttributes: poolAttrs
)

guard writer.canAdd(input) else {
    fputs("Cannot add AVAssetWriterInput\n", stderr)
    exit(1)
}
writer.add(input)
writer.startWriting()
writer.startSession(atSourceTime: .zero)

for frameIdx in 0..<totalFrames {
    while !input.isReadyForMoreMediaData {
        Thread.sleep(forTimeInterval: 0.005)
    }
    guard let pool = adaptor.pixelBufferPool else { continue }
    var pbOpt: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pbOpt)
    guard let pb = pbOpt else { continue }

    var cvTexOpt: CVMetalTexture?
    let res = CVMetalTextureCacheCreateTextureFromImage(
        kCFAllocatorDefault,
        texCache,
        pb,
        nil,
        .bgra8Unorm,
        width,
        height,
        0,
        &cvTexOpt
    )
    guard res == kCVReturnSuccess, let cvTex = cvTexOpt, let metalTex = CVMetalTextureGetTexture(cvTex) else {
        fputs("CVMetalTexture failed at frame \(frameIdx)\n", stderr)
        exit(1)
    }

    var u = Uniforms4K(
        phase: Float(frameIdx) / Float(totalFrames),
        width: Float(width),
        height: Float(height),
        pad: 0
    )

    guard let cmdBuf = queue.makeCommandBuffer() else { continue }
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = metalTex
    pass.colorAttachments[0].loadAction = .dontCare
    pass.colorAttachments[0].storeAction = .store
    if let enc = cmdBuf.makeRenderCommandEncoder(descriptor: pass) {
        enc.setRenderPipelineState(pso)
        enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms4K>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
    }
    cmdBuf.commit()
    cmdBuf.waitUntilCompleted()

    let pts = CMTime(value: CMTimeValue(frameIdx), timescale: fps)
    adaptor.append(pb, withPresentationTime: pts)
}

input.markAsFinished()
let sem = DispatchSemaphore(value: 0)
writer.finishWriting { sem.signal() }
sem.wait()

if writer.status == .failed {
    fputs("Write failed: \(writer.error?.localizedDescription ?? "unknown")\n", stderr)
    exit(1)
}
print("4K_VIDEO_OK \(outPath)")

import AppKit
import Foundation
import Metal
import QuartzCore

private struct MetalShaderUniforms {
    var time: Float
    var resolution: SIMD2<Float>
    var speed: Float
    var intensity: Float
    var colorShift: Float
    var scale: Float
    var padding: Float
}

final class MetalWallpaperView: NSView {
    private let metalDevice: MTLDevice?
    private let commandQueue: MTLCommandQueue?
    private let library: MTLLibrary?
    private var pipelineState: MTLRenderPipelineState?
    private var currentPreset: ShaderPresetId = .aurora
    private var shaderParams: ShaderParameters = .standard

    private var timer: DispatchSourceTimer?
    private var timerSuspended = true
    private var isPaused = false
    private var targetFPS: Int = 30
    private var resolutionScale: Double = 0.75
    private var animationStart: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    private var accumulatedTime: Double = 0.0
    private var lastFrameTick: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()

    override init(frame frameRect: NSRect) {
        self.metalDevice = MTLCreateSystemDefaultDevice()
        self.commandQueue = metalDevice?.makeCommandQueue()
        self.library = try? metalDevice?.makeLibrary(source: MetalShaderSources.librarySource, options: nil)
        super.init(frame: frameRect)
        wantsLayer = true
        configureMetalLayer()
        rebuildPipeline(for: currentPreset)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        teardown()
    }

    override func makeBackingLayer() -> CALayer {
        let layer = CAMetalLayer()
        layer.device = metalDevice
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = true
        layer.maximumDrawableCount = 2
        layer.contentsGravity = .resize
        layer.isOpaque = true
        return layer
    }

    private func configureMetalLayer() {
        guard let metalLayer = layer as? CAMetalLayer else { return }
        metalLayer.device = metalDevice
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        metalLayer.maximumDrawableCount = 2
        metalLayer.contentsGravity = .resize
        updateDrawableSize()
    }

    override func layout() {
        super.layout()
        if let metalLayer = layer as? CAMetalLayer {
            metalLayer.frame = bounds
        }
        updateDrawableSize()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateDrawableSize()
    }

    func applyPreset(_ preset: ShaderPresetId, params: ShaderParameters) {
        shaderParams = params
        if preset != currentPreset || pipelineState == nil {
            currentPreset = preset
            rebuildPipeline(for: preset)
        }
        renderSingleFrame()
    }

    func updateShaderParams(_ params: ShaderParameters) {
        shaderParams = params
        if isPaused {
            renderSingleFrame()
        }
    }

    func applyRenderConfig(fps: Int, resolutionScale: Double, paused: Bool) {
        let clampedFPS = max(1, min(60, fps))
        let fpsChanged = clampedFPS != self.targetFPS
        let wasPaused = self.isPaused
        let scaleChanged = abs(self.resolutionScale - resolutionScale) > 0.01

        self.targetFPS = clampedFPS
        self.resolutionScale = max(0.35, min(1.0, resolutionScale))
        if scaleChanged {
            updateDrawableSize()
        }
        setPaused(paused)
        if !paused && !wasPaused && fpsChanged {
            restartTimer()
        }
    }

    func setPaused(_ paused: Bool) {
        if paused == isPaused && timer != nil {
            return
        }
        isPaused = paused
        if paused {
            accumulatedTime += max(0.0, CFAbsoluteTimeGetCurrent() - lastFrameTick)
            suspendTimer()
        } else {
            lastFrameTick = CFAbsoluteTimeGetCurrent()
            restartTimer()
        }
    }

    func teardown() {
        if let t = timer {
            if timerSuspended {
                t.resume()
                timerSuspended = false
            }
            t.cancel()
            timer = nil
        }
        pipelineState = nil
    }

    private func updateDrawableSize() {
        guard let metalLayer = layer as? CAMetalLayer else { return }
        let backingScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let effectiveScale = max(0.5, backingScale * resolutionScale)
        metalLayer.contentsScale = effectiveScale
        let w = max(64.0, bounds.width * effectiveScale)
        let h = max(64.0, bounds.height * effectiveScale)
        metalLayer.drawableSize = CGSize(width: w, height: h)
    }

    private func rebuildPipeline(for preset: ShaderPresetId) {
        guard let device = metalDevice,
              let lib = library,
              let vert = lib.makeFunction(name: "fullscreen_vertex"),
              let frag = lib.makeFunction(name: preset.fragmentFunctionName) else {
            return
        }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vert
        desc.fragmentFunction = frag
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        pipelineState = try? device.makeRenderPipelineState(descriptor: desc)
    }

    private func restartTimer() {
        if let existing = timer {
            if timerSuspended {
                existing.resume()
                timerSuspended = false
            }
            existing.cancel()
            timer = nil
        }
        guard !isPaused else { return }

        let t = DispatchSource.makeTimerSource(queue: DispatchQueue.main)
        let intervalNs = Int(1_000_000_000 / max(1, targetFPS))
        t.schedule(
            deadline: .now(),
            repeating: .nanoseconds(intervalNs),
            leeway: .milliseconds(4)
        )
        t.setEventHandler { [weak self] in
            self?.renderSingleFrame()
        }
        timer = t
        timerSuspended = false
        lastFrameTick = CFAbsoluteTimeGetCurrent()
        t.resume()
    }

    private func suspendTimer() {
        guard let t = timer, !timerSuspended else { return }
        t.suspend()
        timerSuspended = true
    }

    private func renderSingleFrame() {
        guard let metalLayer = layer as? CAMetalLayer,
              let queue = commandQueue,
              let pso = pipelineState else {
            return
        }
        if metalLayer.drawableSize.width < 16 || metalLayer.drawableSize.height < 16 {
            return
        }
        guard let drawable = metalLayer.nextDrawable(),
              let cmdBuf = queue.makeCommandBuffer() else {
            return
        }

        let now = CFAbsoluteTimeGetCurrent()
        if !isPaused {
            accumulatedTime += max(0.0, now - lastFrameTick)
            lastFrameTick = now
        }

        var uniforms = MetalShaderUniforms(
            time: Float(accumulatedTime),
            resolution: SIMD2<Float>(
                Float(metalLayer.drawableSize.width),
                Float(metalLayer.drawableSize.height)
            ),
            speed: Float(shaderParams.speed),
            intensity: Float(shaderParams.intensity),
            colorShift: Float(shaderParams.colorShift),
            scale: Float(shaderParams.scale),
            padding: 0.0
        )

        let passDesc = MTLRenderPassDescriptor()
        passDesc.colorAttachments[0].texture = drawable.texture
        passDesc.colorAttachments[0].loadAction = .dontCare
        passDesc.colorAttachments[0].storeAction = .store

        if let encoder = cmdBuf.makeRenderCommandEncoder(descriptor: passDesc) {
            encoder.setRenderPipelineState(pso)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<MetalShaderUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
        }
        cmdBuf.present(drawable)
        cmdBuf.commit()
    }

    /// 离线 GPU 单帧渲染，生成轻量缩略图落盘保存（避免常驻内存）。
    static func renderOffscreenImage(
        preset: ShaderPresetId,
        params: ShaderParameters = .standard,
        width: Int,
        height: Int,
        time: Float = 2.6
    ) -> NSImage? {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let lib = try? device.makeLibrary(source: MetalShaderSources.librarySource, options: nil),
              let vert = lib.makeFunction(name: "fullscreen_vertex"),
              let frag = lib.makeFunction(name: preset.fragmentFunctionName) else {
            return nil
        }

        let psoDesc = MTLRenderPipelineDescriptor()
        psoDesc.vertexFunction = vert
        psoDesc.fragmentFunction = frag
        psoDesc.colorAttachments[0].pixelFormat = .rgba8Unorm
        guard let pso = try? device.makeRenderPipelineState(descriptor: psoDesc) else {
            return nil
        }

        let texDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        texDesc.usage = [.renderTarget, .shaderRead]
        texDesc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: texDesc),
              let cmdBuf = queue.makeCommandBuffer() else {
            return nil
        }

        var uniforms = MetalShaderUniforms(
            time: time,
            resolution: SIMD2<Float>(Float(width), Float(height)),
            speed: Float(params.speed),
            intensity: Float(params.intensity),
            colorShift: Float(params.colorShift),
            scale: Float(params.scale),
            padding: 0.0
        )

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = tex
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0.05, 0.06, 0.08, 1.0)
        pass.colorAttachments[0].storeAction = .store

        if let enc = cmdBuf.makeRenderCommandEncoder(descriptor: pass) {
            enc.setRenderPipelineState(pso)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<MetalShaderUniforms>.stride, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }
        cmdBuf.commit()
        cmdBuf.waitUntilCompleted()

        let bytesPerRow = width * 4
        var rawBytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        tex.getBytes(
            &rawBytes,
            bytesPerRow: bytesPerRow,
            from: MTLRegionMake2D(0, 0, width, height),
            mipmapLevel: 0
        )

        let data = Data(rawBytes)
        guard let provider = CGDataProvider(data: data as CFData),
              let cgImage = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: bytesPerRow,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: true,
                  intent: .defaultIntent
              ) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: width, height: height))
    }

    @discardableResult
    static func writePresetThumbnail(preset: ShaderPresetId, to url: URL, width: Int = 360, height: Int = 225) -> Bool {
        guard let image = renderOffscreenImage(preset: preset, params: .standard, width: width, height: height, time: 2.6),
              let cgImg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return false
        }
        let rep = NSBitmapImageRep(cgImage: cgImg)
        let props: [NSBitmapImageRep.PropertyKey: Any] = [.compressionFactor: 0.85]
        guard let jpeg = rep.representation(using: .jpeg, properties: props) else {
            return false
        }
        return (try? jpeg.write(to: url, options: .atomic)) != nil
    }
}

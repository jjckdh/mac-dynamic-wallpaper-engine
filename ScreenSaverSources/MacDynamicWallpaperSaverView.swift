import AppKit
import Foundation
import ScreenSaver

@objc(MacDynamicWallpaperSaverView)
final class MacDynamicWallpaperSaverView: ScreenSaverView {
    private var metalView: MetalWallpaperView?
    private var videoView: VideoWallpaperView?
    private var currentPayload: SharedScreenSaverPayload?
    private var configSheetWindow: NSWindow?
    private var willStopObserver: NSObjectProtocol?

    override init?(frame: NSRect, isPreview: Bool) {
        super.init(frame: frame, isPreview: isPreview)
        animationTimeInterval = 1.0 / 30.0
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        currentPayload = SharedScreenSaverPayload.load()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        animationTimeInterval = 1.0 / 30.0
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        currentPayload = SharedScreenSaverPayload.load()
    }

    deinit {
        removeWillStopObserver()
        teardownActiveRenderer()
    }

    override func layout() {
        super.layout()
        metalView?.frame = bounds
        videoView?.frame = bounds
    }

    override func startAnimation() {
        super.startAnimation()
        installWillStopObserver()
        reloadRendererFromPayload()
    }

    override func stopAnimation() {
        removeWillStopObserver()
        teardownActiveRenderer()
        super.stopAnimation()
    }

    override var hasConfigureSheet: Bool {
        true
    }

    override var configureSheet: NSWindow? {
        if let existing = configSheetWindow {
            return existing
        }

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 226),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        panel.title = "Mac动态壁纸引擎 · 系统屏保插件"

        let root = NSView(frame: NSRect(x: 0, y: 0, width: 440, height: 226))

        let titleLabel = NSTextField(labelWithString: "基于Swift与Metal的macOS低功耗动态桌面渲染引擎系统")
        titleLabel.frame = NSRect(x: 24, y: 178, width: 392, height: 22)
        titleLabel.font = NSFont.systemFont(ofSize: 13.5, weight: .bold)

        let payload = SharedScreenSaverPayload.load()
        let activeDesc: String
        if let p = payload {
            let kindText = p.kind == .video ? "本地视频" : "Metal 着色器"
            activeDesc = "当前同步画面：\(p.title)（\(kindText) · \(p.targetFPS) FPS）"
        } else {
            activeDesc = "当前同步画面：极光流体波纹（默认 Metal 着色器）"
        }

        let statusLabel = NSTextField(labelWithString: activeDesc)
        statusLabel.frame = NSRect(x: 24, y: 142, width: 392, height: 20)
        statusLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)

        let hintLabel = NSTextField(wrappingLabelWithString: "请在「Mac动态壁纸引擎」主窗口切换 Metal 预设或本地 4K 视频，开启自动同步后系统屏保与锁屏将实时联动最新画面。")
        hintLabel.frame = NSRect(x: 24, y: 74, width: 392, height: 54)
        hintLabel.font = NSFont.systemFont(ofSize: 12)
        hintLabel.textColor = .secondaryLabelColor

        let openAppBtn = NSButton(title: "打开壁纸引擎主程序", target: self, action: #selector(handleOpenHostApp))
        openAppBtn.bezelStyle = .rounded
        openAppBtn.frame = NSRect(x: 24, y: 22, width: 168, height: 32)

        let doneBtn = NSButton(title: "完成", target: self, action: #selector(handleCloseSheet))
        doneBtn.bezelStyle = .rounded
        doneBtn.keyEquivalent = "\r"
        doneBtn.frame = NSRect(x: 326, y: 22, width: 90, height: 32)

        root.addSubview(titleLabel)
        root.addSubview(statusLabel)
        root.addSubview(hintLabel)
        root.addSubview(openAppBtn)
        root.addSubview(doneBtn)
        panel.contentView = root

        configSheetWindow = panel
        return panel
    }

    private func reloadRendererFromPayload() {
        let payload = SharedScreenSaverPayload.load()
        currentPayload = payload
        teardownActiveRenderer()

        let effectiveFPS = max(15, min(60, isPreview ? min(24, payload?.targetFPS ?? 24) : (payload?.targetFPS ?? 30)))
        let effectiveScale = isPreview ? min(0.5, payload?.resolutionScale ?? 0.5) : (payload?.resolutionScale ?? 0.75)

        if let p = payload,
           p.kind == .video,
           let path = p.videoPath,
           FileManager.default.isReadableFile(atPath: path) {
            let vv = VideoWallpaperView(frame: bounds)
            vv.autoresizingMask = [.width, .height]
            let playback = PlaybackConfig(
                muted: true,
                volume: 0.0,
                rate: max(0.25, min(2.0, p.playbackRate)),
                fillMode: p.fillMode
            )
            vv.loadVideo(
                path: path,
                bufferSeconds: p.videoBufferSeconds,
                playback: playback,
                paused: false
            )
            addSubview(vv)
            videoView = vv
            return
        }

        let mv = MetalWallpaperView(frame: bounds)
        mv.autoresizingMask = [.width, .height]
        mv.applyPreset(payload?.shaderPreset ?? .aurora, params: payload?.shaderParams ?? .standard)
        mv.applyRenderConfig(fps: effectiveFPS, resolutionScale: effectiveScale, paused: false)
        addSubview(mv)
        metalView = mv
    }

    private func teardownActiveRenderer() {
        if let mv = metalView {
            mv.teardown()
            mv.removeFromSuperview()
            metalView = nil
        }
        if let vv = videoView {
            vv.teardown()
            vv.removeFromSuperview()
            videoView = nil
        }
    }

    private func installWillStopObserver() {
        removeWillStopObserver()
        willStopObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.screensaver.willstop"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.teardownActiveRenderer()
        }
    }

    private func removeWillStopObserver() {
        if let observer = willStopObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
            willStopObserver = nil
        }
    }

    @objc private func handleSystemSaverWillStop() {
        teardownActiveRenderer()
    }

    @objc private func handleOpenHostApp() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "cn.ncu.mac-dynamic-wallpaper-engine") {
            let cfg = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.openApplication(at: url, configuration: cfg, completionHandler: nil)
        }
        handleCloseSheet()
    }

    @objc private func handleCloseSheet() {
        guard let sheet = configSheetWindow else { return }
        if let parent = sheet.sheetParent {
            parent.endSheet(sheet)
        } else {
            sheet.orderOut(nil)
        }
    }
}

import AppKit
import Foundation
import ScreenSaver

@objc(MacDynamicWallpaperSaverView)
final class MacDynamicWallpaperSaverView: ScreenSaverView {
    private var videoView: VideoWallpaperView?
    private var placeholderLabel: NSTextField?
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
        videoView?.frame = bounds
        if let label = placeholderLabel {
            let h: CGFloat = 28
            label.frame = NSRect(x: 24, y: (bounds.height - h) * 0.5, width: max(120, bounds.width - 48), height: h)
        }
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

        let titleLabel = NSTextField(labelWithString: "Mac动态壁纸引擎")
        titleLabel.frame = NSRect(x: 24, y: 178, width: 392, height: 22)
        titleLabel.font = NSFont.systemFont(ofSize: 13.5, weight: .bold)

        let payload = SharedScreenSaverPayload.load()
        let activeDesc: String
        if let p = payload, let path = p.videoPath, FileManager.default.isReadableFile(atPath: path) {
            activeDesc = "当前同步视频：\(p.title)"
        } else {
            activeDesc = "当前同步视频：尚未选择（请在主程序导入或下载视频壁纸）"
        }

        let statusLabel = NSTextField(labelWithString: activeDesc)
        statusLabel.frame = NSRect(x: 24, y: 142, width: 392, height: 20)
        statusLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)

        let hintLabel = NSTextField(wrappingLabelWithString: "请在「Mac动态壁纸引擎」主窗口导入本地 .mp4 / .mov / .m4v 视频或从创意工坊下载视频壁纸，开启自动同步后系统屏保与锁屏将实时联动最新画面。")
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

        if let p = payload,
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

        let label = NSTextField(labelWithString: "Mac动态壁纸引擎 · 请在主程序中选择视频壁纸")
        label.alignment = .center
        label.font = NSFont.systemFont(ofSize: isPreview ? 12 : 20, weight: .medium)
        label.textColor = NSColor.white.withAlphaComponent(0.75)
        let h: CGFloat = 28
        label.frame = NSRect(x: 24, y: (bounds.height - h) * 0.5, width: max(120, bounds.width - 48), height: h)
        addSubview(label)
        placeholderLabel = label
    }

    private func teardownActiveRenderer() {
        if let vv = videoView {
            vv.teardown()
            vv.removeFromSuperview()
            videoView = nil
        }
        if let label = placeholderLabel {
            label.removeFromSuperview()
            placeholderLabel = nil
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

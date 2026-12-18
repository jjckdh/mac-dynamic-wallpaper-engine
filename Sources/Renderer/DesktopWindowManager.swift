import AppKit
import CoreGraphics
import Foundation

private final class DesktopWallpaperWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

final class DesktopWindowManager {
    private struct DisplayHost {
        let window: DesktopWallpaperWindow
        let screenFrame: NSRect
        let container: NSView
        var metalView: MetalWallpaperView?
        var videoView: VideoWallpaperView?
        let clockOverlay: DesktopClockOverlay
    }

    private var hosts: [DisplayHost] = []
    private var currentWallpaper: WallpaperItem
    private var settings: EngineSettings
    private var effectiveFPS: Int
    private var isPaused: Bool = false

    init(initialWallpaper: WallpaperItem, settings: EngineSettings) {
        self.currentWallpaper = initialWallpaper
        self.settings = settings
        self.effectiveFPS = settings.powerPolicy.targetFPS
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScreenChange),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(
            self,
            selector: #selector(reassertDesktopWindows),
            name: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        teardownAllHosts()
    }

    func start() {
        rebuildDesktopWindows()
    }

    func screenCount() -> Int {
        max(1, NSScreen.screens.count)
    }

    func applyWallpaper(_ item: WallpaperItem) {
        let kindChanged = item.kind != currentWallpaper.kind
        currentWallpaper = item
        if hosts.isEmpty {
            rebuildDesktopWindows()
            return
        }
        if kindChanged {
            rebindRenderersInHosts()
        } else {
            updateActiveRendererContent()
        }
    }

    func updateShaderParams(_ params: ShaderParameters) {
        currentWallpaper.shaderParams = params
        for host in hosts {
            host.metalView?.updateShaderParams(params)
        }
    }

    func updateSettings(_ newSettings: EngineSettings, effectiveFPS: Int, paused: Bool) {
        self.settings = newSettings
        self.effectiveFPS = effectiveFPS
        self.isPaused = paused

        for host in hosts {
            host.metalView?.applyRenderConfig(
                fps: effectiveFPS,
                resolutionScale: newSettings.powerPolicy.resolutionScale,
                paused: paused
            )
            host.videoView?.applyBufferDuration(newSettings.powerPolicy.videoBufferSeconds)
            host.videoView?.applyPlaybackConfig(newSettings.playback)
            host.videoView?.setPaused(paused)
            host.clockOverlay.updateConfig(newSettings.clockOverlay, paused: paused)
        }
    }

    func applyGovernorState(effectiveFPS: Int, paused: Bool) {
        if self.effectiveFPS == effectiveFPS && self.isPaused == paused {
            return
        }
        self.effectiveFPS = effectiveFPS
        self.isPaused = paused

        for host in hosts {
            host.metalView?.applyRenderConfig(
                fps: effectiveFPS,
                resolutionScale: settings.powerPolicy.resolutionScale,
                paused: paused
            )
            host.videoView?.setPaused(paused)
            host.clockOverlay.updateConfig(settings.clockOverlay, paused: paused)
        }
    }

    func trimCaches() {
        autoreleasepool {
            for host in hosts {
                if currentWallpaper.kind == .metalShader {
                    host.videoView?.teardown()
                }
            }
            if isPaused {
                rebindRenderersInHosts()
            }
        }
    }

    static func shouldRebuildScreens(existingFrames: [NSRect], currentFrames: [NSRect]) -> Bool {
        guard existingFrames.count == currentFrames.count else {
            return true
        }
        let tol: CGFloat = 1.0
        for (lhs, rhs) in zip(existingFrames, currentFrames) {
            if abs(lhs.origin.x - rhs.origin.x) > tol ||
               abs(lhs.origin.y - rhs.origin.y) > tol ||
               abs(lhs.size.width - rhs.size.width) > tol ||
               abs(lhs.size.height - rhs.size.height) > tol {
                return true
            }
        }
        return false
    }

    @objc private func handleScreenChange() {
        let currentFrames = NSScreen.screens.map { $0.frame }
        let existingFrames = hosts.map { $0.screenFrame }
        guard Self.shouldRebuildScreens(existingFrames: existingFrames, currentFrames: currentFrames) else {
            reassertDesktopWindows()
            return
        }
        rebuildDesktopWindows()
    }

    @objc private func reassertDesktopWindows() {
        for host in hosts {
            if host.window.frame != host.screenFrame {
                host.window.setFrame(host.screenFrame, display: false)
            }
        }
    }

    private func rebuildDesktopWindows() {
        teardownAllHosts()
        let screens = NSScreen.screens
        let desktopLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) - 1)

        for screen in screens {
            let win = DesktopWallpaperWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false,
                screen: screen
            )
            win.level = desktopLevel
            win.ignoresMouseEvents = true
            win.isOpaque = false
            win.backgroundColor = .clear
            win.hasShadow = false
            win.canHide = false
            win.hidesOnDeactivate = false
            win.isMovable = false
            win.isMovableByWindowBackground = false
            win.animationBehavior = .none
            win.isReleasedWhenClosed = false
            win.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            win.setFrame(screen.frame, display: true)

            let container = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
            container.autoresizingMask = [.width, .height]
            win.contentView = container

            let clock = DesktopClockOverlay(frame: container.bounds)
            clock.autoresizingMask = [.width, .height]
            container.addSubview(clock)

            var host = DisplayHost(
                window: win,
                screenFrame: screen.frame,
                container: container,
                metalView: nil,
                videoView: nil,
                clockOverlay: clock
            )
            attachRenderer(to: &host)
            clock.removeFromSuperview()
            container.addSubview(clock)
            clock.updateConfig(settings.clockOverlay, paused: isPaused)

            win.orderFrontRegardless()
            hosts.append(host)
        }
    }

    private func rebindRenderersInHosts() {
        for idx in hosts.indices {
            hosts[idx].metalView?.teardown()
            hosts[idx].metalView?.removeFromSuperview()
            hosts[idx].metalView = nil

            hosts[idx].videoView?.teardown()
            hosts[idx].videoView?.removeFromSuperview()
            hosts[idx].videoView = nil

            attachRenderer(to: &hosts[idx])
            hosts[idx].clockOverlay.removeFromSuperview()
            hosts[idx].container.addSubview(hosts[idx].clockOverlay)
            hosts[idx].clockOverlay.updateConfig(settings.clockOverlay, paused: isPaused)
        }
    }

    private func attachRenderer(to host: inout DisplayHost) {
        let bounds = host.container.bounds
        switch currentWallpaper.kind {
        case .metalShader:
            let mv = MetalWallpaperView(frame: bounds)
            mv.autoresizingMask = [.width, .height]
            mv.applyPreset(currentWallpaper.shaderPreset ?? .aurora, params: currentWallpaper.shaderParams)
            mv.applyRenderConfig(
                fps: effectiveFPS,
                resolutionScale: settings.powerPolicy.resolutionScale,
                paused: isPaused
            )
            host.container.addSubview(mv)
            host.metalView = mv

        case .video:
            let vv = VideoWallpaperView(frame: bounds)
            vv.autoresizingMask = [.width, .height]
            if let path = currentWallpaper.videoPath, FileManager.default.fileExists(atPath: path) {
                vv.loadVideo(
                    path: path,
                    bufferSeconds: settings.powerPolicy.videoBufferSeconds,
                    playback: settings.playback,
                    paused: isPaused
                )
            }
            host.container.addSubview(vv)
            host.videoView = vv
        }
    }

    private func updateActiveRendererContent() {
        for host in hosts {
            switch currentWallpaper.kind {
            case .metalShader:
                host.metalView?.applyPreset(
                    currentWallpaper.shaderPreset ?? .aurora,
                    params: currentWallpaper.shaderParams
                )
            case .video:
                if let path = currentWallpaper.videoPath {
                    host.videoView?.loadVideo(
                        path: path,
                        bufferSeconds: settings.powerPolicy.videoBufferSeconds,
                        playback: settings.playback,
                        paused: isPaused
                    )
                }
            }
        }
    }

    private func teardownAllHosts() {
        for host in hosts {
            host.metalView?.teardown()
            host.videoView?.teardown()
            host.window.orderOut(nil)
            host.window.close()
        }
        hosts.removeAll()
    }
}

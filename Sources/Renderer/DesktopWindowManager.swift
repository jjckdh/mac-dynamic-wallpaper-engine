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
        let displayKey: String
        let isMain: Bool
        let window: DesktopWallpaperWindow
        let screenFrame: NSRect
        let container: NSView
        var videoView: VideoWallpaperView?
        var currentWallpaperID: String?
        let clockOverlay: DesktopClockOverlay
    }

    private var hosts: [DisplayHost] = []
    private var defaultWallpaper: WallpaperItem?
    private var perDisplayWallpapers: [String: WallpaperItem] = [:]
    private var settings: EngineSettings
    private var effectiveFPS: Int
    private var isPaused: Bool = false

    var onScreensChanged: (([DisplayDescriptor]) -> Void)?
    var onPlaybackError: ((String, String) -> Void)?

    init(
        initialWallpaper: WallpaperItem?,
        perDisplayWallpapers: [String: WallpaperItem] = [:],
        settings: EngineSettings
    ) {
        self.defaultWallpaper = initialWallpaper
        self.perDisplayWallpapers = perDisplayWallpapers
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

    static func currentDisplays() -> [DisplayDescriptor] {
        enumerateScreens().map(\.descriptor)
    }

    private static func enumerateScreens() -> [(screen: NSScreen, descriptor: DisplayDescriptor)] {
        let screens = NSScreen.screens
        var occurrences: [String: Int] = [:]
        var result: [(screen: NSScreen, descriptor: DisplayDescriptor)] = []
        result.reserveCapacity(screens.count)

        for (idx, screen) in screens.enumerated() {
            let displayID: CGDirectDisplayID
            if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                displayID = CGDirectDisplayID(num.uint32Value)
            } else {
                displayID = CGMainDisplayID()
            }

            let vendor = CGDisplayVendorNumber(displayID)
            let model = CGDisplayModelNumber(displayID)
            let serial = CGDisplaySerialNumber(displayID)
            let baseKey = "disp-\(vendor)-\(model)-\(serial)"
            let count = (occurrences[baseKey] ?? 0) + 1
            occurrences[baseKey] = count
            let key = count == 1 ? baseKey : "\(baseKey)#\(count)"

            let isMain = (CGDisplayIsMain(displayID) != 0) || (screens.count == 1)
            let scale = screen.backingScaleFactor
            let pxW = Int((screen.frame.width * scale).rounded())
            let pxH = Int((screen.frame.height * scale).rounded())
            let rawName = screen.localizedName.trimmingCharacters(in: .whitespacesAndNewlines)
            let localizedName = rawName.isEmpty ? (isMain ? "主显示器" : "外接显示器 \(idx + 1)") : rawName

            let descriptor = DisplayDescriptor(
                key: key,
                index: idx + 1,
                localizedName: localizedName,
                resolutionText: "\(pxW)×\(pxH)",
                isMain: isMain
            )
            result.append((screen: screen, descriptor: descriptor))
        }
        return result
    }

    func start() {
        rebuildDesktopWindows()
    }

    func screenCount() -> Int {
        max(1, NSScreen.screens.count)
    }

    func applyWallpaper(_ item: WallpaperItem?) {
        applyWallpapers(defaultWallpaper: item, perDisplay: [:])
    }

    func applyWallpapers(defaultWallpaper: WallpaperItem?, perDisplay: [String: WallpaperItem]) {
        self.defaultWallpaper = defaultWallpaper
        self.perDisplayWallpapers = perDisplay
        guard defaultWallpaper != nil || !perDisplay.isEmpty else {
            teardownAllHosts()
            return
        }
        if hosts.isEmpty {
            rebuildDesktopWindows()
        } else {
            updateActiveRendererContent()
        }
    }

    func updateSettings(_ newSettings: EngineSettings, effectiveFPS: Int, paused: Bool) {
        self.settings = newSettings
        self.effectiveFPS = effectiveFPS
        self.isPaused = paused

        let hasMainHost = hosts.contains(where: \.isMain)
        for (idx, host) in hosts.enumerated() {
            let allowAudio = host.isMain || (!hasMainHost && idx == 0)
            host.videoView?.applyBufferDuration(newSettings.powerPolicy.videoBufferSeconds)
            host.videoView?.applyPlaybackConfig(playbackConfig(forHostAllowingAudio: allowAudio))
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
            host.videoView?.setPaused(paused)
            host.clockOverlay.updateConfig(settings.clockOverlay, paused: paused)
        }
    }

    func trimCaches() {
        autoreleasepool {
            if defaultWallpaper == nil && perDisplayWallpapers.isEmpty {
                teardownAllHosts()
            } else if isPaused {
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

    static func shouldRebuildScreens(
        existingFrames: [NSRect],
        currentFrames: [NSRect],
        existingKeys: [String],
        currentKeys: [String]
    ) -> Bool {
        if existingKeys != currentKeys {
            return true
        }
        return shouldRebuildScreens(existingFrames: existingFrames, currentFrames: currentFrames)
    }

    @objc private func handleScreenChange() {
        let entries = Self.enumerateScreens()
        onScreensChanged?(entries.map(\.descriptor))
        guard defaultWallpaper != nil || !perDisplayWallpapers.isEmpty else { return }

        let currentFrames = entries.map { $0.screen.frame }
        let currentKeys = entries.map { $0.descriptor.key }
        let existingFrames = hosts.map(\.screenFrame)
        let existingKeys = hosts.map(\.displayKey)

        guard Self.shouldRebuildScreens(
            existingFrames: existingFrames,
            currentFrames: currentFrames,
            existingKeys: existingKeys,
            currentKeys: currentKeys
        ) else {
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

    private func resolvedWallpaper(for displayKey: String) -> WallpaperItem? {
        perDisplayWallpapers[displayKey] ?? defaultWallpaper
    }

    private func playbackConfig(forHostAllowingAudio allowAudio: Bool) -> PlaybackConfig {
        if allowAudio || settings.playback.muted {
            return settings.playback
        }
        return PlaybackConfig(
            muted: true,
            volume: 0.0,
            rate: settings.playback.rate,
            fillMode: settings.playback.fillMode
        )
    }

    private func rebuildDesktopWindows() {
        teardownAllHosts()
        guard defaultWallpaper != nil || !perDisplayWallpapers.isEmpty else { return }
        let entries = Self.enumerateScreens()
        let hasMainScreen = entries.contains { $0.descriptor.isMain }
        let desktopLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) - 1)

        for (idx, entry) in entries.enumerated() {
            let screen = entry.screen
            let descriptor = entry.descriptor
            let allowAudio = descriptor.isMain || (!hasMainScreen && idx == 0)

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
                displayKey: descriptor.key,
                isMain: descriptor.isMain,
                window: win,
                screenFrame: screen.frame,
                container: container,
                videoView: nil,
                currentWallpaperID: nil,
                clockOverlay: clock
            )
            attachRenderer(to: &host, allowAudio: allowAudio)
            clock.removeFromSuperview()
            container.addSubview(clock)
            clock.updateConfig(settings.clockOverlay, paused: isPaused)

            win.orderFrontRegardless()
            hosts.append(host)
        }
    }

    private func rebindRenderersInHosts() {
        let hasMainHost = hosts.contains(where: \.isMain)
        for idx in hosts.indices {
            hosts[idx].videoView?.teardown()
            hosts[idx].videoView?.removeFromSuperview()
            hosts[idx].videoView = nil
            hosts[idx].currentWallpaperID = nil

            let allowAudio = hosts[idx].isMain || (!hasMainHost && idx == 0)
            attachRenderer(to: &hosts[idx], allowAudio: allowAudio)
            hosts[idx].clockOverlay.removeFromSuperview()
            hosts[idx].container.addSubview(hosts[idx].clockOverlay)
            hosts[idx].clockOverlay.updateConfig(settings.clockOverlay, paused: isPaused)
        }
    }

    private func attachRenderer(to host: inout DisplayHost, allowAudio: Bool) {
        let bounds = host.container.bounds
        let vv = VideoWallpaperView(frame: bounds)
        vv.autoresizingMask = [.width, .height]
        vv.onPlaybackError = { [weak self] path, detail in
            self?.onPlaybackError?(path, detail)
        }
        let target = resolvedWallpaper(for: host.displayKey)
        if let path = target?.videoPath, FileManager.default.fileExists(atPath: path) {
            vv.loadVideo(
                path: path,
                bufferSeconds: settings.powerPolicy.videoBufferSeconds,
                playback: playbackConfig(forHostAllowingAudio: allowAudio),
                paused: isPaused
            )
            host.currentWallpaperID = target?.id
        } else {
            host.currentWallpaperID = nil
        }
        host.container.addSubview(vv)
        host.videoView = vv
    }

    private func updateActiveRendererContent() {
        let hasMainHost = hosts.contains(where: \.isMain)
        for idx in hosts.indices {
            let target = resolvedWallpaper(for: hosts[idx].displayKey)
            let allowAudio = hosts[idx].isMain || (!hasMainHost && idx == 0)
            let targetPlayback = playbackConfig(forHostAllowingAudio: allowAudio)

            guard target?.id != hosts[idx].currentWallpaperID else {
                hosts[idx].videoView?.applyPlaybackConfig(targetPlayback)
                hosts[idx].videoView?.setPaused(isPaused)
                continue
            }

            if let path = target?.videoPath, FileManager.default.fileExists(atPath: path) {
                if hosts[idx].videoView == nil {
                    attachRenderer(to: &hosts[idx], allowAudio: allowAudio)
                    hosts[idx].clockOverlay.removeFromSuperview()
                    hosts[idx].container.addSubview(hosts[idx].clockOverlay)
                    hosts[idx].clockOverlay.updateConfig(settings.clockOverlay, paused: isPaused)
                } else {
                    hosts[idx].videoView?.loadVideo(
                        path: path,
                        bufferSeconds: settings.powerPolicy.videoBufferSeconds,
                        playback: targetPlayback,
                        paused: isPaused
                    )
                    hosts[idx].currentWallpaperID = target?.id
                }
            } else {
                hosts[idx].videoView?.teardown()
                hosts[idx].currentWallpaperID = nil
            }
        }
    }

    private func teardownAllHosts() {
        for host in hosts {
            host.videoView?.teardown()
            host.window.orderOut(nil)
            host.window.close()
        }
        hosts.removeAll()
    }
}

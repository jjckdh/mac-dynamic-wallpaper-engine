import AppKit
import Darwin
import Foundation

final class SystemScreenSaverService {
    static let bundleName = "MacDynamicWallpaper.saver"
    static let systemPreferencesURL = URL(string: "x-apple.systempreferences:com.apple.ScreenSaver-Settings.extension")!

    let sharedDirectory: URL
    let installDirectory: URL

    init(
        sharedDirectory: URL = SharedScreenSaverPayload.defaultSharedDirectory,
        installDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Screen Savers", isDirectory: true)
    ) {
        self.sharedDirectory = sharedDirectory
        self.installDirectory = installDirectory
    }

    var installedBundleURL: URL {
        installDirectory.appendingPathComponent(Self.bundleName, isDirectory: true)
    }

    func isPluginInstalled() -> Bool {
        let execURL = installedBundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("MacOS", isDirectory: true)
            .appendingPathComponent("MacDynamicWallpaperSaver")
        return FileManager.default.fileExists(atPath: execURL.path)
    }

    func locateBundledSaver() -> URL? {
        var candidates: [URL] = []
        if let resourceURL = Bundle.main.resourceURL {
            candidates.append(resourceURL.appendingPathComponent(Self.bundleName, isDirectory: true))
        }
        let bundleParent = Bundle.main.bundleURL.deletingLastPathComponent()
        candidates.append(bundleParent.appendingPathComponent(Self.bundleName, isDirectory: true))

        let execDir = URL(fileURLWithPath: CommandLine.arguments.first ?? "").deletingLastPathComponent()
        let repoDist = execDir.deletingLastPathComponent().appendingPathComponent("dist", isDirectory: true)
        candidates.append(repoDist.appendingPathComponent(Self.bundleName, isDirectory: true))

        let cwdDist = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            .appendingPathComponent("dist", isDirectory: true)
        candidates.append(cwdDist.appendingPathComponent(Self.bundleName, isDirectory: true))

        let fm = FileManager.default
        for candidate in candidates {
            let exec = candidate.appendingPathComponent("Contents/MacOS/MacDynamicWallpaperSaver")
            if fm.fileExists(atPath: exec.path) {
                return candidate
            }
        }
        return nil
    }

    @discardableResult
    func installOrUpdatePlugin() throws -> URL {
        guard let sourceBundle = locateBundledSaver() else {
            throw NSError(
                domain: "SystemScreenSaverService",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "未在应用资源目录中找到 \(Self.bundleName) 系统屏保插件包"]
            )
        }

        let fm = FileManager.default
        try fm.createDirectory(at: installDirectory, withIntermediateDirectories: true)

        let destination = installedBundleURL
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.copyItem(at: sourceBundle, to: destination)

        let execURL = destination.appendingPathComponent("Contents/MacOS/MacDynamicWallpaperSaver")
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: execURL.path)
        clearQuarantineRecursively(at: destination)
        let now = Date()
        try? fm.setAttributes([.modificationDate: now], ofItemAtPath: destination.path)
        try? fm.setAttributes([.modificationDate: now], ofItemAtPath: installDirectory.path)
        refreshSystemScreenSaverCatalog()
        return destination
    }

    func revealInstalledPluginInFinder() {
        let fm = FileManager.default
        if fm.fileExists(atPath: installedBundleURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([installedBundleURL])
        } else {
            try? fm.createDirectory(at: installDirectory, withIntermediateDirectories: true)
            NSWorkspace.shared.open(installDirectory)
        }
    }

    private func refreshSystemScreenSaverCatalog() {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        proc.arguments = ["WallpaperLegacyExtension"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
        } catch {
            // Non-fatal: older macOS versions may not have WallpaperLegacyExtension.
        }
    }

    @discardableResult
    func syncActiveWallpaper(item: WallpaperItem?, settings: EngineSettings) throws -> SharedScreenSaverPayload {
        let fm = FileManager.default
        try fm.createDirectory(at: sharedDirectory, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sharedDirectory.path)

        var resolvedVideoPath: String? = nil
        if let item, item.kind == .video, let srcPath = item.videoPath, fm.fileExists(atPath: srcPath) {
            let srcURL = URL(fileURLWithPath: srcPath)
            let ext = srcURL.pathExtension.isEmpty ? "mp4" : srcURL.pathExtension.lowercased()
            let hashPrefix = String(item.sha256.prefix(12))
            let dstFile = sharedDirectory.appendingPathComponent("active_video_\(hashPrefix).\(ext)")

            let srcSize = (try? fm.attributesOfItem(atPath: srcURL.path)[.size] as? NSNumber)?.uint64Value ?? 0
            let dstSize = (try? fm.attributesOfItem(atPath: dstFile.path)[.size] as? NSNumber)?.uint64Value ?? UInt64.max

            if !fm.fileExists(atPath: dstFile.path) || srcSize != dstSize {
                let tmpFile = sharedDirectory.appendingPathComponent("active_video_tmp_\(UUID().uuidString).\(ext)")
                if fm.fileExists(atPath: tmpFile.path) {
                    try? fm.removeItem(at: tmpFile)
                }
                try fm.copyItem(at: srcURL, to: tmpFile)
                if fm.fileExists(atPath: dstFile.path) {
                    try fm.removeItem(at: dstFile)
                }
                try fm.moveItem(at: tmpFile, to: dstFile)
            }
            try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: dstFile.path)
            resolvedVideoPath = dstFile.path
            pruneOldSharedVideos(keepingFileName: dstFile.lastPathComponent)
        } else {
            pruneOldSharedVideos(keepingFileName: nil)
        }

        let payload = SharedScreenSaverPayload(
            kind: .video,
            title: item?.title ?? "未选择视频壁纸",
            videoPath: resolvedVideoPath,
            fillMode: settings.playback.fillMode,
            playbackRate: settings.playback.rate,
            targetFPS: settings.powerPolicy.targetFPS,
            resolutionScale: settings.powerPolicy.resolutionScale,
            videoBufferSeconds: settings.powerPolicy.videoBufferSeconds,
            updatedAt: Date().timeIntervalSince1970
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(payload)
        let configURL = sharedDirectory.appendingPathComponent(SharedScreenSaverPayload.configFileName)
        try data.write(to: configURL, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: configURL.path)
        return payload
    }

    func openSystemScreenSaverSettings() {
        if !NSWorkspace.shared.open(Self.systemPreferencesURL) {
            let legacyPane = URL(fileURLWithPath: "/System/Library/PreferencePanes/DesktopScreenEffectsPref.prefPane")
            NSWorkspace.shared.open(legacyPane)
        }
    }

    private func pruneOldSharedVideos(keepingFileName: String?) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: sharedDirectory, includingPropertiesForKeys: nil) else {
            return
        }
        for url in entries where url.lastPathComponent.hasPrefix("active_video_") {
            if let keep = keepingFileName, url.lastPathComponent == keep {
                continue
            }
            try? fm.removeItem(at: url)
        }
    }

    private func clearQuarantineRecursively(at rootURL: URL) {
        let fm = FileManager.default
        let attrName = "com.apple.quarantine"
        _ = removexattr(rootURL.path, attrName, XATTR_NOFOLLOW)
        if let enumerator = fm.enumerator(at: rootURL, includingPropertiesForKeys: nil) {
            for case let itemURL as URL in enumerator {
                _ = removexattr(itemURL.path, attrName, XATTR_NOFOLLOW)
            }
        }
    }

    static func writePluginPreviewImage(to url: URL, width: Int = 1140, height: Int = 680) -> Bool {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        guard let bitmap = rep, let ctx = NSGraphicsContext(bitmapImageRep: bitmap) else {
            return false
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        let canvas = NSRect(x: 0, y: 0, width: width, height: height)
        if let gradient = NSGradient(colors: [
            NSColor(srgbRed: 0.06, green: 0.08, blue: 0.13, alpha: 1.0),
            NSColor(srgbRed: 0.11, green: 0.16, blue: 0.24, alpha: 1.0),
            NSColor(srgbRed: 0.20, green: 0.13, blue: 0.11, alpha: 1.0),
        ]) {
            gradient.draw(in: canvas, angle: 35)
        } else {
            NSColor.black.setFill()
            canvas.fill()
        }

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center

        let dateStr = NSString(string: "12月14日 星期一")
        dateStr.draw(
            in: NSRect(x: 0, y: CGFloat(height) * 0.78, width: CGFloat(width), height: 28),
            withAttributes: [
                .font: NSFont.systemFont(ofSize: 20, weight: .semibold),
                .foregroundColor: NSColor.white.withAlphaComponent(0.90),
                .paragraphStyle: paragraph
            ]
        )

        let timeStr = NSString(string: "09:42")
        timeStr.draw(
            in: NSRect(x: 0, y: CGFloat(height) * 0.59, width: CGFloat(width), height: 118),
            withAttributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 102, weight: .bold),
                .foregroundColor: NSColor.white.withAlphaComponent(0.94),
                .paragraphStyle: paragraph
            ]
        )

        let hintStr = NSString(string: "macOS 系统原生屏保与锁屏动态渲染 · MacDynamicWallpaper.saver")
        hintStr.draw(
            in: NSRect(x: 0, y: 28, width: CGFloat(width), height: 24),
            withAttributes: [
                .font: NSFont.systemFont(ofSize: 13.5, weight: .medium),
                .foregroundColor: NSColor.white.withAlphaComponent(0.76),
                .paragraphStyle: paragraph
            ]
        )

        NSGraphicsContext.restoreGraphicsState()
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            return false
        }
        return (try? png.write(to: url, options: .atomic)) != nil
    }
}

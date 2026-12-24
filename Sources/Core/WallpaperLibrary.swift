import AVFoundation
import AppKit
import Darwin
import Foundation

enum VideoAccessStatus: Equatable {
    case available
    case iCloudPlaceholder(URL)
    case permissionDenied(String)
    case missing(String)
}

enum WallpaperLibraryError: LocalizedError {
    case unsupportedFormat(String)
    case duplicateVideo(String)
    case fileNotFound(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let ext):
            return "暂不支持的视频格式: .\(ext)（请导入 .mp4 / .mov / .m4v）"
        case .duplicateVideo(let title):
            return "SHA-256 指纹已存在，跳过重复导入: \(title)"
        case .fileNotFound(let path):
            return "文件不存在: \(path)"
        }
    }
}

final class WallpaperLibrary {
    let baseDirectory: URL
    let mediaDirectory: URL
    let thumbsDirectory: URL
    let catalogURL: URL
    let settingsURL: URL

    private(set) var items: [WallpaperItem] = []
    var settings: EngineSettings = .defaultSettings

    init(customDirectory: URL? = nil) {
        if let custom = customDirectory {
            self.baseDirectory = custom
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            self.baseDirectory = appSupport.appendingPathComponent("MacDynamicWallpaperEngine", isDirectory: true)
        }
        self.mediaDirectory = baseDirectory.appendingPathComponent("media", isDirectory: true)
        self.thumbsDirectory = baseDirectory.appendingPathComponent("thumbnails", isDirectory: true)
        self.catalogURL = baseDirectory.appendingPathComponent("catalog.json")
        self.settingsURL = baseDirectory.appendingPathComponent("settings.json")

        ensureDirectories()
        loadOrSeed()
    }

    private func ensureDirectories() {
        let fm = FileManager.default
        try? fm.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        try? fm.createDirectory(at: mediaDirectory, withIntermediateDirectories: true)
        try? fm.createDirectory(at: thumbsDirectory, withIntermediateDirectories: true)
    }

    func loadOrSeed() {
        let decoder = JSONDecoder()
        if let sData = try? Data(contentsOf: settingsURL),
           let decodedSettings = try? decoder.decode(EngineSettings.self, from: sData) {
            settings = decodedSettings
        }

        var migratedLegacyEntries = false
        if let cData = try? Data(contentsOf: catalogURL) {
            if let rawArray = try? JSONSerialization.jsonObject(with: cData) as? [[String: Any]] {
                var loaded: [WallpaperItem] = []
                for entry in rawArray {
                    if let kind = entry["kind"] as? String, kind != WallpaperKind.video.rawValue {
                        migratedLegacyEntries = true
                        continue
                    }
                    if let entryData = try? JSONSerialization.data(withJSONObject: entry),
                       let decoded = try? decoder.decode(WallpaperItem.self, from: entryData) {
                        loaded.append(decoded)
                    } else {
                        migratedLegacyEntries = true
                    }
                }
                items = loaded
            } else {
                items = []
            }
        } else {
            items = []
            saveCatalog()
            saveSettings()
        }

        if migratedLegacyEntries {
            saveCatalog()
        }

        var settingsDirty = false
        if items.isEmpty {
            if !settings.activeWallpaperId.isEmpty {
                settings.activeWallpaperId = ""
                settingsDirty = true
            }
            if !settings.displayWallpaperIds.isEmpty {
                settings.displayWallpaperIds.removeAll()
                settingsDirty = true
            }
        } else {
            if items.first(where: { $0.id == settings.activeWallpaperId }) == nil,
               let first = items.first {
                settings.activeWallpaperId = first.id
                settingsDirty = true
            }
            let validIDs = Set(items.map(\.id))
            let pruned = settings.displayWallpaperIds.filter { validIDs.contains($0.value) }
            if pruned.count != settings.displayWallpaperIds.count {
                settings.displayWallpaperIds = pruned
                settingsDirty = true
            }
        }
        if settingsDirty {
            saveSettings()
        }
    }

    func saveCatalog() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(items) {
            try? data.write(to: catalogURL, options: .atomic)
        }
    }

    func saveSettings() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(settings) {
            try? data.write(to: settingsURL, options: .atomic)
        }
    }

    func activeWallpaper() -> WallpaperItem? {
        if let match = items.first(where: { $0.id == settings.activeWallpaperId }) {
            return match
        }
        return items.first
    }

    func wallpaper(forDisplayKey displayKey: String?) -> WallpaperItem? {
        if let key = displayKey,
           let assignedID = settings.displayWallpaperIds[key],
           let match = items.first(where: { $0.id == assignedID }) {
            return match
        }
        return activeWallpaper()
    }

    func perDisplayWallpapers() -> [String: WallpaperItem] {
        var result: [String: WallpaperItem] = [:]
        for (displayKey, wallpaperID) in settings.displayWallpaperIds {
            if let match = items.first(where: { $0.id == wallpaperID }) {
                result[displayKey] = match
            }
        }
        return result
    }

    func setActiveWallpaper(id: String) {
        guard items.contains(where: { $0.id == id }) else { return }
        settings.activeWallpaperId = id
        saveSettings()
    }

    func setWallpaper(id: String, forDisplayKey displayKey: String?) {
        guard items.contains(where: { $0.id == id }) else { return }
        if let key = displayKey, !key.isEmpty {
            settings.displayWallpaperIds[key] = id
            if settings.activeWallpaperId.isEmpty {
                settings.activeWallpaperId = id
            }
        } else {
            settings.activeWallpaperId = id
            settings.displayWallpaperIds.removeAll()
        }
        saveSettings()
    }

    func clearAllDisplayOverrides() {
        guard !settings.displayWallpaperIds.isEmpty else { return }
        settings.displayWallpaperIds.removeAll()
        saveSettings()
    }

    func assignedDisplayBadges(forWallpaperID id: String, displays: [DisplayDescriptor]) -> [String] {
        guard displays.count > 1 || !settings.displayWallpaperIds.isEmpty else {
            return []
        }
        var badges: [String] = []
        for display in displays {
            if wallpaper(forDisplayKey: display.key)?.id == id {
                badges.append(display.shortBadge)
            }
        }
        return badges
    }

    func toggleFavorite(id: String) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].isFavorite.toggle()
        saveCatalog()
    }

    @discardableResult
    func removeWallpaper(id: String) -> Bool {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return false }
        let removed = items[idx]
        if let videoPath = removed.videoPath {
            try? FileManager.default.removeItem(atPath: videoPath)
        }
        if !removed.thumbnailPath.isEmpty {
            try? FileManager.default.removeItem(atPath: removed.thumbnailPath)
        }
        items.remove(at: idx)
        var settingsChanged = false
        if settings.activeWallpaperId == id {
            settings.activeWallpaperId = items.first?.id ?? ""
            settingsChanged = true
        }
        let filteredOverrides = settings.displayWallpaperIds.filter { $0.value != id }
        if filteredOverrides.count != settings.displayWallpaperIds.count {
            settings.displayWallpaperIds = filteredOverrides
            settingsChanged = true
        }
        if settingsChanged {
            saveSettings()
        }
        saveCatalog()
        return true
    }

    static func iCloudPlaceholderURL(forVideoPath path: String) -> URL? {
        let url = URL(fileURLWithPath: path)
        let placeholder = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).icloud")
        return FileManager.default.fileExists(atPath: placeholder.path) ? placeholder : nil
    }

    static func triggerICloudDownload(at url: URL) -> Bool {
        do {
            try FileManager.default.startDownloadingUbiquitousItem(at: url)
            return true
        } catch {
            return false
        }
    }

    static func videoAccessStatus(for item: WallpaperItem) -> VideoAccessStatus {
        guard let path = item.videoPath?.trimmingCharacters(in: .whitespacesAndNewlines),
              !path.isEmpty else {
            return .missing("")
        }
        let fm = FileManager.default
        let fileURL = URL(fileURLWithPath: path)
        if fm.isReadableFile(atPath: path) {
            if let values = try? fileURL.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]),
               values.ubiquitousItemDownloadingStatus == .notDownloaded {
                return .iCloudPlaceholder(fileURL)
            }
            return .available
        }

        if Darwin.access(path, R_OK) != 0 && (errno == EACCES || errno == EPERM) {
            return .permissionDenied(path)
        }
        let parentPath = fileURL.deletingLastPathComponent().path
        if !parentPath.isEmpty && Darwin.access(parentPath, R_OK | X_OK) != 0 && (errno == EACCES || errno == EPERM) {
            return .permissionDenied(path)
        }
        if let stub = iCloudPlaceholderURL(forVideoPath: path) {
            return .iCloudPlaceholder(stub)
        }
        return .missing(path)
    }

    func isVideoFileAvailable(_ item: WallpaperItem) -> Bool {
        Self.videoAccessStatus(for: item) == .available
    }

    @discardableResult
    func relinkVideoFile(id: String, to newURL: URL) -> WallpaperItem? {
        let fm = FileManager.default
        guard fm.isReadableFile(atPath: newURL.path),
              let idx = items.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        let attrs = try? fm.attributesOfItem(atPath: newURL.path)
        let sizeBytes = (attrs?[.size] as? UInt64) ?? items[idx].fileSizeBytes
        items[idx].videoPath = newURL.path
        items[idx].fileSizeBytes = sizeBytes
        saveCatalog()
        return items[idx]
    }

    @discardableResult
    func repairMissingVideoPaths(searchDirectories: [URL], localSteamWorkshopDir: URL? = nil) -> Int {
        let fm = FileManager.default
        let videoExts = Set(["mp4", "mov", "m4v"])
        var repairedCount = 0

        for idx in items.indices {
            if isVideoFileAvailable(items[idx]) {
                continue
            }

            let oldPath = items[idx].videoPath ?? ""
            let oldFileName = oldPath.isEmpty ? "" : URL(fileURLWithPath: oldPath).lastPathComponent
            let wid = items[idx].workshopItemID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            var foundURL: URL?

            for dir in searchDirectories {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else {
                    continue
                }
                if !oldFileName.isEmpty {
                    let exact = dir.appendingPathComponent(oldFileName)
                    if fm.isReadableFile(atPath: exact.path) {
                        foundURL = exact
                        break
                    }
                }
                if !wid.isEmpty,
                   let children = try? fm.contentsOfDirectory(
                       at: dir,
                       includingPropertiesForKeys: [.isRegularFileKey],
                       options: [.skipsHiddenFiles]
                   ) {
                    if let match = children.first(where: { child in
                        let ext = child.pathExtension.lowercased()
                        guard videoExts.contains(ext), fm.isReadableFile(atPath: child.path) else {
                            return false
                        }
                        let stem = child.deletingPathExtension().lastPathComponent
                        return stem.hasSuffix("_\(wid)") || stem.contains("_\(wid)_")
                    }) {
                        foundURL = match
                        break
                    }
                }
            }

            if foundURL == nil, !wid.isEmpty, let steamDir = localSteamWorkshopDir, let targetDir = searchDirectories.first {
                let pkgDir = steamDir.appendingPathComponent(wid, isDirectory: true)
                let manifestURL = pkgDir.appendingPathComponent("project.json")
                if let mData = try? Data(contentsOf: manifestURL),
                   let manifest = try? JSONSerialization.jsonObject(with: mData) as? [String: Any],
                   let relFile = (manifest["file"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !relFile.isEmpty {
                    let ext = URL(fileURLWithPath: relFile).pathExtension.lowercased()
                    let resolvedPkg = pkgDir.standardizedFileURL.resolvingSymlinksInPath()
                    let srcVideo = pkgDir.appendingPathComponent(relFile).standardizedFileURL.resolvingSymlinksInPath()
                    let prefix = resolvedPkg.path.hasSuffix("/") ? resolvedPkg.path : (resolvedPkg.path + "/")
                    if videoExts.contains(ext), srcVideo.path.hasPrefix(prefix), fm.isReadableFile(atPath: srcVideo.path) {
                        try? fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
                        let dstURL = buildUniqueTargetURL(
                            in: targetDir,
                            title: items[idx].title,
                            workshopItemID: wid,
                            ext: ext,
                            hashPrefix: String(items[idx].sha256.prefix(6)),
                            fallbackStem: "workshop"
                        )
                        if !fm.fileExists(atPath: dstURL.path) {
                            try? fm.copyItem(at: srcVideo, to: dstURL)
                        }
                        if fm.isReadableFile(atPath: dstURL.path) {
                            foundURL = dstURL
                        }
                    }
                }
            }

            if let foundURL {
                let attrs = try? fm.attributesOfItem(atPath: foundURL.path)
                items[idx].videoPath = foundURL.path
                if let sz = attrs?[.size] as? UInt64, sz > 0 {
                    items[idx].fileSizeBytes = sz
                }
                repairedCount += 1
            }
        }

        if repairedCount > 0 {
            saveCatalog()
        }
        return repairedCount
    }

    func findWallpaper(workshopItemID: String?, title: String) -> WallpaperItem? {
        if let wid = workshopItemID?.trimmingCharacters(in: .whitespacesAndNewlines), !wid.isEmpty,
           let match = items.first(where: { $0.workshopItemID == wid }) {
            return match
        }
        return items.first(where: { $0.title == title })
    }

    static func sanitizedFileStem(_ raw: String, fallback: String) -> String {
        let invalidChars = CharacterSet(charactersIn: "/\\:*?\"<>|")
            .union(.controlCharacters)
            .union(.newlines)
        let replaced = raw.unicodeScalars.map { invalidChars.contains($0) ? " " : String($0) }.joined()
        let collapsed = replaced
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        guard !collapsed.isEmpty else { return fallback }
        return String(collapsed.prefix(64)).trimmingCharacters(in: CharacterSet(charactersIn: " ."))
    }

    private func buildUniqueTargetURL(
        in directory: URL,
        title: String,
        workshopItemID: String?,
        ext: String,
        hashPrefix: String,
        fallbackStem: String
    ) -> URL {
        let stem = Self.sanitizedFileStem(title, fallback: fallbackStem)
        let baseName: String
        if let wid = workshopItemID?.trimmingCharacters(in: .whitespacesAndNewlines), !wid.isEmpty {
            baseName = "\(stem)_\(wid)"
        } else {
            baseName = stem
        }
        let primaryURL = directory.appendingPathComponent("\(baseName).\(ext)")
        if !FileManager.default.fileExists(atPath: primaryURL.path) {
            return primaryURL
        }
        return directory.appendingPathComponent("\(baseName)_\(hashPrefix).\(ext)")
    }

    func importVideo(
        from sourceURL: URL,
        customTitle: String? = nil,
        workshopItemID: String? = nil,
        destinationDirectory: URL? = nil
    ) throws -> WallpaperItem {
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            throw WallpaperLibraryError.fileNotFound(sourceURL.path)
        }
        let ext = sourceURL.pathExtension.lowercased()
        guard ["mp4", "mov", "m4v"].contains(ext) else {
            throw WallpaperLibraryError.unsupportedFormat(ext)
        }

        let hash = try CryptoHash.sha256File(url: sourceURL)
        let title = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanWID = workshopItemID?.trimmingCharacters(in: .whitespacesAndNewlines)

        if let dupIdx = items.firstIndex(where: { $0.sha256 == hash }) {
            if isVideoFileAvailable(items[dupIdx]) {
                if let wid = cleanWID, !wid.isEmpty, items[dupIdx].workshopItemID != wid {
                    items[dupIdx].workshopItemID = wid
                    saveCatalog()
                }
                throw WallpaperLibraryError.duplicateVideo(items[dupIdx].title)
            }

            // Repair zombie entry whose backing file was moved or deleted
            let repairTitle = (title?.isEmpty == false) ? title! : items[dupIdx].title
            let effectiveWID = (cleanWID?.isEmpty == false) ? cleanWID : items[dupIdx].workshopItemID
            let dstURL: URL
            if let customDir = destinationDirectory {
                try FileManager.default.createDirectory(at: customDir, withIntermediateDirectories: true)
                dstURL = buildUniqueTargetURL(
                    in: customDir,
                    title: repairTitle,
                    workshopItemID: effectiveWID,
                    ext: ext,
                    hashPrefix: String(hash.prefix(6)),
                    fallbackStem: "workshop"
                )
            } else {
                dstURL = mediaDirectory.appendingPathComponent("\(items[dupIdx].id).\(ext)")
            }
            if !FileManager.default.fileExists(atPath: dstURL.path) {
                try FileManager.default.copyItem(at: sourceURL, to: dstURL)
            }
            let attrs = try? FileManager.default.attributesOfItem(atPath: dstURL.path)
            items[dupIdx].videoPath = dstURL.path
            items[dupIdx].fileSizeBytes = (attrs?[.size] as? UInt64) ?? items[dupIdx].fileSizeBytes
            if let wid = effectiveWID, !wid.isEmpty {
                items[dupIdx].workshopItemID = wid
            }
            if items[dupIdx].thumbnailPath.isEmpty || !FileManager.default.fileExists(atPath: items[dupIdx].thumbnailPath) {
                let meta = extractVideoMetadataAndThumbnail(videoURL: dstURL, thumbID: items[dupIdx].id)
                items[dupIdx].thumbnailPath = meta.thumbnailPath
                items[dupIdx].durationSeconds = meta.durationSeconds
                items[dupIdx].resolutionText = meta.resolutionText
            }
            saveCatalog()
            return items[dupIdx]
        }

        let id = "vid-\(String(hash.prefix(12)))"
        let cleanTitle = (title?.isEmpty == false)
            ? title!
            : sourceURL.deletingPathExtension().lastPathComponent

        let dstURL: URL
        if let customDir = destinationDirectory {
            try FileManager.default.createDirectory(at: customDir, withIntermediateDirectories: true)
            dstURL = buildUniqueTargetURL(
                in: customDir,
                title: cleanTitle,
                workshopItemID: cleanWID,
                ext: ext,
                hashPrefix: String(hash.prefix(6)),
                fallbackStem: "workshop"
            )
        } else {
            dstURL = mediaDirectory.appendingPathComponent("\(id).\(ext)")
        }

        if !FileManager.default.fileExists(atPath: dstURL.path) {
            try FileManager.default.copyItem(at: sourceURL, to: dstURL)
        }

        let attrs = try? FileManager.default.attributesOfItem(atPath: dstURL.path)
        let sizeBytes = (attrs?[.size] as? UInt64) ?? 0
        let meta = extractVideoMetadataAndThumbnail(videoURL: dstURL, thumbID: id)

        let item = WallpaperItem(
            id: id,
            title: cleanTitle,
            subtitle: "硬件 VideoToolbox 解码循环",
            kind: .video,
            videoPath: dstURL.path,
            sha256: hash,
            thumbnailPath: meta.thumbnailPath,
            durationSeconds: meta.durationSeconds,
            resolutionText: meta.resolutionText,
            fileSizeBytes: sizeBytes,
            isFavorite: false,
            createdAt: Date().timeIntervalSince1970,
            workshopItemID: cleanWID
        )
        items.append(item)
        saveCatalog()
        return item
    }

    @discardableResult
    func migrateWorkshopVideos(to targetDir: URL, fromDirectories extraSourceDirs: [URL] = []) -> [String] {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
        } catch {
            return []
        }
        guard fm.isWritableFile(atPath: targetDir.path) else {
            return []
        }

        func normalizedPrefix(_ url: URL) -> String {
            let p = url.standardizedFileURL.resolvingSymlinksInPath().path
            return p.hasSuffix("/") ? p : (p + "/")
        }

        let targetPrefix = normalizedPrefix(targetDir)
        let mediaPrefix = normalizedPrefix(mediaDirectory)
        var extraPrefixes: [String] = []
        for dir in extraSourceDirs {
            let prefix = normalizedPrefix(dir)
            if prefix != targetPrefix && prefix != mediaPrefix && !extraPrefixes.contains(prefix) {
                extraPrefixes.append(prefix)
            }
        }

        var migratedWIDs: [String] = []
        var modified = false

        for idx in items.indices {
            guard items[idx].kind == .video,
                  let currentPath = items[idx].videoPath?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !currentPath.isEmpty else {
                continue
            }
            let currentStd = URL(fileURLWithPath: currentPath).standardizedFileURL.resolvingSymlinksInPath()
            guard !currentStd.path.hasPrefix(targetPrefix),
                  fm.fileExists(atPath: currentStd.path) else {
                continue
            }

            let wid = items[idx].workshopItemID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let inMedia = currentStd.path.hasPrefix(mediaPrefix)
            let inExtraSource = extraPrefixes.contains(where: { currentStd.path.hasPrefix($0) })
            guard (inMedia && !wid.isEmpty) || inExtraSource else {
                continue
            }

            let ext = currentStd.pathExtension.isEmpty ? "mp4" : currentStd.pathExtension.lowercased()
            let hashPrefix = String(items[idx].sha256.prefix(6))
            let dstURL = buildUniqueTargetURL(
                in: targetDir,
                title: items[idx].title,
                workshopItemID: wid.isEmpty ? nil : wid,
                ext: ext,
                hashPrefix: hashPrefix,
                fallbackStem: "workshop"
            )
            if currentStd.path == dstURL.standardizedFileURL.resolvingSymlinksInPath().path {
                continue
            }

            do {
                try fm.moveItem(at: currentStd, to: dstURL)
            } catch {
                do {
                    try fm.copyItem(at: currentStd, to: dstURL)
                    try? fm.removeItem(at: currentStd)
                } catch {
                    continue
                }
            }

            items[idx].videoPath = dstURL.path
            migratedWIDs.append(wid.isEmpty ? items[idx].id : wid)
            modified = true
        }

        if modified {
            saveCatalog()
        }
        return migratedWIDs
    }

    private func extractVideoMetadataAndThumbnail(
        videoURL: URL,
        thumbID: String
    ) -> (durationSeconds: Double, resolutionText: String, thumbnailPath: String) {
        let asset = AVURLAsset(url: videoURL)
        let thumbURL = thumbsDirectory.appendingPathComponent("\(thumbID).jpg")

        var durationSec = 0.0
        var resText = "1280 × 720"
        let sem = DispatchSemaphore(value: 0)

        Task.detached {
            if let dur = try? await asset.load(.duration) {
                let s = CMTimeGetSeconds(dur)
                if s.isFinite && s > 0 {
                    durationSec = s
                }
            }
            if let tracks = try? await asset.loadTracks(withMediaType: .video),
               let track = tracks.first,
               let natSize = try? await track.load(.naturalSize),
               let transform = try? await track.load(.preferredTransform) {
                let applied = natSize.applying(transform)
                let w = Int(abs(applied.width).rounded())
                let h = Int(abs(applied.height).rounded())
                if w > 0 && h > 0 {
                    resText = "\(w) × \(h)"
                }
            }
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 360, height: 220)
            let snapTime = CMTime(seconds: min(0.8, max(0.0, durationSec * 0.2)), preferredTimescale: 600)
            let cgImage: CGImage?
            if #available(macOS 13.0, *) {
                cgImage = (try? await gen.image(at: snapTime))?.image
            } else {
                cgImage = try? gen.copyCGImage(at: snapTime, actualTime: nil)
            }
            if let cgImage {
                let rep = NSBitmapImageRep(cgImage: cgImage)
                if let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.78]) {
                    try? jpeg.write(to: thumbURL, options: .atomic)
                }
            }
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 5.0)
        return (durationSec, resText, thumbURL.path)
    }
}

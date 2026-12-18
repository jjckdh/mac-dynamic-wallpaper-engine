import AVFoundation
import AppKit
import Foundation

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

        if let cData = try? Data(contentsOf: catalogURL),
           let decodedItems = try? decoder.decode([WallpaperItem].self, from: cData),
           !decodedItems.isEmpty {
            items = decodedItems
        } else {
            seedBuiltInShaders()
            saveCatalog()
            saveSettings()
        }

        if items.first(where: { $0.id == settings.activeWallpaperId }) == nil,
           let first = items.first {
            settings.activeWallpaperId = first.id
        }
    }

    private func seedBuiltInShaders() {
        let now = Date().timeIntervalSince1970
        items = ShaderPresetId.allCases.enumerated().map { idx, preset in
            let id = "preset-\(preset.rawValue)"
            let thumbURL = thumbsDirectory.appendingPathComponent("\(id).jpg")
            if !FileManager.default.fileExists(atPath: thumbURL.path) {
                MetalWallpaperView.writePresetThumbnail(preset: preset, to: thumbURL)
            }
            return WallpaperItem(
                id: id,
                title: preset.defaultTitle,
                subtitle: preset.defaultSubtitle,
                kind: .metalShader,
                shaderPreset: preset,
                videoPath: nil,
                sha256: "shader-\(preset.rawValue)",
                thumbnailPath: thumbURL.path,
                durationSeconds: 0.0,
                resolutionText: "矢量实时自适应",
                fileSizeBytes: 0,
                isFavorite: idx == 0,
                createdAt: now - Double(10 - idx),
                shaderParams: .standard
            )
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

    func activeWallpaper() -> WallpaperItem {
        if let match = items.first(where: { $0.id == settings.activeWallpaperId }) {
            return match
        }
        return items[0]
    }

    func setActiveWallpaper(id: String) {
        guard items.contains(where: { $0.id == id }) else { return }
        settings.activeWallpaperId = id
        saveSettings()
    }

    func toggleFavorite(id: String) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].isFavorite.toggle()
        saveCatalog()
    }

    func updateShaderParams(id: String, params: ShaderParameters) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].shaderParams = params
        saveCatalog()
    }

    @discardableResult
    func removeWallpaper(id: String) -> Bool {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return false }
        let removed = items[idx]
        if removed.isBuiltIn {
            return false
        }
        if let videoPath = removed.videoPath {
            try? FileManager.default.removeItem(atPath: videoPath)
        }
        if !removed.thumbnailPath.isEmpty {
            try? FileManager.default.removeItem(atPath: removed.thumbnailPath)
        }
        items.remove(at: idx)
        if settings.activeWallpaperId == id, let fallback = items.first {
            settings.activeWallpaperId = fallback.id
            saveSettings()
        }
        saveCatalog()
        return true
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
        if let dupIdx = items.firstIndex(where: { $0.sha256 == hash }) {
            if let wid = workshopItemID?.trimmingCharacters(in: .whitespacesAndNewlines), !wid.isEmpty,
               items[dupIdx].workshopItemID != wid {
                items[dupIdx].workshopItemID = wid
                saveCatalog()
            }
            throw WallpaperLibraryError.duplicateVideo(items[dupIdx].title)
        }

        let id = "vid-\(String(hash.prefix(12)))"
        let title = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitle = (title?.isEmpty == false)
            ? title!
            : sourceURL.deletingPathExtension().lastPathComponent
        let cleanWID = workshopItemID?.trimmingCharacters(in: .whitespacesAndNewlines)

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
            shaderPreset: nil,
            videoPath: dstURL.path,
            sha256: hash,
            thumbnailPath: meta.thumbnailPath,
            durationSeconds: meta.durationSeconds,
            resolutionText: meta.resolutionText,
            fileSizeBytes: sizeBytes,
            isFavorite: false,
            createdAt: Date().timeIntervalSince1970,
            shaderParams: .standard,
            workshopItemID: cleanWID
        )
        items.append(item)
        saveCatalog()
        return item
    }

    @discardableResult
    func migrateWorkshopVideos(to targetDir: URL) -> [String] {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
        } catch {
            return []
        }
        guard fm.isWritableFile(atPath: targetDir.path) else {
            return []
        }

        let mediaPrefix = mediaDirectory.standardizedFileURL.path.hasSuffix("/")
            ? mediaDirectory.standardizedFileURL.path
            : (mediaDirectory.standardizedFileURL.path + "/")
        var migratedWIDs: [String] = []
        var modified = false

        for idx in items.indices {
            guard items[idx].kind == .video,
                  let wid = items[idx].workshopItemID?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !wid.isEmpty,
                  let currentPath = items[idx].videoPath else {
                continue
            }
            let currentStd = URL(fileURLWithPath: currentPath).standardizedFileURL
            guard currentStd.path.hasPrefix(mediaPrefix),
                  fm.fileExists(atPath: currentStd.path) else {
                continue
            }

            let ext = currentStd.pathExtension.isEmpty ? "mp4" : currentStd.pathExtension.lowercased()
            let hashPrefix = String(items[idx].sha256.prefix(6))
            let dstURL = buildUniqueTargetURL(
                in: targetDir,
                title: items[idx].title,
                workshopItemID: wid,
                ext: ext,
                hashPrefix: hashPrefix,
                fallbackStem: "workshop"
            )
            if currentStd.path == dstURL.standardizedFileURL.path {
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
            migratedWIDs.append(wid)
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
            if let result = try? await gen.image(at: snapTime) {
                let rep = NSBitmapImageRep(cgImage: result.image)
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

import AppKit
import AVFoundation
import Foundation

final class LockScreenSyncService {
    private let baseDirectory: URL
    private let stillsDirectory: URL

    init(baseDirectory: URL) {
        self.baseDirectory = baseDirectory
        self.stillsDirectory = baseDirectory.appendingPathComponent("lockscreen_stills", isDirectory: true)
    }

    func exportStillFrame(
        for item: WallpaperItem,
        to destinationURL: URL,
        completion: @escaping (Result<URL, Error>) -> Void
    ) {
        let parent = destinationURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        } catch {
            DispatchQueue.main.async {
                completion(.failure(error))
            }
            return
        }

        switch item.kind {
        case .metalShader:
            let preset = item.shaderPreset ?? .aurora
            DispatchQueue.global(qos: .userInitiated).async {
                let ok = MetalWallpaperView.writePresetThumbnail(
                    preset: preset,
                    to: destinationURL,
                    width: 2560,
                    height: 1440
                )
                DispatchQueue.main.async {
                    if ok {
                        completion(.success(destinationURL))
                    } else {
                        completion(.failure(NSError(
                            domain: "LockScreenSyncService",
                            code: 1,
                            userInfo: [NSLocalizedDescriptionKey: "无法生成 Metal 着色器高清静帧"]
                        )))
                    }
                }
            }

        case .video:
            guard let path = item.videoPath, FileManager.default.fileExists(atPath: path) else {
                DispatchQueue.main.async {
                    completion(.failure(NSError(
                        domain: "LockScreenSyncService",
                        code: 2,
                        userInfo: [NSLocalizedDescriptionKey: "找不到当前视频壁纸源文件"]
                    )))
                }
                return
            }

            let videoURL = URL(fileURLWithPath: path)
            Task.detached(priority: .userInitiated) {
                do {
                    let asset = AVURLAsset(url: videoURL)
                    let duration = try await asset.load(.duration)
                    let totalSeconds = CMTimeGetSeconds(duration)
                    let targetSeconds: Double
                    if totalSeconds.isFinite && totalSeconds > 0.5 {
                        targetSeconds = min(max(totalSeconds * 0.15, 0.5), 3.0)
                    } else {
                        targetSeconds = 0
                    }

                    let generator = AVAssetImageGenerator(asset: asset)
                    generator.appliesPreferredTrackTransform = true
                    generator.maximumSize = CGSize(width: 3840, height: 2160)
                    generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
                    generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)

                    let requestTime = CMTime(seconds: targetSeconds, preferredTimescale: 600)
                    let (cgImage, _) = try await generator.image(at: requestTime)

                    let bitmap = NSBitmapImageRep(cgImage: cgImage)
                    let usePNG = destinationURL.pathExtension.lowercased() == "png"
                    let fileType: NSBitmapImageRep.FileType = usePNG ? .png : .jpeg
                    let props: [NSBitmapImageRep.PropertyKey: Any] = usePNG ? [:] : [.compressionFactor: 0.92]
                    guard let imageData = bitmap.representation(using: fileType, properties: props) else {
                        throw NSError(
                            domain: "LockScreenSyncService",
                            code: 3,
                            userInfo: [NSLocalizedDescriptionKey: "视频静帧编码失败"]
                        )
                    }

                    try imageData.write(to: destinationURL, options: .atomic)
                    DispatchQueue.main.async {
                        completion(.success(destinationURL))
                    }
                } catch {
                    DispatchQueue.main.async {
                        completion(.failure(error))
                    }
                }
            }
        }
    }

    func syncToSystemLockScreen(
        item: WallpaperItem,
        fillMode: VideoFillMode,
        completion: ((Result<URL, Error>) -> Void)? = nil
    ) {
        let safeId = item.id.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        let stampMs = Int64(Date().timeIntervalSince1970 * 1000)
        let ext = (item.kind == .metalShader) ? "png" : "jpg"
        let targetURL = stillsDirectory.appendingPathComponent("still_\(safeId)_\(stampMs).\(ext)")

        exportStillFrame(for: item, to: targetURL) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure(let error):
                completion?(.failure(error))
            case .success(let exportedURL):
                do {
                    try self.applyDesktopAndLockScreenImage(url: exportedURL, fillMode: fillMode)
                    self.pruneOldStills(keepingLatest: 2)
                    completion?(.success(exportedURL))
                } catch {
                    completion?(.failure(error))
                }
            }
        }
    }

    private func applyDesktopAndLockScreenImage(url: URL, fillMode: VideoFillMode) throws {
        let options = desktopImageOptions(for: fillMode)
        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            throw NSError(
                domain: "LockScreenSyncService",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "未检测到可用显示器屏幕"]
            )
        }
        for screen in screens {
            try NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: options)
        }
    }

    private func desktopImageOptions(for fillMode: VideoFillMode) -> [NSWorkspace.DesktopImageOptionKey: Any] {
        switch fillMode {
        case .aspectFill:
            return [
                .imageScaling: NSNumber(value: NSImageScaling.scaleProportionallyUpOrDown.rawValue),
                .allowClipping: NSNumber(value: true)
            ]
        case .aspectFit:
            return [
                .imageScaling: NSNumber(value: NSImageScaling.scaleProportionallyUpOrDown.rawValue),
                .allowClipping: NSNumber(value: false)
            ]
        case .stretch:
            return [
                .imageScaling: NSNumber(value: NSImageScaling.scaleAxesIndependently.rawValue),
                .allowClipping: NSNumber(value: false)
            ]
        }
    }

    private func pruneOldStills(keepingLatest count: Int) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: stillsDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        let stillFiles = files.filter { $0.lastPathComponent.hasPrefix("still_") }
        guard stillFiles.count > count else { return }

        let sorted = stillFiles.sorted { lhs, rhs in
            let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return lDate > rDate
        }

        for oldURL in sorted.dropFirst(count) {
            try? fm.removeItem(at: oldURL)
        }
    }
}

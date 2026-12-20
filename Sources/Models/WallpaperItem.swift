import Foundation

enum WallpaperKind: String, Codable, CaseIterable {
    case video = "video"

    var displayLabel: String {
        switch self {
        case .video:
            return "本地视频"
        }
    }
}

enum VideoFillMode: String, Codable, CaseIterable {
    case aspectFill = "aspect_fill"
    case aspectFit = "aspect_fit"
    case stretch = "stretch"

    var displayLabel: String {
        switch self {
        case .aspectFill:
            return "等比填充（裁剪）"
        case .aspectFit:
            return "等比适应（完整）"
        case .stretch:
            return "拉伸铺满"
        }
    }
}

struct WallpaperItem: Codable, Equatable, Identifiable {
    var id: String
    var title: String
    var subtitle: String
    var kind: WallpaperKind
    var videoPath: String?
    var sha256: String
    var thumbnailPath: String
    var durationSeconds: Double
    var resolutionText: String
    var fileSizeBytes: UInt64
    var isFavorite: Bool
    var createdAt: TimeInterval
    var workshopItemID: String? = nil

    var formattedSize: String {
        let mb = Double(fileSizeBytes) / (1024.0 * 1024.0)
        if mb >= 1.0 {
            return String(format: "%.1f MB", mb)
        }
        let kb = Double(fileSizeBytes) / 1024.0
        return String(format: "%.0f KB", kb)
    }

    var formattedDuration: String {
        let secs = Int(durationSeconds.rounded())
        let m = secs / 60
        let s = secs % 60
        return String(format: "%02d:%02d", m, s)
    }
}

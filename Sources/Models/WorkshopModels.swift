import Foundation

enum WorkshopSortOption: String, CaseIterable {
    case trend = "trend"
    case totalSubscribers = "totaluniquesubscribers"
    case topRated = "toprated"
    case mostRecent = "mostrecent"

    var displayLabel: String {
        switch self {
        case .trend:
            return "热门趋势"
        case .totalSubscribers:
            return "最多订阅"
        case .topRated:
            return "最高评分"
        case .mostRecent:
            return "最新发布"
        }
    }
}

enum WorkshopCategoryTag: String, CaseIterable {
    case everyoneVideo = "everyone_video"
    case landscape = "landscape"
    case anime = "anime"
    case scifi = "scifi"
    case abstract = "abstract"
    case allVideo = "all_video"

    var displayLabel: String {
        switch self {
        case .everyoneVideo:
            return "精选视频"
        case .landscape:
            return "自然风景"
        case .anime:
            return "动漫精选"
        case .scifi:
            return "科幻赛博"
        case .abstract:
            return "抽象极简"
        case .allVideo:
            return "全部视频"
        }
    }

    var requiredTags: [String] {
        switch self {
        case .everyoneVideo:
            return ["Video", "Everyone"]
        case .landscape:
            return ["Video", "Landscape", "Everyone"]
        case .anime:
            return ["Video", "Anime", "Everyone"]
        case .scifi:
            return ["Video", "Sci-Fi", "Everyone"]
        case .abstract:
            return ["Video", "Abstract", "Everyone"]
        case .allVideo:
            return ["Video"]
        }
    }
}

struct WorkshopCatalogItem: Codable, Equatable, Identifiable {
    var id: String
    var title: String
    var previewImageURL: String
    var detailURL: String
    var tagLabel: String
}

struct WorkshopProjectManifest: Codable, Equatable {
    var title: String?
    var type: String?
    var file: String?
    var preview: String?
    var description: String?
    var tags: [String]?
}

struct WorkshopSettings: Codable, Equatable {
    var steamUsername: String
    var customSteamCmdPath: String?
    var lastLoginVerifiedAt: Date? = nil
    var customDownloadDirectory: String? = nil

    static let defaultSettings = WorkshopSettings(
        steamUsername: "",
        customSteamCmdPath: nil,
        lastLoginVerifiedAt: nil,
        customDownloadDirectory: nil
    )
}

struct WorkshopScanReport: Equatable {
    var importedItems: [WallpaperItem]
    var skippedDuplicates: Int
    var skippedUnsupportedTypes: Int
    var failedCount: Int
    var summaryText: String
}

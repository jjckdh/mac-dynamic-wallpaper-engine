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

    /// `EPublishedFileQueryType` used by IPublishedFileService/QueryFiles.
    var queryFilesType: Int {
        switch self {
        case .trend:
            return 3 // RankedByTrend
        case .totalSubscribers:
            return 9 // RankedByTotalUniqueSubscriptions
        case .topRated:
            return 0 // RankedByVote
        case .mostRecent:
            return 1 // RankedByPublicationDate
        }
    }

    /// RankedByTrend requires a day window; 7 days matches the workshop's weekly trend.
    var queryFilesDays: Int? {
        self == .trend ? 7 : nil
    }
}

enum WorkshopCategoryTag: String, CaseIterable {
    case allVideo = "all_video"
    case landscape = "landscape"
    case anime = "anime"
    case scifi = "scifi"
    case abstract = "abstract"

    var displayLabel: String {
        switch self {
        case .allVideo:
            return "全部视频"
        case .landscape:
            return "自然风景"
        case .anime:
            return "动漫精选"
        case .scifi:
            return "科幻赛博"
        case .abstract:
            return "抽象极简"
        }
    }

    var requiredTags: [String] {
        switch self {
        case .allVideo:
            return ["Video"]
        case .landscape:
            return ["Video", "Landscape"]
        case .anime:
            return ["Video", "Anime"]
        case .scifi:
            return ["Video", "Sci-Fi"]
        case .abstract:
            return ["Video", "Abstract"]
        }
    }
}

struct WorkshopAgeRatingFilter: Codable, Equatable {
    var showEveryone: Bool
    var showQuestionable: Bool
    var showMature: Bool

    static let defaultFilter = WorkshopAgeRatingFilter(
        showEveryone: true,
        showQuestionable: false,
        showMature: false
    )

    var normalized: WorkshopAgeRatingFilter {
        if !showEveryone && !showQuestionable && !showMature {
            return .defaultFilter
        }
        return self
    }

    var selectedSteamTags: [String] {
        let f = normalized
        var tags: [String] = []
        if f.showEveryone { tags.append("Everyone") }
        if f.showQuestionable { tags.append("Questionable") }
        if f.showMature { tags.append("Mature") }
        return tags
    }

    var excludedSteamTags: [String] {
        let f = normalized
        var tags: [String] = []
        if !f.showEveryone { tags.append("Everyone") }
        if !f.showQuestionable { tags.append("Questionable") }
        if !f.showMature { tags.append("Mature") }
        return tags
    }

    var includesMature: Bool { normalized.showMature }
    var includesQuestionableOrMature: Bool { normalized.showQuestionable || normalized.showMature }
}

struct SteamUnifiedSession: Codable, Equatable {
    var accountName: String
    var steamID: UInt64
    var refreshToken: String
    var accessToken: String
    var accessTokenExpiresAt: Date?
    var savedAt: Date

    var isValid: Bool {
        !accountName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && steamID > 0
            && !refreshToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var steamLoginSecureCookie: String? {
        let clean = accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard steamID > 0, !clean.isEmpty else { return nil }
        return "\(steamID)%7C%7C\(clean)"
    }

    var needsAccessTokenRefresh: Bool {
        let clean = accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty { return true }
        guard let exp = accessTokenExpiresAt else { return true }
        return Date().addingTimeInterval(10 * 60) >= exp
    }
}

struct WorkshopCatalogFetchResult: Equatable {
    var items: [WorkshopCatalogItem]
    var webSessionExpired: Bool
}

struct WorkshopCatalogItem: Codable, Equatable, Identifiable {
    var id: String
    var title: String
    var previewImageURL: String
    var detailURL: String
    var tagLabel: String
}

struct WorkshopItemDetail: Equatable {
    var id: String
    var title: String
    var previewURL: String
    var fileSizeBytes: UInt64
    var subscriptions: Int
    var favorited: Int
    var views: Int
    var tags: [String]
    var descriptionText: String

    var formattedFileSize: String {
        guard fileSizeBytes > 0 else { return "未知大小" }
        let mb = Double(fileSizeBytes) / (1024.0 * 1024.0)
        if mb >= 1024.0 {
            return String(format: "%.2f GB", mb / 1024.0)
        }
        if mb >= 1.0 {
            return String(format: "%.1f MB", mb)
        }
        let kb = Double(fileSizeBytes) / 1024.0
        return String(format: "%.0f KB", kb)
    }

    var resolutionTag: String? {
        for tag in tags {
            let lower = tag.lowercased()
            if tag.contains(" x ") || lower.contains("4k") || lower.contains("1080") || lower.contains("1440") || lower.contains("ultrawide") {
                return tag
            }
        }
        return nil
    }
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
    var ageFilter: WorkshopAgeRatingFilter = .defaultFilter
    var preferredCellID: Int? = nil

    static let defaultSettings = WorkshopSettings(
        steamUsername: "",
        customSteamCmdPath: nil,
        lastLoginVerifiedAt: nil,
        customDownloadDirectory: nil,
        ageFilter: .defaultFilter,
        preferredCellID: nil
    )

    init(
        steamUsername: String,
        customSteamCmdPath: String?,
        lastLoginVerifiedAt: Date? = nil,
        customDownloadDirectory: String? = nil,
        ageFilter: WorkshopAgeRatingFilter = .defaultFilter,
        preferredCellID: Int? = nil
    ) {
        self.steamUsername = steamUsername
        self.customSteamCmdPath = customSteamCmdPath
        self.lastLoginVerifiedAt = lastLoginVerifiedAt
        self.customDownloadDirectory = customDownloadDirectory
        self.ageFilter = ageFilter
        self.preferredCellID = preferredCellID
    }

    enum CodingKeys: String, CodingKey {
        case steamUsername
        case customSteamCmdPath
        case lastLoginVerifiedAt
        case customDownloadDirectory
        case ageFilter
        case preferredCellID
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        steamUsername = try c.decodeIfPresent(String.self, forKey: .steamUsername) ?? ""
        customSteamCmdPath = try c.decodeIfPresent(String.self, forKey: .customSteamCmdPath)
        lastLoginVerifiedAt = try c.decodeIfPresent(Date.self, forKey: .lastLoginVerifiedAt)
        customDownloadDirectory = try c.decodeIfPresent(String.self, forKey: .customDownloadDirectory)
        ageFilter = try c.decodeIfPresent(WorkshopAgeRatingFilter.self, forKey: .ageFilter) ?? .defaultFilter
        preferredCellID = try c.decodeIfPresent(Int.self, forKey: .preferredCellID)
    }
}

struct WorkshopDownloadProgressEvent: Equatable {
    enum Kind: Equatable {
        case stage(statusText: String, badgeText: String)
        case percentage(Double, statusText: String?)
    }

    var kind: Kind

    static func stage(statusText: String, badgeText: String) -> WorkshopDownloadProgressEvent {
        WorkshopDownloadProgressEvent(kind: .stage(statusText: statusText, badgeText: badgeText))
    }

    static func percentage(_ value: Double, statusText: String? = nil) -> WorkshopDownloadProgressEvent {
        WorkshopDownloadProgressEvent(kind: .percentage(value, statusText: statusText))
    }
}

struct WorkshopScanReport: Equatable {
    var importedItems: [WallpaperItem]
    var skippedDuplicates: Int
    var skippedUnsupportedTypes: Int
    var failedCount: Int
    var summaryText: String
}

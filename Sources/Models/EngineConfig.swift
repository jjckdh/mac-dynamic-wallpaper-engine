import Foundation

enum RenderFPS: Int, Codable, CaseIterable {
    case fps15 = 15
    case fps24 = 24
    case fps30 = 30
    case fps60 = 60

    var label: String {
        "\(rawValue) FPS"
    }
}

enum ResolutionScale: Double, Codable, CaseIterable {
    case half = 0.50
    case balanced = 0.75
    case native = 1.00

    var label: String {
        switch self {
        case .half:
            return "0.50x（极致省内存）"
        case .balanced:
            return "0.75x（均衡推荐）"
        case .native:
            return "1.00x（原生视网膜）"
        }
    }
}

enum ClockPosition: String, Codable, CaseIterable {
    case topLeft = "top_left"
    case topRight = "top_right"
    case bottomLeft = "bottom_left"
    case bottomRight = "bottom_right"
    case center = "center"

    var label: String {
        switch self {
        case .topLeft:
            return "左上角"
        case .topRight:
            return "右上角"
        case .bottomLeft:
            return "左下角"
        case .bottomRight:
            return "右下角"
        case .center:
            return "屏幕居中"
        }
    }
}

struct PowerPolicy: Codable, Equatable {
    var pauseWhenOccluded: Bool
    var occlusionThreshold: Double
    var pauseOnBattery: Bool
    var throttleOnLowPower: Bool
    var pauseOnScreenLock: Bool
    var targetFPS: Int
    var resolutionScale: Double
    var videoBufferSeconds: Double

    static let lowMemoryDefault = PowerPolicy(
        pauseWhenOccluded: true,
        occlusionThreshold: 0.88,
        pauseOnBattery: false,
        throttleOnLowPower: true,
        pauseOnScreenLock: true,
        targetFPS: 30,
        resolutionScale: 0.75,
        videoBufferSeconds: 1.0
    )
}

struct OverlayClockConfig: Codable, Equatable {
    var enabled: Bool
    var showSeconds: Bool
    var showDate: Bool
    var opacity: Double
    var position: ClockPosition

    static let defaultConfig = OverlayClockConfig(
        enabled: false,
        showSeconds: false,
        showDate: true,
        opacity: 0.88,
        position: .bottomRight
    )
}

struct PlaylistConfig: Codable, Equatable {
    var enabled: Bool
    var intervalMinutes: Int
    var shuffle: Bool

    static let defaultConfig = PlaylistConfig(
        enabled: false,
        intervalMinutes: 15,
        shuffle: false
    )
}

struct PlaybackConfig: Codable, Equatable {
    var muted: Bool
    var volume: Float
    var rate: Float
    var fillMode: VideoFillMode

    static let defaultConfig = PlaybackConfig(
        muted: true,
        volume: 0.0,
        rate: 1.0,
        fillMode: .aspectFill
    )
}

struct ScreenSaverConfig: Codable, Equatable {
    var autoSyncSystemSaver: Bool
    var syncLockScreenStill: Bool

    static let defaultConfig = ScreenSaverConfig(
        autoSyncSystemSaver: true,
        syncLockScreenStill: true
    )

    init(
        autoSyncSystemSaver: Bool = true,
        syncLockScreenStill: Bool = true
    ) {
        self.autoSyncSystemSaver = autoSyncSystemSaver
        self.syncLockScreenStill = syncLockScreenStill
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        autoSyncSystemSaver = try container.decodeIfPresent(Bool.self, forKey: .autoSyncSystemSaver) ?? true
        syncLockScreenStill = try container.decodeIfPresent(Bool.self, forKey: .syncLockScreenStill) ?? true
    }
}

struct SharedScreenSaverPayload: Codable, Equatable {
    static let defaultSharedDirectory = URL(fileURLWithPath: "/Users/Shared/MacDynamicWallpaperEngine", isDirectory: true)
    static let configFileName = "saver_config.json"

    var kind: WallpaperKind
    var title: String
    var videoPath: String?
    var fillMode: VideoFillMode
    var playbackRate: Float
    var targetFPS: Int
    var resolutionScale: Double
    var videoBufferSeconds: Double
    var updatedAt: TimeInterval

    init(
        kind: WallpaperKind = .video,
        title: String,
        videoPath: String?,
        fillMode: VideoFillMode,
        playbackRate: Float,
        targetFPS: Int,
        resolutionScale: Double,
        videoBufferSeconds: Double,
        updatedAt: TimeInterval
    ) {
        self.kind = kind
        self.title = title
        self.videoPath = videoPath
        self.fillMode = fillMode
        self.playbackRate = playbackRate
        self.targetFPS = targetFPS
        self.resolutionScale = resolutionScale
        self.videoBufferSeconds = videoBufferSeconds
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case kind
        case title
        case videoPath
        case fillMode
        case playbackRate
        case targetFPS
        case resolutionScale
        case videoBufferSeconds
        case updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawKind = (try? container.decodeIfPresent(String.self, forKey: .kind)) ?? "video"
        kind = WallpaperKind(rawValue: rawKind) ?? .video
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? "未选择视频壁纸"
        videoPath = try container.decodeIfPresent(String.self, forKey: .videoPath)
        fillMode = try container.decodeIfPresent(VideoFillMode.self, forKey: .fillMode) ?? .aspectFill
        playbackRate = try container.decodeIfPresent(Float.self, forKey: .playbackRate) ?? 1.0
        targetFPS = try container.decodeIfPresent(Int.self, forKey: .targetFPS) ?? 30
        resolutionScale = try container.decodeIfPresent(Double.self, forKey: .resolutionScale) ?? 0.75
        videoBufferSeconds = try container.decodeIfPresent(Double.self, forKey: .videoBufferSeconds) ?? 1.0
        updatedAt = try container.decodeIfPresent(TimeInterval.self, forKey: .updatedAt) ?? 0
    }

    static func load(from directory: URL = defaultSharedDirectory) -> SharedScreenSaverPayload? {
        let url = directory.appendingPathComponent(configFileName)
        guard let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? JSONDecoder().decode(SharedScreenSaverPayload.self, from: data)
    }
}

struct DisplayDescriptor: Equatable {
    let key: String
    let index: Int
    let localizedName: String
    let resolutionText: String
    let isMain: Bool

    var shortBadge: String {
        isMain ? "主屏" : "副屏 \(index)"
    }

    var displayMenuTitle: String {
        "\(shortBadge) · \(localizedName) (\(resolutionText))"
    }
}

struct EngineSettings: Codable, Equatable {
    var activeWallpaperId: String
    var displayWallpaperIds: [String: String]
    var powerPolicy: PowerPolicy
    var clockOverlay: OverlayClockConfig
    var playlist: PlaylistConfig
    var playback: PlaybackConfig
    var screenSaver: ScreenSaverConfig

    static let defaultSettings = EngineSettings(
        activeWallpaperId: "",
        displayWallpaperIds: [:],
        powerPolicy: .lowMemoryDefault,
        clockOverlay: .defaultConfig,
        playlist: .defaultConfig,
        playback: .defaultConfig,
        screenSaver: .defaultConfig
    )

    init(
        activeWallpaperId: String,
        displayWallpaperIds: [String: String] = [:],
        powerPolicy: PowerPolicy,
        clockOverlay: OverlayClockConfig,
        playlist: PlaylistConfig,
        playback: PlaybackConfig,
        screenSaver: ScreenSaverConfig = .defaultConfig
    ) {
        self.activeWallpaperId = activeWallpaperId
        self.displayWallpaperIds = displayWallpaperIds
        self.powerPolicy = powerPolicy
        self.clockOverlay = clockOverlay
        self.playlist = playlist
        self.playback = playback
        self.screenSaver = screenSaver
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        activeWallpaperId = try container.decodeIfPresent(String.self, forKey: .activeWallpaperId) ?? ""
        displayWallpaperIds = try container.decodeIfPresent([String: String].self, forKey: .displayWallpaperIds) ?? [:]
        powerPolicy = try container.decodeIfPresent(PowerPolicy.self, forKey: .powerPolicy) ?? .lowMemoryDefault
        clockOverlay = try container.decodeIfPresent(OverlayClockConfig.self, forKey: .clockOverlay) ?? .defaultConfig
        playlist = try container.decodeIfPresent(PlaylistConfig.self, forKey: .playlist) ?? .defaultConfig
        playback = try container.decodeIfPresent(PlaybackConfig.self, forKey: .playback) ?? .defaultConfig
        screenSaver = try container.decodeIfPresent(ScreenSaverConfig.self, forKey: .screenSaver) ?? .defaultConfig
    }
}

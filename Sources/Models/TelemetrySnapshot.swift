import Foundation

enum PowerGovernorState: String, Codable {
    case active = "active"
    case throttledBattery = "throttled_battery"
    case pausedOccluded = "paused_occluded"
    case pausedBattery = "paused_battery"
    case pausedLocked = "paused_locked"
    case pausedManual = "paused_manual"

    var isPaused: Bool {
        switch self {
        case .pausedOccluded, .pausedBattery, .pausedLocked, .pausedManual:
            return true
        case .active, .throttledBattery:
            return false
        }
    }

    var badgeText: String {
        switch self {
        case .active:
            return "渲染运行中"
        case .throttledBattery:
            return "低电量降帧"
        case .pausedOccluded:
            return "遮挡自动暂停"
        case .pausedBattery:
            return "电池省电暂停"
        case .pausedLocked:
            return "锁屏休眠暂停"
        case .pausedManual:
            return "已手动暂停"
        }
    }
}

struct TelemetrySample {
    let timestamp: Date
    let memoryMB: Double
    let cpuPercent: Double
}

struct TelemetrySnapshot {
    var memoryMB: Double
    var residentMB: Double
    var cpuPercent: Double
    var effectiveFPS: Int
    var screenCount: Int
    var governorState: PowerGovernorState
    var stateReason: String
    var activeWallpaperTitle: String
    var activeRendererKind: String
    var onBattery: Bool
    var lowPowerMode: Bool
    var occlusionRatio: Double
    var timestamp: Date

    static let initial = TelemetrySnapshot(
        memoryMB: 0.0,
        residentMB: 0.0,
        cpuPercent: 0.0,
        effectiveFPS: 30,
        screenCount: 1,
        governorState: .active,
        stateReason: "引擎初始化中",
        activeWallpaperTitle: "极光流体波纹",
        activeRendererKind: "Metal GPU",
        onBattery: false,
        lowPowerMode: false,
        occlusionRatio: 0.0,
        timestamp: Date()
    )
}

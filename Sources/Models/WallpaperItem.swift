import Foundation

enum WallpaperKind: String, Codable, CaseIterable {
    case metalShader = "metal_shader"
    case video = "video"

    var displayLabel: String {
        switch self {
        case .metalShader:
            return "Metal 着色器"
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

enum ShaderPresetId: String, Codable, CaseIterable {
    case aurora = "aurora"
    case liquidSilk = "liquid_silk"
    case deepNebula = "deep_nebula"
    case topoLines = "topo_lines"
    case cyberHorizon = "cyber_horizon"

    var fragmentFunctionName: String {
        switch self {
        case .aurora:
            return "aurora_fragment"
        case .liquidSilk:
            return "liquid_silk_fragment"
        case .deepNebula:
            return "deep_nebula_fragment"
        case .topoLines:
            return "topo_lines_fragment"
        case .cyberHorizon:
            return "cyber_horizon_fragment"
        }
    }

    var defaultTitle: String {
        switch self {
        case .aurora:
            return "极光流体波纹"
        case .liquidSilk:
            return "暖铜丝绸光影"
        case .deepNebula:
            return "深空星云粒子"
        case .topoLines:
            return "等高线地形律动"
        case .cyberHorizon:
            return "赛博网格地平线"
        }
    }

    var defaultSubtitle: String {
        switch self {
        case .aurora:
            return "低开销多层正弦极光干涉场（< 28 MB）"
        case .liquidSilk:
            return "暖调渐变丝绸折叠曲面实时渲染"
        case .deepNebula:
            return "轻量级双层星云与微弱星点闪烁"
        case .topoLines:
            return "极简地形等高线动态漂移线条"
        case .cyberHorizon:
            return "透视矢量网格与日落扫描线"
        }
    }
}

struct ShaderParameters: Codable, Equatable {
    var speed: Double
    var intensity: Double
    var colorShift: Double
    var scale: Double

    static let standard = ShaderParameters(
        speed: 1.0,
        intensity: 1.0,
        colorShift: 0.0,
        scale: 1.0
    )
}

struct WallpaperItem: Codable, Equatable, Identifiable {
    var id: String
    var title: String
    var subtitle: String
    var kind: WallpaperKind
    var shaderPreset: ShaderPresetId?
    var videoPath: String?
    var sha256: String
    var thumbnailPath: String
    var durationSeconds: Double
    var resolutionText: String
    var fileSizeBytes: UInt64
    var isFavorite: Bool
    var createdAt: TimeInterval
    var shaderParams: ShaderParameters
    var workshopItemID: String? = nil

    var isBuiltIn: Bool {
        kind == .metalShader
    }

    var formattedSize: String {
        if kind == .metalShader {
            return "实时 GPU 着色器"
        }
        let mb = Double(fileSizeBytes) / (1024.0 * 1024.0)
        if mb >= 1.0 {
            return String(format: "%.1f MB", mb)
        }
        let kb = Double(fileSizeBytes) / 1024.0
        return String(format: "%.0f KB", kb)
    }

    var formattedDuration: String {
        if kind == .metalShader {
            return "无限循环"
        }
        let secs = Int(durationSeconds.rounded())
        let m = secs / 60
        let s = secs % 60
        return String(format: "%02d:%02d", m, s)
    }
}

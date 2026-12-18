import AppKit

enum ThemePalette {
    static let brandAccent = NSColor(srgbRed: 0.77, green: 0.35, blue: 0.20, alpha: 1.0)
    static let tealAccent = NSColor(srgbRed: 0.18, green: 0.48, blue: 0.43, alpha: 1.0)
    static let indigoAccent = NSColor(srgbRed: 0.30, green: 0.38, blue: 0.56, alpha: 1.0)
    static let amberAccent = NSColor(srgbRed: 0.69, green: 0.46, blue: 0.17, alpha: 1.0)

    static let sidebarBackground = NSColor.controlBackgroundColor
    static let canvasBackground = NSColor.windowBackgroundColor
    static let cardBackground = NSColor.textBackgroundColor
    static let borderColor = NSColor.separatorColor

    static func styleCardLayer(_ layer: CALayer?, active: Bool = false) {
        guard let layer else { return }
        layer.cornerRadius = 12
        layer.backgroundColor = cardBackground.cgColor
        layer.borderWidth = active ? 2.0 : 0.8
        layer.borderColor = active ? brandAccent.cgColor : borderColor.withAlphaComponent(0.55).cgColor
    }

    static func makeSectionTitle(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = NSFont.systemFont(ofSize: 15, weight: .bold)
        label.textColor = .labelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    static func makeSubtitle(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 2
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    static func makePillLabel(_ text: String, tint: NSColor) -> NSTextField {
        let label = NSTextField(labelWithString: "  \(text)  ")
        label.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        label.textColor = tint
        label.wantsLayer = true
        label.layer?.backgroundColor = tint.withAlphaComponent(0.14).cgColor
        label.layer?.cornerRadius = 6
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }
}

final class FlippedContentView: NSView {
    override var isFlipped: Bool { true }
}

final class DynamicSurfaceView: NSView {
    private let bgProvider: () -> NSColor

    init(background: @escaping () -> NSColor) {
        self.bgProvider = background
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateLayer() {
        layer?.backgroundColor = bgProvider().cgColor
    }
}

final class DynamicCardView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateLayer() {
        ThemePalette.styleCardLayer(layer)
    }
}

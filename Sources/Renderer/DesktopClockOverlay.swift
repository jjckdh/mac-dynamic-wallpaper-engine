import AppKit
import Foundation
import QuartzCore

final class DesktopClockOverlay: NSView {
    private let cardLayer = CALayer()
    private let timeLayer = CATextLayer()
    private let dateLayer = CATextLayer()
    private var timer: Timer?
    private var config: OverlayClockConfig = .defaultConfig
    private var paused = false

    private static let timeFormatterNoSec: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let timeFormatterWithSec: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 EEEE"
        return f
    }()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setupLayers()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        timer?.invalidate()
    }

    private func setupLayers() {
        guard let root = layer else { return }
        cardLayer.cornerRadius = 14
        cardLayer.backgroundColor = NSColor.black.withAlphaComponent(0.22).cgColor
        cardLayer.borderWidth = 0.8
        cardLayer.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor

        timeLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
        timeLayer.foregroundColor = NSColor.white.cgColor
        timeLayer.font = NSFont.monospacedDigitSystemFont(ofSize: 44, weight: .semibold)
        timeLayer.fontSize = 44
        timeLayer.alignmentMode = .center

        dateLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
        dateLayer.foregroundColor = NSColor.white.withAlphaComponent(0.86).cgColor
        dateLayer.font = NSFont.systemFont(ofSize: 13.5, weight: .medium)
        dateLayer.fontSize = 13.5
        dateLayer.alignmentMode = .center

        cardLayer.addSublayer(timeLayer)
        cardLayer.addSublayer(dateLayer)
        root.addSublayer(cardLayer)
        isHidden = true
    }

    override func layout() {
        super.layout()
        layoutClockCard()
    }

    func updateConfig(_ newConfig: OverlayClockConfig, paused: Bool) {
        self.config = newConfig
        self.paused = paused
        isHidden = !newConfig.enabled
        alphaValue = CGFloat(max(0.2, min(1.0, newConfig.opacity)))

        if newConfig.enabled && !paused {
            refreshText()
            layoutClockCard()
            startTimer()
        } else {
            timer?.invalidate()
            timer = nil
            if newConfig.enabled {
                refreshText()
                layoutClockCard()
            }
        }
    }

    private func startTimer() {
        timer?.invalidate()
        let interval: TimeInterval = config.showSeconds ? 1.0 : 10.0
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.refreshText()
        }
    }

    private func refreshText() {
        let now = Date()
        let fmt = config.showSeconds ? Self.timeFormatterWithSec : Self.timeFormatterNoSec
        timeLayer.string = fmt.string(from: now)
        dateLayer.isHidden = !config.showDate
        dateLayer.string = Self.dateFormatter.string(from: now)
    }

    private func layoutClockCard() {
        let cardW: CGFloat = config.showSeconds ? 252 : 204
        let cardH: CGFloat = config.showDate ? 92 : 68
        let marginX: CGFloat = 38
        let marginY: CGFloat = 46

        let x: CGFloat
        let y: CGFloat
        switch config.position {
        case .topLeft:
            x = marginX
            y = bounds.height - cardH - marginY
        case .topRight:
            x = bounds.width - cardW - marginX
            y = bounds.height - cardH - marginY
        case .bottomLeft:
            x = marginX
            y = marginY
        case .bottomRight:
            x = bounds.width - cardW - marginX
            y = marginY
        case .center:
            x = (bounds.width - cardW) * 0.5
            y = (bounds.height - cardH) * 0.5
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cardLayer.frame = CGRect(x: max(12, x), y: max(12, y), width: cardW, height: cardH)
        timeLayer.frame = CGRect(x: 8, y: config.showDate ? 28 : 10, width: cardW - 16, height: 50)
        dateLayer.frame = CGRect(x: 8, y: 10, width: cardW - 16, height: 20)
        CATransaction.commit()
    }
}

import AppKit

final class TelemetryChartView: NSView {
    private var samples: [TelemetrySample] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.borderWidth = 0.8
        layer?.borderColor = ThemePalette.borderColor.withAlphaComponent(0.6).cgColor
        layer?.backgroundColor = ThemePalette.cardBackground.cgColor
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateSamples(_ newSamples: [TelemetrySample]) {
        samples = newSamples
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        let bgPath = NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10)
        ThemePalette.cardBackground.setFill()
        bgPath.fill()
        ThemePalette.borderColor.withAlphaComponent(0.55).setStroke()
        bgPath.lineWidth = 0.8
        bgPath.stroke()

        let plotArea = NSRect(
            x: 14,
            y: 12,
            width: max(40, bounds.width - 28),
            height: max(30, bounds.height - 36)
        )

        ctx.setStrokeColor(NSColor.separatorColor.withAlphaComponent(0.35).cgColor)
        ctx.setLineWidth(0.7)
        for step in 0...3 {
            let y = plotArea.minY + plotArea.height * CGFloat(step) / 3.0
            ctx.move(to: CGPoint(x: plotArea.minX, y: y))
            ctx.addLine(to: CGPoint(x: plotArea.maxX, y: y))
        }
        ctx.strokePath()

        let maxMem = max(80.0, (samples.map(\.memoryMB).max() ?? 60.0) * 1.25)
        let legend = NSString(string: String(format: "绿线: 物理内存 (上限 %.0f MB)   橙线: CPU %%", maxMem))
        legend.draw(
            at: CGPoint(x: 14, y: bounds.height - 20),
            withAttributes: [
                .font: NSFont.systemFont(ofSize: 10.5),
                .foregroundColor: NSColor.secondaryLabelColor
            ]
        )

        guard samples.count >= 2 else { return }
        let memPath = CGMutablePath()
        let cpuPath = CGMutablePath()
        for (i, s) in samples.enumerated() {
            let t = CGFloat(i) / CGFloat(max(1, samples.count - 1))
            let x = plotArea.minX + t * plotArea.width
            let memY = plotArea.minY + CGFloat(min(1.0, s.memoryMB / maxMem)) * plotArea.height
            let cpuY = plotArea.minY + CGFloat(min(1.0, s.cpuPercent / 100.0)) * plotArea.height
            if i == 0 {
                memPath.move(to: CGPoint(x: x, y: memY))
                cpuPath.move(to: CGPoint(x: x, y: cpuY))
            } else {
                memPath.addLine(to: CGPoint(x: x, y: memY))
                cpuPath.addLine(to: CGPoint(x: x, y: cpuY))
            }
        }

        ctx.setStrokeColor(ThemePalette.tealAccent.cgColor)
        ctx.setLineWidth(2.0)
        ctx.addPath(memPath)
        ctx.strokePath()

        ctx.setStrokeColor(ThemePalette.brandAccent.cgColor)
        ctx.setLineWidth(1.5)
        ctx.addPath(cpuPath)
        ctx.strokePath()
    }
}

final class PerformancePanelView: NSView {
    private let kpiMemVal = NSTextField(labelWithString: "-- MB")
    private let kpiCpuVal = NSTextField(labelWithString: "-- %")
    private let kpiFpsVal = NSTextField(labelWithString: "-- FPS")
    private let kpiStateVal = NSTextField(labelWithString: "--")
    private let reasonLabel = ThemePalette.makeSubtitle("")
    private let chartView = TelemetryChartView(frame: .zero)

    private let chkOccluded = NSButton(checkboxWithTitle: "全屏/前景窗口遮挡超过阈值时自动暂停（0% GPU）", target: nil, action: nil)
    private let thresholdSlider = NSSlider(value: 0.88, minValue: 0.60, maxValue: 0.98, target: nil, action: nil)
    private let thresholdValLabel = NSTextField(labelWithString: "88%")
    private let chkBatteryPause = NSButton(checkboxWithTitle: "使用电池供电时直接暂停渲染", target: nil, action: nil)
    private let chkLowPowerThrottle = NSButton(checkboxWithTitle: "系统低电量或电池模式自动降帧至 15 FPS", target: nil, action: nil)
    private let chkLockPause = NSButton(checkboxWithTitle: "锁屏或显示器休眠时自动暂停释放纹理", target: nil, action: nil)

    private let fpsPopup = NSPopUpButton()
    private let scalePopup = NSPopUpButton()
    private let bufferPopup = NSPopUpButton()
    private let trimBtn = NSButton(title: "立即释放多余缓存", target: nil, action: nil)

    private var policy: PowerPolicy = .lowMemoryDefault
    var onPolicyUpdated: ((PowerPolicy) -> Void)?
    var onTrimMemory: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setupUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func makeKpiCard(title: String, valueField: NSTextField) -> NSView {
        let card = DynamicCardView(frame: .zero)
        card.translatesAutoresizingMaskIntoConstraints = false

        let titleLbl = NSTextField(labelWithString: title)
        titleLbl.translatesAutoresizingMaskIntoConstraints = false
        titleLbl.font = NSFont.systemFont(ofSize: 11)
        titleLbl.textColor = .secondaryLabelColor
        titleLbl.lineBreakMode = .byTruncatingTail
        titleLbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        valueField.translatesAutoresizingMaskIntoConstraints = false
        valueField.font = NSFont.monospacedDigitSystemFont(ofSize: 16.5, weight: .bold)
        valueField.lineBreakMode = .byTruncatingTail
        valueField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        card.addSubview(titleLbl)
        card.addSubview(valueField)

        NSLayoutConstraint.activate([
            card.heightAnchor.constraint(equalToConstant: 66),
            titleLbl.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            titleLbl.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            titleLbl.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),

            valueField.topAnchor.constraint(equalTo: titleLbl.bottomAnchor, constant: 5),
            valueField.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            valueField.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
        ])
        return card
    }

    private func makeFieldLabel(_ text: String) -> NSTextField {
        let lbl = NSTextField(labelWithString: text)
        lbl.translatesAutoresizingMaskIntoConstraints = false
        lbl.font = NSFont.systemFont(ofSize: 12.5)
        lbl.setContentHuggingPriority(.required, for: .horizontal)
        return lbl
    }

    private func setupUI() {
        let title = ThemePalette.makeSectionTitle("16GB 内存优化与功耗调度监控")
        reasonLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let kpiStack = NSStackView(views: [
            makeKpiCard(title: "物理内存 (Footprint)", valueField: kpiMemVal),
            makeKpiCard(title: "进程 CPU 占用", valueField: kpiCpuVal),
            makeKpiCard(title: "当前有效帧率", valueField: kpiFpsVal),
            makeKpiCard(title: "调度状态", valueField: kpiStateVal),
        ])
        kpiStack.orientation = .horizontal
        kpiStack.distribution = .fillEqually
        kpiStack.spacing = 10
        kpiStack.translatesAutoresizingMaskIntoConstraints = false

        chartView.translatesAutoresizingMaskIntoConstraints = false

        let formCard = DynamicCardView(frame: .zero)
        formCard.translatesAutoresizingMaskIntoConstraints = false

        let formTitle = NSTextField(labelWithString: "节能与低内存档位设置")
        formTitle.translatesAutoresizingMaskIntoConstraints = false
        formTitle.font = NSFont.systemFont(ofSize: 13.5, weight: .bold)

        for opt in RenderFPS.allCases {
            fpsPopup.addItem(withTitle: opt.label)
            fpsPopup.lastItem?.representedObject = opt.rawValue
        }
        for opt in ResolutionScale.allCases {
            scalePopup.addItem(withTitle: opt.label)
            scalePopup.lastItem?.representedObject = opt.rawValue
        }
        for secs in [0.5, 1.0, 2.0] {
            bufferPopup.addItem(withTitle: String(format: "%.1f 秒（推荐 1.0s）", secs))
            bufferPopup.lastItem?.representedObject = secs
        }

        [chkOccluded, chkBatteryPause, chkLowPowerThrottle, chkLockPause].forEach {
            $0.target = self
            $0.action = #selector(controlChanged)
            $0.translatesAutoresizingMaskIntoConstraints = false
            $0.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        thresholdSlider.target = self
        thresholdSlider.action = #selector(controlChanged)
        thresholdSlider.translatesAutoresizingMaskIntoConstraints = false
        thresholdValLabel.translatesAutoresizingMaskIntoConstraints = false
        thresholdValLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        thresholdValLabel.widthAnchor.constraint(equalToConstant: 40).isActive = true

        [fpsPopup, scalePopup, bufferPopup].forEach {
            $0.target = self
            $0.action = #selector(controlChanged)
            $0.translatesAutoresizingMaskIntoConstraints = false
        }
        trimBtn.bezelStyle = .rounded
        trimBtn.target = self
        trimBtn.action = #selector(handleTrimClick)
        trimBtn.translatesAutoresizingMaskIntoConstraints = false

        let threshRow = NSStackView(views: [
            makeFieldLabel("窗口遮挡判定阈值:"),
            thresholdSlider,
            thresholdValLabel
        ])
        threshRow.orientation = .horizontal
        threshRow.alignment = .centerY
        threshRow.spacing = 8
        threshRow.translatesAutoresizingMaskIntoConstraints = false

        let fpsRow = NSStackView(views: [
            makeFieldLabel("渲染目标帧率:"),
            fpsPopup,
            makeFieldLabel("渲染分辨率倍率:"),
            scalePopup
        ])
        fpsRow.orientation = .horizontal
        fpsRow.alignment = .centerY
        fpsRow.spacing = 10
        fpsRow.translatesAutoresizingMaskIntoConstraints = false

        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let bufRow = NSStackView(views: [
            makeFieldLabel("视频前向缓冲:"),
            bufferPopup,
            spacer,
            trimBtn
        ])
        bufRow.orientation = .horizontal
        bufRow.alignment = .centerY
        bufRow.spacing = 10
        bufRow.translatesAutoresizingMaskIntoConstraints = false

        let vStack = NSStackView(views: [
            formTitle,
            chkOccluded,
            threshRow,
            chkLowPowerThrottle,
            chkBatteryPause,
            chkLockPause,
            fpsRow,
            bufRow
        ])
        vStack.orientation = .vertical
        vStack.alignment = .leading
        vStack.spacing = 10
        vStack.translatesAutoresizingMaskIntoConstraints = false

        formCard.addSubview(vStack)
        NSLayoutConstraint.activate([
            vStack.topAnchor.constraint(equalTo: formCard.topAnchor, constant: 14),
            vStack.leadingAnchor.constraint(equalTo: formCard.leadingAnchor, constant: 16),
            vStack.trailingAnchor.constraint(equalTo: formCard.trailingAnchor, constant: -16),
            vStack.bottomAnchor.constraint(equalTo: formCard.bottomAnchor, constant: -14),
            thresholdSlider.widthAnchor.constraint(equalToConstant: 200),
            bufRow.widthAnchor.constraint(equalTo: vStack.widthAnchor),
        ])

        let docView = FlippedContentView()
        docView.translatesAutoresizingMaskIntoConstraints = false
        docView.addSubview(kpiStack)
        docView.addSubview(chartView)
        docView.addSubview(formCard)

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.documentView = docView

        addSubview(title)
        addSubview(reasonLabel)
        addSubview(scroll)

        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),

            reasonLabel.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
            reasonLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            reasonLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),

            scroll.topAnchor.constraint(equalTo: reasonLabel.bottomAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),

            docView.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            docView.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            docView.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),

            kpiStack.topAnchor.constraint(equalTo: docView.topAnchor, constant: 2),
            kpiStack.leadingAnchor.constraint(equalTo: docView.leadingAnchor, constant: 4),
            kpiStack.trailingAnchor.constraint(equalTo: docView.trailingAnchor, constant: -4),

            chartView.topAnchor.constraint(equalTo: kpiStack.bottomAnchor, constant: 12),
            chartView.leadingAnchor.constraint(equalTo: docView.leadingAnchor, constant: 4),
            chartView.trailingAnchor.constraint(equalTo: docView.trailingAnchor, constant: -4),
            chartView.heightAnchor.constraint(equalToConstant: 140),

            formCard.topAnchor.constraint(equalTo: chartView.bottomAnchor, constant: 12),
            formCard.leadingAnchor.constraint(equalTo: docView.leadingAnchor, constant: 4),
            formCard.trailingAnchor.constraint(equalTo: docView.trailingAnchor, constant: -4),
            formCard.bottomAnchor.constraint(equalTo: docView.bottomAnchor, constant: -12),
        ])
    }

    func updateTelemetry(_ snap: TelemetrySnapshot, samples: [TelemetrySample]) {
        kpiMemVal.stringValue = String(format: "%.1f MB", snap.memoryMB)
        kpiCpuVal.stringValue = String(format: "%.1f %%", snap.cpuPercent)
        kpiFpsVal.stringValue = snap.effectiveFPS > 0 ? "\(snap.effectiveFPS) FPS" : "0 FPS（休眠）"
        kpiStateVal.stringValue = snap.governorState.badgeText
        kpiStateVal.font = NSFont.systemFont(ofSize: 13.5, weight: .bold)
        kpiStateVal.textColor = snap.governorState.isPaused ? ThemePalette.amberAccent : ThemePalette.tealAccent
        reasonLabel.stringValue = "当前策略详情：\(snap.stateReason) · 显示器数量 \(snap.screenCount) 台"
        chartView.updateSamples(samples)
    }

    func applyPolicy(_ p: PowerPolicy) {
        self.policy = p
        chkOccluded.state = p.pauseWhenOccluded ? .on : .off
        thresholdSlider.doubleValue = p.occlusionThreshold
        thresholdValLabel.stringValue = "\(Int((p.occlusionThreshold * 100).rounded()))%"
        chkBatteryPause.state = p.pauseOnBattery ? .on : .off
        chkLowPowerThrottle.state = p.throttleOnLowPower ? .on : .off
        chkLockPause.state = p.pauseOnScreenLock ? .on : .off

        selectPopup(fpsPopup, value: p.targetFPS)
        selectPopupDouble(scalePopup, value: p.resolutionScale)
        selectPopupDouble(bufferPopup, value: p.videoBufferSeconds)
    }

    private func selectPopup(_ popup: NSPopUpButton, value: Int) {
        for item in popup.itemArray where (item.representedObject as? Int) == value {
            popup.select(item)
            return
        }
    }

    private func selectPopupDouble(_ popup: NSPopUpButton, value: Double) {
        for item in popup.itemArray {
            if let v = item.representedObject as? Double, abs(v - value) < 0.05 {
                popup.select(item)
                return
            }
        }
    }

    @objc private func controlChanged() {
        policy.pauseWhenOccluded = chkOccluded.state == .on
        policy.occlusionThreshold = thresholdSlider.doubleValue
        thresholdValLabel.stringValue = "\(Int((policy.occlusionThreshold * 100).rounded()))%"
        policy.pauseOnBattery = chkBatteryPause.state == .on
        policy.throttleOnLowPower = chkLowPowerThrottle.state == .on
        policy.pauseOnScreenLock = chkLockPause.state == .on
        if let fps = fpsPopup.selectedItem?.representedObject as? Int {
            policy.targetFPS = fps
        }
        if let sc = scalePopup.selectedItem?.representedObject as? Double {
            policy.resolutionScale = sc
        }
        if let buf = bufferPopup.selectedItem?.representedObject as? Double {
            policy.videoBufferSeconds = buf
        }
        onPolicyUpdated?(policy)
    }

    @objc private func handleTrimClick() {
        onTrimMemory?()
    }
}

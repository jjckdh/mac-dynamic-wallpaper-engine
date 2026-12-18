import AppKit

final class PlaybackOverlayPanelView: NSView {
    private let speedSlider = NSSlider(value: 1.0, minValue: 0.2, maxValue: 2.5, target: nil, action: nil)
    private let intensitySlider = NSSlider(value: 1.0, minValue: 0.3, maxValue: 1.8, target: nil, action: nil)
    private let hueSlider = NSSlider(value: 0.0, minValue: -0.5, maxValue: 0.5, target: nil, action: nil)
    private let scaleSlider = NSSlider(value: 1.0, minValue: 0.5, maxValue: 2.0, target: nil, action: nil)
    private let resetShaderBtn = NSButton(title: "恢复默认着色参数", target: nil, action: nil)

    private let chkMuted = NSButton(checkboxWithTitle: "视频壁纸保持静音（推荐，降低音频通道唤醒）", target: nil, action: nil)
    private let volumeSlider = NSSlider(value: 0.0, minValue: 0.0, maxValue: 1.0, target: nil, action: nil)
    private let rateSlider = NSSlider(value: 1.0, minValue: 0.5, maxValue: 2.0, target: nil, action: nil)
    private let fillPopup = NSPopUpButton()

    private let chkClockEnabled = NSButton(checkboxWithTitle: "在桌面壁纸上叠加极简时钟组件", target: nil, action: nil)
    private let chkClockSeconds = NSButton(checkboxWithTitle: "显示秒数（关闭可降至每 10 秒刷新一次）", target: nil, action: nil)
    private let chkClockDate = NSButton(checkboxWithTitle: "显示日期与星期", target: nil, action: nil)
    private let clockPosPopup = NSPopUpButton()
    private let clockOpacitySlider = NSSlider(value: 0.88, minValue: 0.25, maxValue: 1.0, target: nil, action: nil)

    private let chkPlaylistEnabled = NSButton(checkboxWithTitle: "启用壁纸自动轮播", target: nil, action: nil)
    private let chkPlaylistShuffle = NSButton(checkboxWithTitle: "随机顺序切换", target: nil, action: nil)
    private let intervalPopup = NSPopUpButton()
    private let nextNowBtn = NSButton(title: "立即切换下一张", target: nil, action: nil)

    private let saverStatusLabel = NSTextField(labelWithString: "系统屏保插件状态检测中...")
    private let chkAutoSyncSaver = NSButton(checkboxWithTitle: "切换壁纸时自动同步当前动态壁纸/视频到系统 .saver 屏保", target: nil, action: nil)
    private let chkSyncLockStill = NSButton(checkboxWithTitle: "切换壁纸时自动同步高清静帧到系统原生底层墙纸", target: nil, action: nil)
    private let installSaverBtn = NSButton(title: "安装/更新系统屏保 (.saver)", target: nil, action: nil)
    private let openSaverSettingsBtn = NSButton(title: "打开系统屏保设置", target: nil, action: nil)
    private let syncLockBtn = NSButton(title: "同步锁屏静帧", target: nil, action: nil)

    private var shaderParams: ShaderParameters = .standard
    private var settings: EngineSettings = .defaultSettings

    var onShaderParamsChanged: ((ShaderParameters) -> Void)?
    var onSettingsChanged: ((EngineSettings) -> Void)?
    var onNextWallpaper: (() -> Void)?
    var onInstallSystemSaver: (() -> Void)?
    var onOpenSystemSaverSettings: (() -> Void)?
    var onSyncLockScreenNow: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setupUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func makeCard(title: String, rows: [NSView]) -> NSView {
        let card = DynamicCardView(frame: .zero)
        card.translatesAutoresizingMaskIntoConstraints = false

        let h = NSTextField(labelWithString: title)
        h.translatesAutoresizingMaskIntoConstraints = false
        h.font = NSFont.systemFont(ofSize: 13.5, weight: .bold)

        let stack = NSStackView(views: [h] + rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false

        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),
        ])
        return card
    }

    private func makeLabel(_ text: String) -> NSTextField {
        let lbl = NSTextField(labelWithString: text)
        lbl.translatesAutoresizingMaskIntoConstraints = false
        lbl.font = NSFont.systemFont(ofSize: 12.5)
        lbl.setContentHuggingPriority(.required, for: .horizontal)
        return lbl
    }

    private func sliderRow(label: String, slider: NSSlider, action: Selector) -> NSView {
        slider.target = self
        slider.action = action
        slider.translatesAutoresizingMaskIntoConstraints = false
        let lbl = makeLabel(label)
        lbl.widthAnchor.constraint(equalToConstant: 112).isActive = true
        slider.widthAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true
        let row = NSStackView(views: [lbl, slider])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }

    private func setupUI() {
        let title = ThemePalette.makeSectionTitle("实时着色器、视频播放与桌面时钟叠层")

        for mode in VideoFillMode.allCases {
            fillPopup.addItem(withTitle: mode.displayLabel)
            fillPopup.lastItem?.representedObject = mode.rawValue
        }
        for pos in ClockPosition.allCases {
            clockPosPopup.addItem(withTitle: pos.label)
            clockPosPopup.lastItem?.representedObject = pos.rawValue
        }
        for mins in [1, 5, 15, 30, 60] {
            intervalPopup.addItem(withTitle: "每 \(mins) 分钟")
            intervalPopup.lastItem?.representedObject = mins
        }
        [chkMuted, chkClockEnabled, chkClockSeconds, chkClockDate, chkPlaylistEnabled, chkPlaylistShuffle, chkAutoSyncSaver, chkSyncLockStill].forEach {
            $0.target = self
            $0.action = #selector(settingsControlChanged)
            $0.translatesAutoresizingMaskIntoConstraints = false
        }
        [volumeSlider, rateSlider, clockOpacitySlider, fillPopup, clockPosPopup, intervalPopup].forEach {
            $0.target = self
            $0.action = #selector(settingsControlChanged)
            $0.translatesAutoresizingMaskIntoConstraints = false
        }

        saverStatusLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        saverStatusLabel.textColor = .secondaryLabelColor
        saverStatusLabel.translatesAutoresizingMaskIntoConstraints = false

        resetShaderBtn.bezelStyle = .rounded
        resetShaderBtn.target = self
        resetShaderBtn.action = #selector(resetShaderDefaults)
        resetShaderBtn.translatesAutoresizingMaskIntoConstraints = false

        nextNowBtn.bezelStyle = .rounded
        nextNowBtn.target = self
        nextNowBtn.action = #selector(handleNextClick)
        nextNowBtn.translatesAutoresizingMaskIntoConstraints = false

        installSaverBtn.bezelStyle = .rounded
        installSaverBtn.target = self
        installSaverBtn.action = #selector(handleInstallSaverClick)
        installSaverBtn.translatesAutoresizingMaskIntoConstraints = false

        openSaverSettingsBtn.bezelStyle = .rounded
        openSaverSettingsBtn.target = self
        openSaverSettingsBtn.action = #selector(handleOpenSaverSettingsClick)
        openSaverSettingsBtn.translatesAutoresizingMaskIntoConstraints = false

        syncLockBtn.bezelStyle = .rounded
        syncLockBtn.target = self
        syncLockBtn.action = #selector(handleSyncLockClick)
        syncLockBtn.translatesAutoresizingMaskIntoConstraints = false

        let shaderCard = makeCard(title: "Metal 着色器实时调色（无需重新编译）", rows: [
            sliderRow(label: "流动速率:", slider: speedSlider, action: #selector(shaderSliderChanged)),
            sliderRow(label: "色彩强度:", slider: intensitySlider, action: #selector(shaderSliderChanged)),
            sliderRow(label: "色相偏移:", slider: hueSlider, action: #selector(shaderSliderChanged)),
            sliderRow(label: "纹理尺度:", slider: scaleSlider, action: #selector(shaderSliderChanged)),
            resetShaderBtn,
        ])

        let fillRow = NSStackView(views: [makeLabel("视频填充模式:"), fillPopup])
        fillRow.orientation = .horizontal
        fillRow.alignment = .centerY
        fillRow.spacing = 10
        fillRow.translatesAutoresizingMaskIntoConstraints = false

        let videoCard = makeCard(title: "本地视频解码与画面控制", rows: [
            chkMuted,
            sliderRow(label: "音量大小:", slider: volumeSlider, action: #selector(settingsControlChanged)),
            sliderRow(label: "播放倍速:", slider: rateSlider, action: #selector(settingsControlChanged)),
            fillRow,
        ])

        let posRow = NSStackView(views: [makeLabel("时钟摆放位置:"), clockPosPopup])
        posRow.orientation = .horizontal
        posRow.alignment = .centerY
        posRow.spacing = 10
        posRow.translatesAutoresizingMaskIntoConstraints = false

        let clockCard = makeCard(title: "桌面时钟悬浮叠层", rows: [
            chkClockEnabled,
            chkClockSeconds,
            chkClockDate,
            posRow,
            sliderRow(label: "组件不透明度:", slider: clockOpacitySlider, action: #selector(settingsControlChanged)),
        ])

        let intRow = NSStackView(views: [makeLabel("自动切换间隔:"), intervalPopup, nextNowBtn])
        intRow.orientation = .horizontal
        intRow.alignment = .centerY
        intRow.spacing = 10
        intRow.translatesAutoresizingMaskIntoConstraints = false

        let playlistCard = makeCard(title: "播放列表自动轮播", rows: [
            chkPlaylistEnabled,
            chkPlaylistShuffle,
            intRow,
        ])

        let saverRow = NSStackView(views: [installSaverBtn, openSaverSettingsBtn, syncLockBtn])
        saverRow.orientation = .horizontal
        saverRow.alignment = .centerY
        saverRow.spacing = 10
        saverRow.translatesAutoresizingMaskIntoConstraints = false

        let saverCard = makeCard(title: "macOS 系统原生屏保插件（.saver）与锁屏联动", rows: [
            saverStatusLabel,
            chkAutoSyncSaver,
            chkSyncLockStill,
            saverRow,
        ])

        let docView = FlippedContentView()
        docView.translatesAutoresizingMaskIntoConstraints = false
        let rootStack = NSStackView(views: [shaderCard, videoCard, clockCard, playlistCard, saverCard])
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 12
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        docView.addSubview(rootStack)

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.documentView = docView

        addSubview(title)
        addSubview(scroll)

        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),

            scroll.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),

            docView.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            docView.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            docView.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),

            rootStack.topAnchor.constraint(equalTo: docView.topAnchor, constant: 2),
            rootStack.leadingAnchor.constraint(equalTo: docView.leadingAnchor, constant: 4),
            rootStack.trailingAnchor.constraint(equalTo: docView.trailingAnchor, constant: -4),
            rootStack.bottomAnchor.constraint(equalTo: docView.bottomAnchor, constant: -14),
            shaderCard.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            videoCard.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            clockCard.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            playlistCard.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            saverCard.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
        ])
    }

    func updateValues(shader: ShaderParameters, settings: EngineSettings) {
        self.shaderParams = shader
        self.settings = settings

        speedSlider.doubleValue = shader.speed
        intensitySlider.doubleValue = shader.intensity
        hueSlider.doubleValue = shader.colorShift
        scaleSlider.doubleValue = shader.scale

        chkMuted.state = settings.playback.muted ? .on : .off
        volumeSlider.floatValue = settings.playback.volume
        rateSlider.floatValue = settings.playback.rate
        selectPopup(fillPopup, rawValue: settings.playback.fillMode.rawValue)

        chkClockEnabled.state = settings.clockOverlay.enabled ? .on : .off
        chkClockSeconds.state = settings.clockOverlay.showSeconds ? .on : .off
        chkClockDate.state = settings.clockOverlay.showDate ? .on : .off
        clockOpacitySlider.doubleValue = settings.clockOverlay.opacity
        selectPopup(clockPosPopup, rawValue: settings.clockOverlay.position.rawValue)

        chkPlaylistEnabled.state = settings.playlist.enabled ? .on : .off
        chkPlaylistShuffle.state = settings.playlist.shuffle ? .on : .off
        selectPopupInt(intervalPopup, value: settings.playlist.intervalMinutes)

        chkAutoSyncSaver.state = settings.screenSaver.autoSyncSystemSaver ? .on : .off
        chkSyncLockStill.state = settings.screenSaver.syncLockScreenStill ? .on : .off
    }

    func updateSystemSaverStatus(installed: Bool) {
        if installed {
            saverStatusLabel.stringValue = "系统屏保插件：已安装至 ~/Library/Screen Savers/MacDynamicWallpaper.saver"
            saverStatusLabel.textColor = .systemGreen
        } else {
            saverStatusLabel.stringValue = "系统屏保插件：尚未安装（点击下方按钮一键安装，支持锁屏动态屏保）"
            saverStatusLabel.textColor = .secondaryLabelColor
        }
    }

    private func selectPopup(_ popup: NSPopUpButton, rawValue: String) {
        for item in popup.itemArray where (item.representedObject as? String) == rawValue {
            popup.select(item)
            return
        }
    }

    private func selectPopupInt(_ popup: NSPopUpButton, value: Int) {
        for item in popup.itemArray where (item.representedObject as? Int) == value {
            popup.select(item)
            return
        }
    }

    @objc private func shaderSliderChanged() {
        shaderParams = ShaderParameters(
            speed: speedSlider.doubleValue,
            intensity: intensitySlider.doubleValue,
            colorShift: hueSlider.doubleValue,
            scale: scaleSlider.doubleValue
        )
        onShaderParamsChanged?(shaderParams)
    }

    @objc private func resetShaderDefaults() {
        shaderParams = .standard
        updateValues(shader: shaderParams, settings: settings)
        onShaderParamsChanged?(shaderParams)
    }

    @objc private func settingsControlChanged() {
        settings.playback.muted = chkMuted.state == .on
        settings.playback.volume = volumeSlider.floatValue
        settings.playback.rate = rateSlider.floatValue
        if let rawFill = fillPopup.selectedItem?.representedObject as? String,
           let mode = VideoFillMode(rawValue: rawFill) {
            settings.playback.fillMode = mode
        }

        settings.clockOverlay.enabled = chkClockEnabled.state == .on
        settings.clockOverlay.showSeconds = chkClockSeconds.state == .on
        settings.clockOverlay.showDate = chkClockDate.state == .on
        settings.clockOverlay.opacity = clockOpacitySlider.doubleValue
        if let rawPos = clockPosPopup.selectedItem?.representedObject as? String,
           let pos = ClockPosition(rawValue: rawPos) {
            settings.clockOverlay.position = pos
        }

        settings.playlist.enabled = chkPlaylistEnabled.state == .on
        settings.playlist.shuffle = chkPlaylistShuffle.state == .on
        if let mins = intervalPopup.selectedItem?.representedObject as? Int {
            settings.playlist.intervalMinutes = mins
        }

        settings.screenSaver.autoSyncSystemSaver = chkAutoSyncSaver.state == .on
        settings.screenSaver.syncLockScreenStill = chkSyncLockStill.state == .on

        onSettingsChanged?(settings)
    }

    @objc private func handleNextClick() {
        onNextWallpaper?()
    }

    @objc private func handleInstallSaverClick() {
        onInstallSystemSaver?()
    }

    @objc private func handleOpenSaverSettingsClick() {
        onOpenSystemSaverSettings?()
    }

    @objc private func handleSyncLockClick() {
        onSyncLockScreenNow?()
    }
}

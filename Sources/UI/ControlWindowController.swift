import AppKit

final class ControlWindowController: NSWindowController, NSWindowDelegate {
    enum TabIndex: Int {
        case gallery = 0
        case workshop = 1
        case performance = 2
        case playback = 3
    }

    let galleryPanel = GalleryPanelView(frame: .zero)
    let workshopPanel = WorkshopPanelView(frame: .zero)
    let performancePanel = PerformancePanelView(frame: .zero)
    let playbackPanel = PlaybackOverlayPanelView(frame: .zero)

    private let sidebarView = DynamicSurfaceView { ThemePalette.sidebarBackground }
    private let contentHost = DynamicSurfaceView { ThemePalette.canvasBackground }
    private var navButtons: [NSButton] = []
    private let footerMemLabel = NSTextField(labelWithString: "内存 -- MB")
    private let footerStateLabel = NSTextField(labelWithString: "状态: 就绪")
    private let pauseBtn = NSButton(title: "暂停渲染", target: nil, action: nil)
    private let updateBtn = NSButton(title: "v\(AppUpdateService.currentAppVersion()) · 检查更新", target: nil, action: nil)
    private var activeTab: TabIndex = .gallery

    var onTogglePause: (() -> Void)?
    var onTabChanged: ((TabIndex) -> Void)?
    var onWindowClosed: (() -> Void)?
    var onCheckForUpdates: (() -> Void)?

    init() {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 980, height: 650),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "Mac动态壁纸引擎"
        win.minSize = NSSize(width: 820, height: 540)
        win.maxSize = NSSize(width: 2400, height: 1800)
        win.isReleasedWhenClosed = false
        win.center()
        super.init(window: win)
        win.delegate = self
        setupLayout()
        selectTab(.gallery)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupLayout() {
        guard let root = window?.contentView else { return }

        sidebarView.translatesAutoresizingMaskIntoConstraints = false

        let appBrand = NSTextField(labelWithString: "Mac动态壁纸引擎")
        appBrand.translatesAutoresizingMaskIntoConstraints = false
        appBrand.font = NSFont.systemFont(ofSize: 15, weight: .bold)

        let subBrand = NSTextField(labelWithString: "Swift + VideoToolbox 低功耗内核")
        subBrand.translatesAutoresizingMaskIntoConstraints = false
        subBrand.font = NSFont.systemFont(ofSize: 11)
        subBrand.textColor = .secondaryLabelColor

        let titles = ["壁纸资源库", "创意工坊", "性能与省电", "参数与叠层"]
        for (idx, t) in titles.enumerated() {
            let btn = NSButton(title: t, target: self, action: #selector(navClicked(_:)))
            btn.tag = idx
            btn.isBordered = false
            btn.wantsLayer = true
            btn.layer?.cornerRadius = 8
            btn.font = NSFont.systemFont(ofSize: 13, weight: .medium)
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.heightAnchor.constraint(equalToConstant: 30).isActive = true
            navButtons.append(btn)
        }

        let navStack = NSStackView(views: navButtons)
        navStack.orientation = .vertical
        navStack.spacing = 6
        navStack.translatesAutoresizingMaskIntoConstraints = false

        let statusCard = DynamicCardView(frame: .zero)
        statusCard.translatesAutoresizingMaskIntoConstraints = false

        footerMemLabel.translatesAutoresizingMaskIntoConstraints = false
        footerMemLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .bold)
        footerMemLabel.lineBreakMode = .byTruncatingTail
        footerMemLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        footerStateLabel.translatesAutoresizingMaskIntoConstraints = false
        footerStateLabel.font = NSFont.systemFont(ofSize: 11.5)
        footerStateLabel.textColor = .secondaryLabelColor
        footerStateLabel.lineBreakMode = .byTruncatingTail
        footerStateLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        pauseBtn.translatesAutoresizingMaskIntoConstraints = false
        pauseBtn.bezelStyle = .rounded
        pauseBtn.target = self
        pauseBtn.action = #selector(handlePauseClicked)

        statusCard.addSubview(footerMemLabel)
        statusCard.addSubview(footerStateLabel)
        statusCard.addSubview(pauseBtn)

        NSLayoutConstraint.activate([
            footerMemLabel.topAnchor.constraint(equalTo: statusCard.topAnchor, constant: 10),
            footerMemLabel.leadingAnchor.constraint(equalTo: statusCard.leadingAnchor, constant: 10),
            footerMemLabel.trailingAnchor.constraint(equalTo: statusCard.trailingAnchor, constant: -10),

            footerStateLabel.topAnchor.constraint(equalTo: footerMemLabel.bottomAnchor, constant: 3),
            footerStateLabel.leadingAnchor.constraint(equalTo: statusCard.leadingAnchor, constant: 10),
            footerStateLabel.trailingAnchor.constraint(equalTo: statusCard.trailingAnchor, constant: -10),

            pauseBtn.topAnchor.constraint(equalTo: footerStateLabel.bottomAnchor, constant: 9),
            pauseBtn.leadingAnchor.constraint(equalTo: statusCard.leadingAnchor, constant: 10),
            pauseBtn.trailingAnchor.constraint(equalTo: statusCard.trailingAnchor, constant: -10),
            pauseBtn.bottomAnchor.constraint(equalTo: statusCard.bottomAnchor, constant: -10),
        ])

        updateBtn.translatesAutoresizingMaskIntoConstraints = false
        updateBtn.isBordered = false
        updateBtn.wantsLayer = true
        updateBtn.layer?.cornerRadius = 7
        updateBtn.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.05).cgColor
        updateBtn.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        updateBtn.target = self
        updateBtn.action = #selector(handleCheckUpdateClicked)
        updateAvailableBadge(latestVersion: nil)

        sidebarView.addSubview(appBrand)
        sidebarView.addSubview(subBrand)
        sidebarView.addSubview(navStack)
        sidebarView.addSubview(updateBtn)
        sidebarView.addSubview(statusCard)

        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false

        contentHost.translatesAutoresizingMaskIntoConstraints = false

        [galleryPanel, workshopPanel, performancePanel, playbackPanel].forEach { panel in
            contentHost.addSubview(panel)
            NSLayoutConstraint.activate([
                panel.topAnchor.constraint(equalTo: contentHost.topAnchor),
                panel.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
                panel.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor),
                panel.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor),
            ])
        }

        root.addSubview(sidebarView)
        root.addSubview(divider)
        root.addSubview(contentHost)

        NSLayoutConstraint.activate([
            sidebarView.topAnchor.constraint(equalTo: root.topAnchor),
            sidebarView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sidebarView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sidebarView.widthAnchor.constraint(equalToConstant: 204),

            appBrand.topAnchor.constraint(equalTo: sidebarView.topAnchor, constant: 18),
            appBrand.leadingAnchor.constraint(equalTo: sidebarView.leadingAnchor, constant: 16),

            subBrand.topAnchor.constraint(equalTo: appBrand.bottomAnchor, constant: 2),
            subBrand.leadingAnchor.constraint(equalTo: sidebarView.leadingAnchor, constant: 16),

            navStack.topAnchor.constraint(equalTo: subBrand.bottomAnchor, constant: 18),
            navStack.leadingAnchor.constraint(equalTo: sidebarView.leadingAnchor, constant: 12),
            navStack.trailingAnchor.constraint(equalTo: sidebarView.trailingAnchor, constant: -12),

            updateBtn.leadingAnchor.constraint(equalTo: sidebarView.leadingAnchor, constant: 12),
            updateBtn.trailingAnchor.constraint(equalTo: sidebarView.trailingAnchor, constant: -12),
            updateBtn.bottomAnchor.constraint(equalTo: statusCard.topAnchor, constant: -8),
            updateBtn.heightAnchor.constraint(equalToConstant: 26),

            statusCard.leadingAnchor.constraint(equalTo: sidebarView.leadingAnchor, constant: 12),
            statusCard.trailingAnchor.constraint(equalTo: sidebarView.trailingAnchor, constant: -12),
            statusCard.bottomAnchor.constraint(equalTo: sidebarView.bottomAnchor, constant: -14),

            divider.topAnchor.constraint(equalTo: root.topAnchor),
            divider.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: sidebarView.trailingAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),

            contentHost.topAnchor.constraint(equalTo: root.topAnchor),
            contentHost.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            contentHost.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            contentHost.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        ])

        for btn in navButtons {
            btn.widthAnchor.constraint(equalTo: navStack.widthAnchor).isActive = true
        }
    }

    func selectTab(_ tab: TabIndex) {
        activeTab = tab
        for btn in navButtons {
            let isSelected = (btn.tag == tab.rawValue)
            btn.state = isSelected ? .on : .off
            btn.wantsLayer = true
            btn.layer?.cornerRadius = 8
            btn.layer?.backgroundColor = isSelected
                ? ThemePalette.brandAccent.cgColor
                : NSColor.labelColor.withAlphaComponent(0.05).cgColor
            btn.contentTintColor = isSelected ? .white : .labelColor
            let titleAttr = NSAttributedString(
                string: btn.title,
                attributes: [
                    .foregroundColor: isSelected ? NSColor.white : NSColor.labelColor,
                    .font: NSFont.systemFont(ofSize: 13, weight: isSelected ? .semibold : .medium)
                ]
            )
            btn.attributedTitle = titleAttr
        }
        galleryPanel.isHidden = tab != .gallery
        workshopPanel.isHidden = tab != .workshop
        performancePanel.isHidden = tab != .performance
        playbackPanel.isHidden = tab != .playback
        onTabChanged?(tab)
    }

    func updateFooterTelemetry(_ snap: TelemetrySnapshot, manualPaused: Bool) {
        footerMemLabel.stringValue = String(format: "%.1f MB · %.1f%% CPU", snap.memoryMB, snap.cpuPercent)
        footerStateLabel.stringValue = "\(snap.governorState.badgeText) · \(snap.effectiveFPS) FPS"
        pauseBtn.title = manualPaused ? "恢复桌面渲染" : "手动暂停渲染"
    }

    @objc private func navClicked(_ sender: NSButton) {
        if let tab = TabIndex(rawValue: sender.tag) {
            selectTab(tab)
        }
    }

    func updateAvailableBadge(latestVersion: String?) {
        let current = AppUpdateService.currentAppVersion()
        if let latest = latestVersion, !latest.isEmpty {
            updateBtn.layer?.backgroundColor = ThemePalette.brandAccent.withAlphaComponent(0.16).cgColor
            updateBtn.attributedTitle = NSAttributedString(
                string: "↑ 新版本 v\(latest)",
                attributes: [
                    .foregroundColor: ThemePalette.brandAccent,
                    .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
                ]
            )
        } else {
            updateBtn.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.05).cgColor
            updateBtn.attributedTitle = NSAttributedString(
                string: "v\(current) · 检查更新",
                attributes: [
                    .foregroundColor: NSColor.secondaryLabelColor,
                    .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
                ]
            )
        }
    }

    @objc private func handlePauseClicked() {
        onTogglePause?()
    }

    @objc private func handleCheckUpdateClicked() {
        onCheckForUpdates?()
    }

    func windowWillClose(_ notification: Notification) {
        onWindowClosed?()
    }
}

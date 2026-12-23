import AppKit
import UniformTypeIdentifiers

final class GalleryPanelView: NSView {
    enum FilterKind: Int {
        case all = 0
        case video = 1
        case favorite = 2
    }

    private let filterControl = NSSegmentedControl(labels: ["全部", "本地视频", "收藏"], trackingMode: .selectOne, target: nil, action: nil)
    private let importBtn = NSButton(title: "+ 导入视频 (.mp4/.mov)", target: nil, action: nil)

    private let displayBar = DynamicCardView(frame: .zero)
    private let displayTargetLabel = NSTextField(labelWithString: "应用目标:")
    private let displayTargetPopup = NSPopUpButton()
    private let displayStatusLabel = NSTextField(labelWithString: "")
    private let syncAllDisplaysBtn = NSButton(title: "同步全部屏幕", target: nil, action: nil)

    private let scrollView = NSScrollView()
    private let gridHost = FlippedContentView()
    private let emptyLabel = NSTextField(wrappingLabelWithString: "暂无壁纸\n请前往「创意工坊」下载视频壁纸，拖入本地视频，或点击右上角「+ 导入视频」。")
    private let hintLabel = ThemePalette.makeSubtitle("提示：可拖入本地 .mp4 / .mov / .m4v 视频自动去重导入，支持多显示器分别设置不同壁纸（也可右键卡片单独指定）。")

    private var currentItems: [WallpaperItem] = []
    private var currentActiveID: String?
    private var displays: [DisplayDescriptor] = []
    private var displayAssignments: [String: String] = [:]
    private var selectedDisplayKey: String?

    var onSelectWallpaperForDisplay: ((WallpaperItem, String?) -> Void)?
    var onTargetDisplayChanged: ((String?) -> Void)?
    var onSyncAllDisplays: (() -> Void)?
    var onToggleFavorite: ((WallpaperItem) -> Void)?
    var onDeleteWallpaper: ((WallpaperItem) -> Void)?
    var onImportVideoURLs: (([URL]) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        registerForDraggedTypes([.fileURL])
        setupUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func setupUI() {
        let heading = ThemePalette.makeSectionTitle("动态视频壁纸资源库")
        hintLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        filterControl.selectedSegment = 0
        filterControl.target = self
        filterControl.action = #selector(filterChanged)
        filterControl.translatesAutoresizingMaskIntoConstraints = false

        importBtn.bezelStyle = .rounded
        importBtn.target = self
        importBtn.action = #selector(handleImportClick)
        importBtn.translatesAutoresizingMaskIntoConstraints = false

        displayBar.translatesAutoresizingMaskIntoConstraints = false

        displayTargetLabel.translatesAutoresizingMaskIntoConstraints = false
        displayTargetLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        displayTargetLabel.textColor = .labelColor
        displayTargetLabel.setContentHuggingPriority(.required, for: .horizontal)

        displayTargetPopup.translatesAutoresizingMaskIntoConstraints = false
        displayTargetPopup.font = NSFont.systemFont(ofSize: 12)
        displayTargetPopup.target = self
        displayTargetPopup.action = #selector(handleDisplayTargetChanged)
        displayTargetPopup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        displayTargetPopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 160).isActive = true

        displayStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        displayStatusLabel.font = NSFont.systemFont(ofSize: 11.5)
        displayStatusLabel.textColor = .secondaryLabelColor
        displayStatusLabel.lineBreakMode = .byTruncatingTail
        displayStatusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        syncAllDisplaysBtn.translatesAutoresizingMaskIntoConstraints = false
        syncAllDisplaysBtn.bezelStyle = .rounded
        syncAllDisplaysBtn.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        syncAllDisplaysBtn.target = self
        syncAllDisplaysBtn.action = #selector(handleSyncAllDisplays)
        syncAllDisplaysBtn.setContentHuggingPriority(.required, for: .horizontal)
        syncAllDisplaysBtn.isHidden = true

        let displayRow = NSStackView(views: [displayTargetLabel, displayTargetPopup, displayStatusLabel, syncAllDisplaysBtn])
        displayRow.orientation = .horizontal
        displayRow.alignment = .centerY
        displayRow.spacing = 8
        displayRow.translatesAutoresizingMaskIntoConstraints = false
        displayBar.addSubview(displayRow)

        gridHost.translatesAutoresizingMaskIntoConstraints = true

        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.font = NSFont.systemFont(ofSize: 13)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.isHidden = true

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.documentView = gridHost
        scrollView.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(scrollFrameChanged),
            name: NSView.frameDidChangeNotification,
            object: scrollView.contentView
        )

        addSubview(heading)
        addSubview(hintLabel)
        addSubview(filterControl)
        addSubview(importBtn)
        addSubview(displayBar)
        addSubview(scrollView)
        addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            heading.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            heading.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),

            hintLabel.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 4),
            hintLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            hintLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),

            filterControl.topAnchor.constraint(equalTo: hintLabel.bottomAnchor, constant: 12),
            filterControl.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),

            importBtn.centerYAnchor.constraint(equalTo: filterControl.centerYAnchor),
            importBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),

            displayBar.topAnchor.constraint(equalTo: filterControl.bottomAnchor, constant: 10),
            displayBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            displayBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),

            displayRow.topAnchor.constraint(equalTo: displayBar.topAnchor, constant: 7),
            displayRow.bottomAnchor.constraint(equalTo: displayBar.bottomAnchor, constant: -7),
            displayRow.leadingAnchor.constraint(equalTo: displayBar.leadingAnchor, constant: 12),
            displayRow.trailingAnchor.constraint(equalTo: displayBar.trailingAnchor, constant: -12),

            scrollView.topAnchor.constraint(equalTo: displayBar.bottomAnchor, constant: 12),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),

            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: scrollView.leadingAnchor, constant: 24),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: scrollView.trailingAnchor, constant: -24),
        ])

        refreshDisplayTargetControls()
    }

    func selectedTargetDisplayKey() -> String? {
        selectedDisplayKey
    }

    func reload(
        items: [WallpaperItem],
        activeID: String?,
        displays: [DisplayDescriptor] = [],
        displayAssignments: [String: String] = [:]
    ) {
        self.currentItems = items
        self.currentActiveID = activeID
        self.displays = displays
        self.displayAssignments = displayAssignments
        if let selected = selectedDisplayKey, !displays.contains(where: { $0.key == selected }) {
            selectedDisplayKey = nil
        }
        refreshDisplayTargetControls()
        rebuildGrid()
    }

    private func refreshDisplayTargetControls() {
        displayTargetPopup.removeAllItems()
        displayTargetPopup.addItem(withTitle: "全部显示器（同步）")
        displayTargetPopup.lastItem?.representedObject = ""

        for display in displays {
            displayTargetPopup.addItem(withTitle: display.displayMenuTitle)
            displayTargetPopup.lastItem?.representedObject = display.key
        }

        if let selected = selectedDisplayKey,
           let idx = displays.firstIndex(where: { $0.key == selected }) {
            displayTargetPopup.selectItem(at: idx + 1)
        } else {
            displayTargetPopup.selectItem(at: 0)
        }

        let validOverrideKeys = displayAssignments.keys.filter { key in
            displays.contains(where: { $0.key == key })
        }
        let hasOverrides = !displayAssignments.isEmpty
        syncAllDisplaysBtn.isHidden = !hasOverrides

        if displays.count <= 1 {
            displayStatusLabel.stringValue = "当前 1 台显示器（外接副屏后可分别指定不同壁纸）"
        } else if !validOverrideKeys.isEmpty {
            displayStatusLabel.stringValue = "多屏独立模式：\(displays.count) 台显示器（已单独指定 \(validOverrideKeys.count) 台）"
        } else {
            displayStatusLabel.stringValue = "已检测到 \(displays.count) 台显示器（选择上方目标后点击卡片单独设置）"
        }
    }

    override func layout() {
        super.layout()
        layoutCards()
    }

    @objc private func scrollFrameChanged() {
        layoutCards()
    }

    @objc private func filterChanged() {
        rebuildGrid()
    }

    @objc private func handleDisplayTargetChanged() {
        if let raw = displayTargetPopup.selectedItem?.representedObject as? String, !raw.isEmpty {
            selectedDisplayKey = raw
        } else {
            selectedDisplayKey = nil
        }
        rebuildGrid()
        onTargetDisplayChanged?(selectedDisplayKey)
    }

    @objc private func handleSyncAllDisplays() {
        selectedDisplayKey = nil
        onSyncAllDisplays?()
    }

    private func filteredItems() -> [WallpaperItem] {
        let mode = FilterKind(rawValue: filterControl.selectedSegment) ?? .all
        switch mode {
        case .all, .video:
            return currentItems
        case .favorite:
            return currentItems.filter { $0.isFavorite }
        }
    }

    private func assignedBadges(forWallpaperID wallpaperID: String) -> [String] {
        guard displays.count > 1 || !displayAssignments.isEmpty else {
            return []
        }
        var badges: [String] = []
        for display in displays {
            let effectiveID = displayAssignments[display.key] ?? currentActiveID
            if effectiveID == wallpaperID {
                badges.append(display.shortBadge)
            }
        }
        return badges
    }

    private func rebuildGrid() {
        gridHost.subviews.forEach { $0.removeFromSuperview() }
        let items = filteredItems()
        emptyLabel.isHidden = !items.isEmpty
        if items.isEmpty {
            let mode = FilterKind(rawValue: filterControl.selectedSegment) ?? .all
            emptyLabel.stringValue = (mode == .favorite)
                ? "暂无收藏壁纸\n点击卡片上的星标 ☆ 即可加入收藏。"
                : "暂无壁纸\n请前往「创意工坊」下载视频壁纸，拖入本地视频，或点击右上角「+ 导入视频」。"
        }

        let highlightedID: String?
        if let targetKey = selectedDisplayKey {
            highlightedID = displayAssignments[targetKey] ?? currentActiveID
        } else {
            highlightedID = currentActiveID
        }

        for item in items {
            let card = WallpaperCardView(
                item: item,
                isSelected: item.id == highlightedID,
                assignedDisplays: assignedBadges(forWallpaperID: item.id),
                availableDisplays: displays
            )
            card.onSelect = { [weak self] picked in
                guard let self else { return }
                self.onSelectWallpaperForDisplay?(picked, self.selectedDisplayKey)
            }
            card.onAssignToDisplay = { [weak self] picked, displayKey in
                self?.onSelectWallpaperForDisplay?(picked, displayKey)
            }
            card.onToggleFavorite = { [weak self] picked in
                self?.onToggleFavorite?(picked)
            }
            card.onDelete = { [weak self] picked in
                self?.onDeleteWallpaper?(picked)
            }
            gridHost.addSubview(card)
        }
        layoutCards()
    }

    private func layoutCards() {
        let contentW = max(240.0, scrollView.contentSize.width)
        let cardW: CGFloat = 224
        let cardH: CGFloat = 182
        let gap: CGFloat = 14
        let cols = max(1, Int((contentW - 8.0 + gap) / (cardW + gap)))

        var maxBottom: CGFloat = 12
        for (idx, view) in gridHost.subviews.enumerated() {
            let col = idx % cols
            let row = idx / cols
            let x = 4 + CGFloat(col) * (cardW + gap)
            let y = 4 + CGFloat(row) * (cardH + gap)
            view.frame = NSRect(x: x, y: y, width: cardW, height: cardH)
            maxBottom = max(maxBottom, y + cardH + 16)
        }
        gridHost.frame = NSRect(x: 0, y: 0, width: contentW, height: max(maxBottom, scrollView.contentSize.height))
    }

    @objc private func handleImportClick() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie, UTType(filenameExtension: "m4v") ?? .movie]
        panel.prompt = "导入桌面视频壁纸"
        if panel.runModal() == .OK {
            onImportVideoURLs?(panel.urls)
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL],
              !urls.isEmpty else {
            return false
        }
        onImportVideoURLs?(urls)
        return true
    }
}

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
    private let sampleBtn = NSButton(title: "生成示例视频", target: nil, action: nil)
    private let scrollView = NSScrollView()
    private let gridHost = FlippedContentView()
    private let emptyLabel = NSTextField(wrappingLabelWithString: "暂无壁纸\n请前往「创意工坊」下载视频壁纸，拖入本地视频，或点击右上角「生成示例视频」。")
    private let hintLabel = ThemePalette.makeSubtitle("提示：可拖入本地 .mp4 / .mov / .m4v 视频自动去重导入，或前往「创意工坊」一键下载视频壁纸。")

    private var currentItems: [WallpaperItem] = []
    private var currentActiveID: String?

    var onSelectWallpaper: ((WallpaperItem) -> Void)?
    var onToggleFavorite: ((WallpaperItem) -> Void)?
    var onDeleteWallpaper: ((WallpaperItem) -> Void)?
    var onImportVideoURLs: (([URL]) -> Void)?
    var onGenerateSampleVideo: (() -> Void)?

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

        sampleBtn.bezelStyle = .rounded
        sampleBtn.target = self
        sampleBtn.action = #selector(handleSampleClick)
        sampleBtn.translatesAutoresizingMaskIntoConstraints = false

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
        addSubview(sampleBtn)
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

            sampleBtn.centerYAnchor.constraint(equalTo: filterControl.centerYAnchor),
            sampleBtn.trailingAnchor.constraint(equalTo: importBtn.leadingAnchor, constant: -8),

            importBtn.centerYAnchor.constraint(equalTo: filterControl.centerYAnchor),
            importBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),

            scrollView.topAnchor.constraint(equalTo: filterControl.bottomAnchor, constant: 14),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),

            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: scrollView.leadingAnchor, constant: 24),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: scrollView.trailingAnchor, constant: -24),
        ])
    }

    func reload(items: [WallpaperItem], activeID: String?) {
        self.currentItems = items
        self.currentActiveID = activeID
        rebuildGrid()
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

    private func filteredItems() -> [WallpaperItem] {
        let mode = FilterKind(rawValue: filterControl.selectedSegment) ?? .all
        switch mode {
        case .all, .video:
            return currentItems
        case .favorite:
            return currentItems.filter { $0.isFavorite }
        }
    }

    private func rebuildGrid() {
        gridHost.subviews.forEach { $0.removeFromSuperview() }
        let items = filteredItems()
        emptyLabel.isHidden = !items.isEmpty
        if items.isEmpty {
            let mode = FilterKind(rawValue: filterControl.selectedSegment) ?? .all
            emptyLabel.stringValue = (mode == .favorite)
                ? "暂无收藏壁纸\n点击卡片上的星标 ☆ 即可加入收藏。"
                : "暂无壁纸\n请前往「创意工坊」下载视频壁纸，拖入本地视频，或点击右上角「生成示例视频」。"
        }
        for item in items {
            let card = WallpaperCardView(item: item, isSelected: item.id == currentActiveID)
            card.onSelect = { [weak self] picked in
                self?.onSelectWallpaper?(picked)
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

    @objc private func handleSampleClick() {
        onGenerateSampleVideo?()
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

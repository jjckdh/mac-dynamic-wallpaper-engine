import AppKit

final class WallpaperCardView: NSView {
    private let item: WallpaperItem
    private let isSelected: Bool
    private let assignedDisplays: [String]
    private let availableDisplays: [DisplayDescriptor]

    private let thumbView = NSImageView()
    private let displayBadgeLabel = NSTextField(labelWithString: "")
    private let badgeLabel: NSTextField
    private let favButton = NSButton()
    private let deleteButton = NSButton()
    private let titleLabel = NSTextField(labelWithString: "")
    private let metaLabel = NSTextField(labelWithString: "")

    var onSelect: ((WallpaperItem) -> Void)?
    var onAssignToDisplay: ((WallpaperItem, String?) -> Void)?
    var onToggleFavorite: ((WallpaperItem) -> Void)?
    var onDelete: ((WallpaperItem) -> Void)?

    init(
        item: WallpaperItem,
        isSelected: Bool,
        assignedDisplays: [String] = [],
        availableDisplays: [DisplayDescriptor] = []
    ) {
        self.item = item
        self.isSelected = isSelected
        self.assignedDisplays = assignedDisplays
        self.availableDisplays = availableDisplays
        self.badgeLabel = ThemePalette.makePillLabel(item.kind.displayLabel, tint: ThemePalette.indigoAccent)
        super.init(frame: NSRect(x: 0, y: 0, width: 224, height: 182))
        translatesAutoresizingMaskIntoConstraints = true
        wantsLayer = true
        ThemePalette.styleCardLayer(layer, active: isSelected)
        setupSubviews()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateLayer() {
        ThemePalette.styleCardLayer(layer, active: isSelected)
    }

    private func setupSubviews() {
        thumbView.translatesAutoresizingMaskIntoConstraints = false
        thumbView.imageScaling = .scaleAxesIndependently
        thumbView.wantsLayer = true
        thumbView.layer?.cornerRadius = 8
        thumbView.layer?.masksToBounds = true
        thumbView.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.85).cgColor
        if !item.thumbnailPath.isEmpty, let img = NSImage(contentsOfFile: item.thumbnailPath) {
            thumbView.image = img
        }

        displayBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        displayBadgeLabel.font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        displayBadgeLabel.textColor = .white
        displayBadgeLabel.wantsLayer = true
        displayBadgeLabel.layer?.backgroundColor = ThemePalette.tealAccent.withAlphaComponent(0.88).cgColor
        displayBadgeLabel.layer?.cornerRadius = 5
        if assignedDisplays.isEmpty {
            displayBadgeLabel.isHidden = true
        } else {
            displayBadgeLabel.stringValue = "  " + assignedDisplays.joined(separator: " · ") + "  "
            displayBadgeLabel.isHidden = false
        }

        favButton.translatesAutoresizingMaskIntoConstraints = false
        favButton.isBordered = false
        favButton.bezelStyle = .shadowlessSquare
        favButton.title = item.isFavorite ? "★" : "☆"
        favButton.font = NSFont.systemFont(ofSize: 13)
        favButton.contentTintColor = item.isFavorite ? ThemePalette.amberAccent : .secondaryLabelColor
        favButton.target = self
        favButton.action = #selector(handleFav)

        deleteButton.translatesAutoresizingMaskIntoConstraints = false
        deleteButton.isBordered = false
        deleteButton.title = "✕"
        deleteButton.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        deleteButton.contentTintColor = .systemRed
        deleteButton.target = self
        deleteButton.action = #selector(handleDelete)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.stringValue = item.title
        titleLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        metaLabel.translatesAutoresizingMaskIntoConstraints = false
        metaLabel.stringValue = "\(item.resolutionText) · \(item.formattedSize)"
        metaLabel.font = NSFont.systemFont(ofSize: 10.5)
        metaLabel.textColor = .secondaryLabelColor
        metaLabel.lineBreakMode = .byTruncatingTail
        metaLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        addSubview(thumbView)
        addSubview(displayBadgeLabel)
        addSubview(badgeLabel)
        addSubview(favButton)
        addSubview(deleteButton)
        addSubview(titleLabel)
        addSubview(metaLabel)

        NSLayoutConstraint.activate([
            thumbView.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            thumbView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            thumbView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            thumbView.heightAnchor.constraint(equalToConstant: 100),

            displayBadgeLabel.trailingAnchor.constraint(equalTo: thumbView.trailingAnchor, constant: -6),
            displayBadgeLabel.bottomAnchor.constraint(equalTo: thumbView.bottomAnchor, constant: -6),
            displayBadgeLabel.heightAnchor.constraint(equalToConstant: 18),

            badgeLabel.topAnchor.constraint(equalTo: thumbView.bottomAnchor, constant: 8),
            badgeLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            badgeLabel.heightAnchor.constraint(equalToConstant: 18),

            deleteButton.centerYAnchor.constraint(equalTo: badgeLabel.centerYAnchor),
            deleteButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),

            favButton.centerYAnchor.constraint(equalTo: badgeLabel.centerYAnchor),
            favButton.trailingAnchor.constraint(equalTo: deleteButton.leadingAnchor, constant: -4),

            titleLabel.topAnchor.constraint(equalTo: badgeLabel.bottomAnchor, constant: 6),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),

            metaLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 3),
            metaLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            metaLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
        ])
    }

    override func mouseDown(with event: NSEvent) {
        onSelect?(item)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let contextMenu = NSMenu()

        let applyAllItem = NSMenuItem(title: "应用到全部显示器（同步）", action: #selector(handleAssignAll), keyEquivalent: "")
        applyAllItem.target = self
        contextMenu.addItem(applyAllItem)

        for display in availableDisplays {
            let dispItem = NSMenuItem(
                title: "仅应用到 \(display.displayMenuTitle)",
                action: #selector(handleAssignSpecific(_:)),
                keyEquivalent: ""
            )
            dispItem.target = self
            dispItem.representedObject = display.key
            contextMenu.addItem(dispItem)
        }

        contextMenu.addItem(.separator())

        let favItem = NSMenuItem(title: item.isFavorite ? "取消收藏" : "加入收藏", action: #selector(handleFav), keyEquivalent: "")
        favItem.target = self
        contextMenu.addItem(favItem)

        let delItem = NSMenuItem(title: "删除壁纸", action: #selector(handleDelete), keyEquivalent: "")
        delItem.target = self
        contextMenu.addItem(delItem)

        return contextMenu
    }

    @objc private func handleAssignAll() {
        onAssignToDisplay?(item, nil)
    }

    @objc private func handleAssignSpecific(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String, !key.isEmpty else { return }
        onAssignToDisplay?(item, key)
    }

    @objc private func handleFav() {
        onToggleFavorite?(item)
    }

    @objc private func handleDelete() {
        onDelete?(item)
    }
}

import AppKit

final class WallpaperCardView: NSView {
    private let item: WallpaperItem
    private let isSelected: Bool

    private let thumbView = NSImageView()
    private let badgeLabel: NSTextField
    private let favButton = NSButton()
    private let deleteButton = NSButton()
    private let titleLabel = NSTextField(labelWithString: "")
    private let metaLabel = NSTextField(labelWithString: "")

    var onSelect: ((WallpaperItem) -> Void)?
    var onToggleFavorite: ((WallpaperItem) -> Void)?
    var onDelete: ((WallpaperItem) -> Void)?

    init(item: WallpaperItem, isSelected: Bool) {
        self.item = item
        self.isSelected = isSelected
        let badgeTint = item.kind == .metalShader ? ThemePalette.tealAccent : ThemePalette.indigoAccent
        self.badgeLabel = ThemePalette.makePillLabel(item.kind.displayLabel, tint: badgeTint)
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
        deleteButton.isHidden = item.isBuiltIn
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

            badgeLabel.topAnchor.constraint(equalTo: thumbView.bottomAnchor, constant: 8),
            badgeLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            badgeLabel.heightAnchor.constraint(equalToConstant: 18),

            deleteButton.centerYAnchor.constraint(equalTo: badgeLabel.centerYAnchor),
            deleteButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),

            favButton.centerYAnchor.constraint(equalTo: badgeLabel.centerYAnchor),
            favButton.trailingAnchor.constraint(equalTo: item.isBuiltIn ? trailingAnchor : deleteButton.leadingAnchor, constant: item.isBuiltIn ? -8 : -4),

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

    @objc private func handleFav() {
        onToggleFavorite?(item)
    }

    @objc private func handleDelete() {
        onDelete?(item)
    }
}

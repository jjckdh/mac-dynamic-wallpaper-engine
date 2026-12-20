import AppKit

final class WorkshopCardView: NSView {
    let item: WorkshopCatalogItem
    private var isDownloaded: Bool
    private let thumbView = NSView()
    private let previewBadge = NSTextField(labelWithString: "  预览  ")
    private let badgeLabel: NSTextField
    private let titleLabel = NSTextField(labelWithString: "")
    private let subStateLabel = NSTextField(labelWithString: "")
    private let actionButton = NSButton(title: "⬇ 下载并应用", target: nil, action: nil)

    var onDownloadClicked: ((WorkshopCatalogItem) -> Void)?
    var onPreviewClicked: ((WorkshopCatalogItem) -> Void)?

    init(item: WorkshopCatalogItem, isDownloaded: Bool, isDownloading: Bool, anyBusy: Bool) {
        self.item = item
        self.isDownloaded = isDownloaded
        self.badgeLabel = ThemePalette.makePillLabel("\(item.tagLabel) · #\(item.id)", tint: ThemePalette.indigoAccent)
        super.init(frame: NSRect(x: 0, y: 0, width: 224, height: 212))
        translatesAutoresizingMaskIntoConstraints = true
        wantsLayer = true
        ThemePalette.styleCardLayer(layer, active: isDownloaded)
        setupSubviews(isDownloaded: isDownloaded, isDownloading: isDownloading, anyBusy: anyBusy)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateLayer() {
        ThemePalette.styleCardLayer(layer, active: isDownloaded)
    }

    private func setupSubviews(isDownloaded: Bool, isDownloading: Bool, anyBusy: Bool) {
        thumbView.translatesAutoresizingMaskIntoConstraints = false
        thumbView.wantsLayer = true
        thumbView.layer?.contentsGravity = .resizeAspectFill
        thumbView.layer?.cornerRadius = 8
        thumbView.layer?.masksToBounds = true
        thumbView.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.75).cgColor

        previewBadge.translatesAutoresizingMaskIntoConstraints = false
        previewBadge.font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        previewBadge.textColor = .white
        previewBadge.wantsLayer = true
        previewBadge.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.62).cgColor
        previewBadge.layer?.cornerRadius = 5
        thumbView.addSubview(previewBadge)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.stringValue = item.title
        titleLabel.toolTip = item.title
        titleLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        subStateLabel.translatesAutoresizingMaskIntoConstraints = false
        subStateLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        subStateLabel.lineBreakMode = .byTruncatingTail
        subStateLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        if isDownloaded {
            subStateLabel.stringValue = "✓ 已下载"
            subStateLabel.textColor = .systemGreen
        } else {
            subStateLabel.stringValue = "Steam 431960"
            subStateLabel.textColor = .secondaryLabelColor
        }

        actionButton.translatesAutoresizingMaskIntoConstraints = false
        actionButton.bezelStyle = .rounded
        actionButton.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        actionButton.target = self
        actionButton.action = #selector(handleDownloadClick)
        if isDownloading {
            actionButton.title = "下载中..."
            actionButton.isEnabled = false
        } else if isDownloaded {
            actionButton.title = "已下载 · 切换"
            actionButton.isEnabled = !anyBusy
        } else {
            actionButton.title = "⬇ 下载并应用"
            actionButton.isEnabled = !anyBusy
        }

        addSubview(thumbView)
        addSubview(badgeLabel)
        addSubview(titleLabel)
        addSubview(subStateLabel)
        addSubview(actionButton)

        NSLayoutConstraint.activate([
            thumbView.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            thumbView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            thumbView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            thumbView.heightAnchor.constraint(equalToConstant: 104),

            previewBadge.trailingAnchor.constraint(equalTo: thumbView.trailingAnchor, constant: -6),
            previewBadge.bottomAnchor.constraint(equalTo: thumbView.bottomAnchor, constant: -6),
            previewBadge.heightAnchor.constraint(equalToConstant: 18),

            badgeLabel.topAnchor.constraint(equalTo: thumbView.bottomAnchor, constant: 8),
            badgeLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            badgeLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            badgeLabel.heightAnchor.constraint(equalToConstant: 18),

            titleLabel.topAnchor.constraint(equalTo: badgeLabel.bottomAnchor, constant: 6),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),

            actionButton.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 8),
            actionButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            actionButton.widthAnchor.constraint(equalToConstant: 102),
            actionButton.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -8),

            subStateLabel.centerYAnchor.constraint(equalTo: actionButton.centerYAnchor),
            subStateLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            subStateLabel.trailingAnchor.constraint(equalTo: actionButton.leadingAnchor, constant: -6),
        ])
    }

    func updateState(isDownloaded: Bool, isDownloading: Bool, anyBusy: Bool) {
        self.isDownloaded = isDownloaded
        ThemePalette.styleCardLayer(layer, active: isDownloaded)
        if isDownloaded {
            subStateLabel.stringValue = "✓ 已下载"
            subStateLabel.textColor = .systemGreen
        } else {
            subStateLabel.stringValue = "Steam 431960"
            subStateLabel.textColor = .secondaryLabelColor
        }
        if isDownloading {
            actionButton.title = "下载中..."
            actionButton.isEnabled = false
        } else if isDownloaded {
            actionButton.title = "已下载 · 切换"
            actionButton.isEnabled = !anyBusy
        } else {
            actionButton.title = "⬇ 下载并应用"
            actionButton.isEnabled = !anyBusy
        }
    }

    func setPreviewImage(_ image: NSImage?) {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        thumbView.layer?.contentsScale = scale
        if let image,
           let cgImg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            thumbView.layer?.contents = cgImg
        } else {
            thumbView.layer?.contents = nil
        }
    }

    func clearPreviewImage() {
        thumbView.layer?.contents = nil
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if !actionButton.frame.contains(point) {
            onPreviewClicked?(item)
        }
    }

    @objc private func handleDownloadClick() {
        onDownloadClicked?(item)
    }
}

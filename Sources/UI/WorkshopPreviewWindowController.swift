import AppKit
import Foundation
import ImageIO

final class WorkshopPreviewWindowController: NSWindowController, NSWindowDelegate {
    private let item: WorkshopCatalogItem
    private let localWallpaper: WallpaperItem?

    private let mediaContainer = NSView()
    private let imageView = NSImageView()
    private var videoView: VideoWallpaperView?
    private let badgeLabel = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let muteButton = NSButton(title: "🔇 静音", target: nil, action: nil)

    private let titleLabel = NSTextField(labelWithString: "")
    private let metaLabel = NSTextField(labelWithString: "")
    private let tagsLabel = NSTextField(labelWithString: "")
    private let descScrollView = NSScrollView()
    private let descTextView = NSTextView()

    private let openExternalBtn = NSButton(title: "在浏览器打开 Steam 页面", target: nil, action: nil)
    private let closeBtn = NSButton(title: "关闭", target: nil, action: nil)
    private let primaryActionBtn = NSButton(title: "⬇ 下载并应用", target: nil, action: nil)

    private var isMuted = true
    private var detailTask: URLSessionDataTask?
    private var previewTask: URLSessionDataTask?
    private var didClose = false

    var onPrimaryAction: ((WorkshopCatalogItem, WallpaperItem?) -> Void)?
    var onOpenExternal: ((WorkshopCatalogItem) -> Void)?
    var onClose: (() -> Void)?

    init(item: WorkshopCatalogItem, localWallpaper: WallpaperItem?) {
        self.item = item
        self.localWallpaper = localWallpaper

        let fixedSize = NSSize(width: 520, height: 440)
        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: fixedSize),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "壁纸预览 · \(item.title)"
        win.minSize = fixedSize
        win.maxSize = fixedSize
        win.isReleasedWhenClosed = false
        win.center()
        super.init(window: win)
        win.delegate = self
        setupUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        cleanupResources()
    }

    private func setupUI() {
        guard let root = window?.contentView else { return }
        root.wantsLayer = true

        mediaContainer.translatesAutoresizingMaskIntoConstraints = false
        mediaContainer.wantsLayer = true
        mediaContainer.layer?.backgroundColor = NSColor.black.cgColor
        mediaContainer.layer?.cornerRadius = 10
        mediaContainer.layer?.masksToBounds = true

        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeLabel.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        badgeLabel.textColor = .white
        badgeLabel.wantsLayer = true
        badgeLabel.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.65).cgColor
        badgeLabel.layer?.cornerRadius = 6

        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.style = .spinning
        spinner.controlSize = .regular
        spinner.isDisplayedWhenStopped = false

        muteButton.translatesAutoresizingMaskIntoConstraints = false
        muteButton.bezelStyle = .rounded
        muteButton.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        muteButton.target = self
        muteButton.action = #selector(handleToggleMute)
        muteButton.isHidden = true

        if let local = localWallpaper, let videoPath = local.videoPath, FileManager.default.fileExists(atPath: videoPath) {
            let vv = VideoWallpaperView(frame: .zero)
            vv.translatesAutoresizingMaskIntoConstraints = false
            vv.loadVideo(
                path: videoPath,
                bufferSeconds: 1.0,
                playback: PlaybackConfig(muted: true, volume: 0.7, rate: 1.0, fillMode: .aspectFit),
                paused: false
            )
            mediaContainer.addSubview(vv)
            NSLayoutConstraint.activate([
                vv.topAnchor.constraint(equalTo: mediaContainer.topAnchor),
                vv.leadingAnchor.constraint(equalTo: mediaContainer.leadingAnchor),
                vv.trailingAnchor.constraint(equalTo: mediaContainer.trailingAnchor),
                vv.bottomAnchor.constraint(equalTo: mediaContainer.bottomAnchor),
            ])
            videoView = vv
            setBadgeText("本地视频实时预览")
            muteButton.isHidden = false
        } else {
            imageView.translatesAutoresizingMaskIntoConstraints = false
            imageView.imageScaling = .scaleProportionallyUpOrDown
            imageView.animates = true
            imageView.alignment = .center
            imageView.setContentHuggingPriority(.defaultLow, for: .horizontal)
            imageView.setContentHuggingPriority(.defaultLow, for: .vertical)
            imageView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            imageView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
            mediaContainer.addSubview(imageView)
            NSLayoutConstraint.activate([
                imageView.topAnchor.constraint(equalTo: mediaContainer.topAnchor),
                imageView.leadingAnchor.constraint(equalTo: mediaContainer.leadingAnchor),
                imageView.trailingAnchor.constraint(equalTo: mediaContainer.trailingAnchor),
                imageView.bottomAnchor.constraint(equalTo: mediaContainer.bottomAnchor),
            ])
            setBadgeText("正在加载高清预览...")
            spinner.startAnimation(nil)
        }

        mediaContainer.addSubview(badgeLabel)
        mediaContainer.addSubview(spinner)
        mediaContainer.addSubview(muteButton)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.stringValue = item.title
        titleLabel.font = NSFont.systemFont(ofSize: 15, weight: .bold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        metaLabel.translatesAutoresizingMaskIntoConstraints = false
        if let local = localWallpaper {
            metaLabel.stringValue = "已下载 · \(local.resolutionText) · \(local.formattedSize) · 时长 \(local.formattedDuration)"
        } else {
            metaLabel.stringValue = "正在获取文件大小与订阅信息... · 工坊 ID #\(item.id)"
        }
        metaLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        metaLabel.textColor = .secondaryLabelColor
        metaLabel.lineBreakMode = .byTruncatingTail

        tagsLabel.translatesAutoresizingMaskIntoConstraints = false
        tagsLabel.stringValue = "分类：\(item.tagLabel)"
        tagsLabel.font = NSFont.systemFont(ofSize: 11.5)
        tagsLabel.textColor = .tertiaryLabelColor
        tagsLabel.lineBreakMode = .byTruncatingTail

        descTextView.isEditable = false
        descTextView.isSelectable = true
        descTextView.drawsBackground = false
        descTextView.font = NSFont.systemFont(ofSize: 12)
        descTextView.textColor = .secondaryLabelColor
        descTextView.string = ""
        descTextView.isVerticallyResizable = true
        descTextView.isHorizontallyResizable = false
        descTextView.autoresizingMask = [.width]

        descScrollView.translatesAutoresizingMaskIntoConstraints = false
        descScrollView.hasVerticalScroller = true
        descScrollView.drawsBackground = false
        descScrollView.borderType = .noBorder
        descScrollView.documentView = descTextView

        [openExternalBtn, closeBtn, primaryActionBtn].forEach {
            $0.bezelStyle = .rounded
            $0.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
            $0.translatesAutoresizingMaskIntoConstraints = false
            $0.target = self
        }
        openExternalBtn.action = #selector(handleOpenExternal)
        closeBtn.action = #selector(handleClose)
        closeBtn.keyEquivalent = "\u{1b}"
        primaryActionBtn.title = localWallpaper != nil ? "✓ 设为当前壁纸" : "⬇ 下载并应用"
        primaryActionBtn.keyEquivalent = "\r"
        primaryActionBtn.action = #selector(handlePrimaryAction)

        let buttonRow = NSStackView(views: [openExternalBtn, NSView(), closeBtn, primaryActionBtn])
        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.spacing = 10
        buttonRow.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(mediaContainer)
        root.addSubview(titleLabel)
        root.addSubview(metaLabel)
        root.addSubview(tagsLabel)
        root.addSubview(descScrollView)
        root.addSubview(buttonRow)

        NSLayoutConstraint.activate([
            mediaContainer.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            mediaContainer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            mediaContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            mediaContainer.heightAnchor.constraint(equalToConstant: 275),

            badgeLabel.topAnchor.constraint(equalTo: mediaContainer.topAnchor, constant: 8),
            badgeLabel.leadingAnchor.constraint(equalTo: mediaContainer.leadingAnchor, constant: 8),
            badgeLabel.heightAnchor.constraint(equalToConstant: 22),

            muteButton.bottomAnchor.constraint(equalTo: mediaContainer.bottomAnchor, constant: -8),
            muteButton.trailingAnchor.constraint(equalTo: mediaContainer.trailingAnchor, constant: -8),

            spinner.centerXAnchor.constraint(equalTo: mediaContainer.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: mediaContainer.centerYAnchor),

            titleLabel.topAnchor.constraint(equalTo: mediaContainer.bottomAnchor, constant: 10),
            titleLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            titleLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),

            metaLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 3),
            metaLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            metaLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),

            tagsLabel.topAnchor.constraint(equalTo: metaLabel.bottomAnchor, constant: 2),
            tagsLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            tagsLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),

            descScrollView.topAnchor.constraint(equalTo: tagsLabel.bottomAnchor, constant: 6),
            descScrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            descScrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            descScrollView.bottomAnchor.constraint(equalTo: buttonRow.topAnchor, constant: -10),

            buttonRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            buttonRow.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            buttonRow.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
        ])
    }

    func setThumbnailPlaceholder(_ image: NSImage?) {
        guard videoView == nil, imageView.image == nil, let image else { return }
        imageView.image = image
    }

    func setDetailTask(_ task: URLSessionDataTask?) {
        detailTask?.cancel()
        detailTask = task
    }

    func setPreviewTask(_ task: URLSessionDataTask?) {
        previewTask?.cancel()
        previewTask = task
    }

    func applyPreviewData(_ data: Data, isAnimatedGIF: Bool) {
        guard !didClose, videoView == nil else { return }
        spinner.stopAnimation(nil)
        let decoded: NSImage?
        if isAnimatedGIF {
            decoded = NSImage(data: data)
        } else {
            decoded = autoreleasepool {
                guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
                    return nil
                }
                let opts: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 1040,
                ]
                guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else {
                    return nil
                }
                return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }
        }
        if let img = decoded {
            imageView.animates = isAnimatedGIF
            imageView.image = img
            setBadgeText(isAnimatedGIF ? "动态 GIF 预览" : "高清封面预览（作者未上传动图，下载后可播放完整视频）")
        } else if imageView.image == nil {
            setBadgeText("预览图解码失败")
        }
    }

    func applyPreviewFailure() {
        guard !didClose, videoView == nil else { return }
        spinner.stopAnimation(nil)
        setBadgeText(imageView.image != nil ? "封面预览（高清原图加载超时）" : "预览图加载失败，可点击左下角前往 Steam 查看")
    }

    func applyDetail(_ detail: WorkshopItemDetail) {
        guard !didClose else { return }
        if !detail.title.isEmpty {
            titleLabel.stringValue = detail.title
            window?.title = "壁纸预览 · \(detail.title)"
        }
        var parts: [String] = []
        if detail.fileSizeBytes > 0 {
            parts.append("大小 \(detail.formattedFileSize)")
        }
        if let res = detail.resolutionTag {
            parts.append(res)
        }
        if detail.subscriptions > 0 {
            parts.append("订阅 \(formatCount(detail.subscriptions))")
        }
        if detail.favorited > 0 {
            parts.append("收藏 \(formatCount(detail.favorited))")
        }
        if let local = localWallpaper {
            parts.insert("已下载", at: 0)
            parts.append("时长 \(local.formattedDuration)")
        }
        metaLabel.stringValue = parts.isEmpty ? "工坊 ID #\(detail.id)" : parts.joined(separator: " · ")

        if !detail.tags.isEmpty {
            tagsLabel.stringValue = "标签：" + detail.tags.prefix(8).joined(separator: " / ")
        }
        if !detail.descriptionText.isEmpty {
            descTextView.string = detail.descriptionText
        } else {
            descTextView.string = "（作者未填写详细简介）"
        }
    }

    private func setBadgeText(_ text: String) {
        badgeLabel.stringValue = "  \(text)  "
    }

    private func formatCount(_ value: Int) -> String {
        if value >= 10_000 {
            return String(format: "%.1f万", Double(value) / 10_000.0)
        }
        return "\(value)"
    }

    private func cleanupResources() {
        detailTask?.cancel()
        detailTask = nil
        previewTask?.cancel()
        previewTask = nil
        videoView?.teardown()
        videoView?.removeFromSuperview()
        videoView = nil
        imageView.image = nil
        autoreleasepool {
            URLCache.shared.removeAllCachedResponses()
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard !didClose else { return }
        didClose = true
        cleanupResources()
        onClose?()
    }

    @objc private func handleToggleMute() {
        isMuted.toggle()
        muteButton.title = isMuted ? "🔇 静音" : "🔊 取消静音"
        videoView?.applyPlaybackConfig(PlaybackConfig(muted: isMuted, volume: 0.7, rate: 1.0, fillMode: .aspectFit))
    }

    @objc private func handleOpenExternal() {
        onOpenExternal?(item)
    }

    @objc private func handlePrimaryAction() {
        onPrimaryAction?(item, localWallpaper)
        close()
    }

    @objc private func handleClose() {
        close()
    }
}

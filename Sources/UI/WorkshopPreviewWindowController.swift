import AVFoundation
import AppKit
import Darwin
import Foundation
import ImageIO
import QuartzCore

final class WorkshopPreviewWindowController: NSWindowController, NSWindowDelegate {
    private var item: WorkshopCatalogItem?
    private var localWallpaper: WallpaperItem?

    private let mediaContainer = NSView()
    private let imageStageView = NSView()
    private var videoView: VideoWallpaperView?
    private let badgeLabel = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let muteButton = NSButton(title: "🔇 静音", target: nil, action: nil)

    private let titleLabel = NSTextField(labelWithString: "")
    private let metaLabel = NSTextField(labelWithString: "")
    private let tagsLabel = NSTextField(labelWithString: "")
    private let descScrollView = NSScrollView()
    private let descHost = FlippedContentView()
    private let descLabel = NSTextField(wrappingLabelWithString: "")

    private let openExternalBtn = NSButton(title: "在浏览器打开 Steam 页面", target: nil, action: nil)
    private let closeBtn = NSButton(title: "关闭", target: nil, action: nil)
    private let primaryActionBtn = NSButton(title: "⬇ 下载并应用", target: nil, action: nil)

    private var isMuted = true
    private var detailTask: URLSessionDataTask?
    private var previewTask: URLSessionDataTask?

    private var gifData: Data?
    private var gifSource: CGImageSource?
    private var gifFrameCount: Int = 0
    private var gifFrameIndex: Int = 0
    private var gifNeedsDownsample: Bool = false
    private var gifTimer: Timer?

    private var isPresenting = false
    private var presentationGeneration: UInt64 = 0
    private var hasAppliedFullPreview = false

    var onPrimaryAction: ((WorkshopCatalogItem, WallpaperItem?) -> Void)?
    var onOpenExternal: ((WorkshopCatalogItem) -> Void)?
    var onClose: (() -> Void)?

    init() {
        let fixedSize = NSSize(width: 520, height: 440)
        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: fixedSize),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "壁纸预览"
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
        resetMediaAndTasks(reclaimHeap: false)
    }

    private func setupUI() {
        guard let root = window?.contentView else { return }
        root.wantsLayer = true

        mediaContainer.translatesAutoresizingMaskIntoConstraints = false
        mediaContainer.wantsLayer = true
        mediaContainer.layer?.backgroundColor = NSColor.black.cgColor
        mediaContainer.layer?.cornerRadius = 10
        mediaContainer.layer?.masksToBounds = true

        imageStageView.translatesAutoresizingMaskIntoConstraints = false
        imageStageView.wantsLayer = true
        imageStageView.layer?.contentsGravity = .resizeAspect
        imageStageView.layer?.backgroundColor = NSColor.black.cgColor
        imageStageView.layer?.masksToBounds = true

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

        mediaContainer.addSubview(imageStageView)
        mediaContainer.addSubview(badgeLabel)
        mediaContainer.addSubview(spinner)
        mediaContainer.addSubview(muteButton)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = NSFont.systemFont(ofSize: 15, weight: .bold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        metaLabel.translatesAutoresizingMaskIntoConstraints = false
        metaLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        metaLabel.textColor = .secondaryLabelColor
        metaLabel.lineBreakMode = .byTruncatingTail

        tagsLabel.translatesAutoresizingMaskIntoConstraints = false
        tagsLabel.font = NSFont.systemFont(ofSize: 11.5)
        tagsLabel.textColor = .tertiaryLabelColor
        tagsLabel.lineBreakMode = .byTruncatingTail

        descHost.translatesAutoresizingMaskIntoConstraints = false
        descLabel.translatesAutoresizingMaskIntoConstraints = false
        descLabel.isEditable = false
        descLabel.isSelectable = true
        descLabel.font = NSFont.systemFont(ofSize: 12)
        descLabel.textColor = .secondaryLabelColor
        descLabel.stringValue = ""
        descLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        descHost.addSubview(descLabel)

        descScrollView.translatesAutoresizingMaskIntoConstraints = false
        descScrollView.hasVerticalScroller = true
        descScrollView.drawsBackground = false
        descScrollView.borderType = .noBorder
        descScrollView.documentView = descHost

        [openExternalBtn, closeBtn, primaryActionBtn].forEach {
            $0.bezelStyle = .rounded
            $0.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
            $0.translatesAutoresizingMaskIntoConstraints = false
            $0.target = self
        }
        openExternalBtn.action = #selector(handleOpenExternal)
        closeBtn.action = #selector(handleClose)
        closeBtn.keyEquivalent = "\u{1b}"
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

            imageStageView.topAnchor.constraint(equalTo: mediaContainer.topAnchor),
            imageStageView.leadingAnchor.constraint(equalTo: mediaContainer.leadingAnchor),
            imageStageView.trailingAnchor.constraint(equalTo: mediaContainer.trailingAnchor),
            imageStageView.bottomAnchor.constraint(equalTo: mediaContainer.bottomAnchor),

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

            descHost.topAnchor.constraint(equalTo: descScrollView.contentView.topAnchor),
            descHost.leadingAnchor.constraint(equalTo: descScrollView.contentView.leadingAnchor),
            descHost.widthAnchor.constraint(equalTo: descScrollView.contentView.widthAnchor),

            descLabel.topAnchor.constraint(equalTo: descHost.topAnchor, constant: 2),
            descLabel.leadingAnchor.constraint(equalTo: descHost.leadingAnchor, constant: 2),
            descLabel.trailingAnchor.constraint(equalTo: descHost.trailingAnchor, constant: -2),
            descLabel.bottomAnchor.constraint(equalTo: descHost.bottomAnchor, constant: -2),

            buttonRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            buttonRow.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            buttonRow.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
        ])
    }

    @discardableResult
    func present(item: WorkshopCatalogItem, localWallpaper: WallpaperItem?) -> UInt64 {
        resetMediaAndTasks(reclaimHeap: false)
        presentationGeneration &+= 1
        let gen = presentationGeneration
        isPresenting = true
        hasAppliedFullPreview = false
        self.item = item
        self.localWallpaper = localWallpaper

        window?.title = "壁纸预览 · \(item.title)"
        titleLabel.stringValue = item.title
        if let local = localWallpaper {
            metaLabel.stringValue = "已下载 · \(local.resolutionText) · \(local.formattedSize) · 时长 \(local.formattedDuration)"
        } else {
            metaLabel.stringValue = "正在获取文件大小与订阅信息... · 工坊 ID #\(item.id)"
        }
        tagsLabel.stringValue = "分类：\(item.tagLabel)"
        descLabel.stringValue = ""
        descScrollView.contentView.scroll(to: .zero)
        descScrollView.reflectScrolledClipView(descScrollView.contentView)
        primaryActionBtn.title = localWallpaper != nil ? "✓ 设为当前壁纸" : "⬇ 下载并应用"

        if let local = localWallpaper, let videoPath = local.videoPath, FileManager.default.fileExists(atPath: videoPath) {
            imageStageView.isHidden = true
            isMuted = true
            muteButton.title = "🔇 静音"
            muteButton.isHidden = false
            let vv = VideoWallpaperView(frame: .zero)
            vv.translatesAutoresizingMaskIntoConstraints = false
            vv.loadVideo(
                path: videoPath,
                bufferSeconds: 0.5,
                playback: PlaybackConfig(muted: true, volume: 0.7, rate: 1.0, fillMode: .aspectFit),
                paused: false
            )
            mediaContainer.addSubview(vv, positioned: .below, relativeTo: badgeLabel)
            NSLayoutConstraint.activate([
                vv.topAnchor.constraint(equalTo: mediaContainer.topAnchor),
                vv.leadingAnchor.constraint(equalTo: mediaContainer.leadingAnchor),
                vv.trailingAnchor.constraint(equalTo: mediaContainer.trailingAnchor),
                vv.bottomAnchor.constraint(equalTo: mediaContainer.bottomAnchor),
            ])
            videoView = vv
            setBadgeText("本地视频实时预览")
            spinner.stopAnimation(nil)
        } else {
            imageStageView.isHidden = false
            muteButton.isHidden = true
            setBadgeText("正在加载预览...")
            spinner.startAnimation(nil)
        }

        if window?.isVisible != true {
            window?.center()
        }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        return gen
    }

    func dismissAndCleanup() {
        if window?.isVisible == true {
            close()
        } else {
            presentationGeneration &+= 1
            isPresenting = false
            resetMediaAndTasks(reclaimHeap: true)
        }
    }

    func setThumbnailPlaceholder(_ image: NSImage?, generation: UInt64) {
        guard isPresenting,
              presentationGeneration == generation,
              videoView == nil,
              !hasAppliedFullPreview,
              let image,
              let cgImg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageStageView.layer?.contents = cgImg
        CATransaction.commit()
    }

    func setDetailTask(_ task: URLSessionDataTask?) {
        detailTask?.cancel()
        detailTask = task
    }

    func setPreviewTask(_ task: URLSessionDataTask?) {
        previewTask?.cancel()
        previewTask = task
    }

    func applyPreviewData(_ data: Data, isAnimatedGIF: Bool, generation: UInt64) {
        guard isPresenting, presentationGeneration == generation, videoView == nil else { return }
        spinner.stopAnimation(nil)
        hasAppliedFullPreview = true
        stopGIFPlayback()

        if isAnimatedGIF && data.count <= 8 * 1024 * 1024,
           let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) {
            let count = CGImageSourceGetCount(src)
            if count > 1 {
                var needsDownsample = false
                if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
                    let w = props[kCGImagePropertyPixelWidth] as? Int ?? 0
                    let h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
                    needsDownsample = max(w, h) > 640
                }
                gifData = data
                gifSource = src
                gifFrameCount = count
                gifFrameIndex = 0
                gifNeedsDownsample = needsDownsample
                renderCurrentGIFFrameAndScheduleNext(generation: generation)
                setBadgeText("动态 GIF 预览")
                return
            }
        }

        let decodedCG: CGImage? = autoreleasepool {
            guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
                return nil
            }
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCache: false,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 984,
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary)
        }
        if let cg = decodedCG {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            imageStageView.layer?.contents = cg
            CATransaction.commit()
            setBadgeText("高清封面预览（作者未上传动图，下载后可播放完整视频）")
        } else if imageStageView.layer?.contents == nil {
            setBadgeText("预览图解码失败")
        }
    }

    private func renderCurrentGIFFrameAndScheduleNext(generation: UInt64) {
        guard isPresenting,
              presentationGeneration == generation,
              let src = gifSource,
              gifFrameCount > 1 else {
            return
        }

        let index = gifFrameIndex
        var frameDelay: Double = 0.08
        autoreleasepool {
            let cgFrame: CGImage?
            if gifNeedsDownsample {
                let opts: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceShouldCache: false,
                    kCGImageSourceShouldCacheImmediately: false,
                    kCGImageSourceThumbnailMaxPixelSize: 640,
                ]
                cgFrame = CGImageSourceCreateThumbnailAtIndex(src, index, opts as CFDictionary)
            } else {
                let opts: [CFString: Any] = [
                    kCGImageSourceShouldCache: false,
                    kCGImageSourceShouldCacheImmediately: false,
                ]
                cgFrame = CGImageSourceCreateImageAtIndex(src, index, opts as CFDictionary)
            }

            if let cgFrame {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                imageStageView.layer?.contents = cgFrame
                CATransaction.commit()
            }

            if let props = CGImageSourceCopyPropertiesAtIndex(src, index, nil) as? [CFString: Any],
               let gifDict = props[kCGImagePropertyGIFDictionary] as? [CFString: Any] {
                let rawDelay = (gifDict[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
                    ?? (gifDict[kCGImagePropertyGIFDelayTime] as? Double)
                    ?? 0.08
                frameDelay = rawDelay <= 0.011 ? 0.08 : rawDelay
            }
        }

        let clampedDelay = max(0.05, min(1.0, frameDelay))
        gifFrameIndex = (index + 1) % gifFrameCount

        let timer = Timer(timeInterval: clampedDelay, repeats: false) { [weak self] _ in
            self?.renderCurrentGIFFrameAndScheduleNext(generation: generation)
        }
        gifTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func applyPreviewFailure(generation: UInt64) {
        guard isPresenting, presentationGeneration == generation, videoView == nil else { return }
        spinner.stopAnimation(nil)
        setBadgeText(imageStageView.layer?.contents != nil ? "封面预览（高清原图加载超时）" : "预览图加载失败，可点击左下角前往 Steam 查看")
    }

    func applyDetail(_ detail: WorkshopItemDetail, generation: UInt64) {
        guard isPresenting, presentationGeneration == generation else { return }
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
        descLabel.stringValue = detail.descriptionText.isEmpty ? "（作者未填写详细简介）" : detail.descriptionText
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

    private func stopGIFPlayback() {
        gifTimer?.invalidate()
        gifTimer = nil
        gifSource = nil
        gifData = nil
        gifFrameCount = 0
        gifFrameIndex = 0
        gifNeedsDownsample = false
    }

    private func resetMediaAndTasks(reclaimHeap: Bool) {
        detailTask?.cancel()
        detailTask = nil
        previewTask?.cancel()
        previewTask = nil
        spinner.stopAnimation(nil)
        stopGIFPlayback()

        if let vv = videoView {
            vv.teardown()
            (vv.layer as? AVPlayerLayer)?.contents = nil
            vv.removeFromSuperview()
            videoView = nil
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageStageView.layer?.removeAllAnimations()
        imageStageView.layer?.contents = nil
        CATransaction.commit()

        descLabel.stringValue = ""

        if reclaimHeap {
            CATransaction.flush()
            autoreleasepool {
                URLCache.shared.removeAllCachedResponses()
            }
            malloc_zone_pressure_relief(nil, 0)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                malloc_zone_pressure_relief(nil, 0)
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        presentationGeneration &+= 1
        isPresenting = false
        resetMediaAndTasks(reclaimHeap: true)
        onClose?()
    }

    @objc private func handleToggleMute() {
        isMuted.toggle()
        muteButton.title = isMuted ? "🔇 静音" : "🔊 取消静音"
        videoView?.applyPlaybackConfig(PlaybackConfig(muted: isMuted, volume: 0.7, rate: 1.0, fillMode: .aspectFit))
    }

    @objc private func handleOpenExternal() {
        guard let item else { return }
        onOpenExternal?(item)
    }

    @objc private func handlePrimaryAction() {
        guard let item else { return }
        onPrimaryAction?(item, localWallpaper)
        close()
    }

    @objc private func handleClose() {
        close()
    }
}

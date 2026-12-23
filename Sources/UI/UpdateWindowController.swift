import AppKit
import Foundation

final class UpdateWindowController: NSWindowController, NSWindowDelegate {
    private let titleLabel = NSTextField(labelWithString: "发现新版本")
    private let versionLabel = NSTextField(labelWithString: "")
    private let notesScrollView = NSScrollView()
    private let notesHost = FlippedContentView()
    private let notesLabel = NSTextField(wrappingLabelWithString: "")

    private let progressBar = NSProgressIndicator()
    private let statusLabel = NSTextField(labelWithString: "")

    private let openReleasesBtn = NSButton(title: "查看 GitHub", target: nil, action: nil)
    private let laterBtn = NSButton(title: "稍后再说", target: nil, action: nil)
    private let installBtn = NSButton(title: "立即下载并重启更新", target: nil, action: nil)

    private var release: AppReleaseInfo?
    private var isDownloading = false
    private var isInstalling = false

    var onInstallRequested: ((AppReleaseInfo) -> Void)?
    var onCancelDownload: (() -> Void)?
    var onOpenReleasePage: ((URL) -> Void)?

    init() {
        let fixedSize = NSSize(width: 470, height: 320)
        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: fixedSize),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "软件更新"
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

    private func setupUI() {
        guard let root = window?.contentView else { return }

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = NSFont.systemFont(ofSize: 16, weight: .bold)
        titleLabel.textColor = .labelColor

        versionLabel.translatesAutoresizingMaskIntoConstraints = false
        versionLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        versionLabel.textColor = .secondaryLabelColor
        versionLabel.lineBreakMode = .byTruncatingTail

        notesHost.translatesAutoresizingMaskIntoConstraints = false
        notesLabel.translatesAutoresizingMaskIntoConstraints = false
        notesLabel.isEditable = false
        notesLabel.isSelectable = true
        notesLabel.font = NSFont.systemFont(ofSize: 12)
        notesLabel.textColor = .labelColor
        notesLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        notesHost.addSubview(notesLabel)

        notesScrollView.translatesAutoresizingMaskIntoConstraints = false
        notesScrollView.hasVerticalScroller = true
        notesScrollView.drawsBackground = true
        notesScrollView.backgroundColor = NSColor.textBackgroundColor
        notesScrollView.borderType = .bezelBorder
        notesScrollView.documentView = notesHost

        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressBar.style = .bar
        progressBar.minValue = 0
        progressBar.maxValue = 100
        progressBar.doubleValue = 0
        progressBar.isHidden = true

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = NSFont.systemFont(ofSize: 11.5)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.isHidden = true

        [openReleasesBtn, laterBtn, installBtn].forEach {
            $0.bezelStyle = .rounded
            $0.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
            $0.translatesAutoresizingMaskIntoConstraints = false
            $0.target = self
        }
        openReleasesBtn.action = #selector(handleOpenReleases)
        laterBtn.action = #selector(handleLaterOrCancel)
        laterBtn.keyEquivalent = "\u{1b}"
        installBtn.keyEquivalent = "\r"
        installBtn.action = #selector(handleInstall)

        let btnRow = NSStackView(views: [openReleasesBtn, NSView(), laterBtn, installBtn])
        btnRow.orientation = .horizontal
        btnRow.alignment = .centerY
        btnRow.spacing = 10
        btnRow.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(titleLabel)
        root.addSubview(versionLabel)
        root.addSubview(notesScrollView)
        root.addSubview(progressBar)
        root.addSubview(statusLabel)
        root.addSubview(btnRow)

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            titleLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            titleLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),

            versionLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            versionLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            versionLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),

            notesScrollView.topAnchor.constraint(equalTo: versionLabel.bottomAnchor, constant: 12),
            notesScrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            notesScrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            notesScrollView.bottomAnchor.constraint(equalTo: progressBar.topAnchor, constant: -12),

            notesHost.topAnchor.constraint(equalTo: notesScrollView.contentView.topAnchor),
            notesHost.leadingAnchor.constraint(equalTo: notesScrollView.contentView.leadingAnchor),
            notesHost.widthAnchor.constraint(equalTo: notesScrollView.contentView.widthAnchor),

            notesLabel.topAnchor.constraint(equalTo: notesHost.topAnchor, constant: 8),
            notesLabel.leadingAnchor.constraint(equalTo: notesHost.leadingAnchor, constant: 10),
            notesLabel.trailingAnchor.constraint(equalTo: notesHost.trailingAnchor, constant: -10),
            notesLabel.bottomAnchor.constraint(equalTo: notesHost.bottomAnchor, constant: -8),

            progressBar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            progressBar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            progressBar.bottomAnchor.constraint(equalTo: statusLabel.topAnchor, constant: -6),

            statusLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            statusLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            statusLabel.bottomAnchor.constraint(equalTo: btnRow.topAnchor, constant: -12),

            btnRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            btnRow.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            btnRow.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
        ])
    }

    func present(release: AppReleaseInfo, currentVersion: String) {
        self.release = release
        isDownloading = false
        isInstalling = false

        titleLabel.stringValue = "发现新版本：\(release.tagName)"
        var meta = "当前 v\(currentVersion) → 最新 v\(release.version)"
        if release.asset.sizeBytes > 0 {
            meta += " · 约 \(release.asset.formattedSize)"
        }
        versionLabel.stringValue = meta
        notesLabel.stringValue = release.releaseNotes.isEmpty
            ? "点击「立即下载并重启更新」即可自动下载最新版本并完成替换（原壁纸库与配置完整保留）。"
            : release.releaseNotes
        notesScrollView.contentView.scroll(to: .zero)
        notesScrollView.reflectScrolledClipView(notesScrollView.contentView)

        progressBar.isHidden = true
        progressBar.stopAnimation(nil)
        progressBar.doubleValue = 0
        statusLabel.isHidden = true
        statusLabel.textColor = .secondaryLabelColor
        laterBtn.title = "稍后再说"
        laterBtn.isEnabled = true
        installBtn.title = "立即下载并重启更新"
        installBtn.isEnabled = true

        window?.center()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func setDownloading(progress: Double, statusText: String) {
        isDownloading = true
        isInstalling = false
        progressBar.isHidden = false
        statusLabel.isHidden = false
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.stringValue = statusText
        if progress >= 0 {
            progressBar.isIndeterminate = false
            progressBar.doubleValue = max(0, min(100, progress * 100.0))
        } else {
            progressBar.isIndeterminate = true
            progressBar.startAnimation(nil)
        }
        laterBtn.title = "取消下载"
        laterBtn.isEnabled = true
        installBtn.isEnabled = false
    }

    func setInstalling(statusText: String) {
        isDownloading = false
        isInstalling = true
        progressBar.isHidden = false
        progressBar.isIndeterminate = true
        progressBar.startAnimation(nil)
        statusLabel.isHidden = false
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.stringValue = statusText
        laterBtn.isEnabled = false
        installBtn.isEnabled = false
    }

    func setError(_ message: String) {
        isDownloading = false
        isInstalling = false
        progressBar.stopAnimation(nil)
        progressBar.isHidden = true
        statusLabel.isHidden = false
        statusLabel.textColor = .systemRed
        statusLabel.stringValue = message
        laterBtn.title = "关闭"
        laterBtn.isEnabled = true
        installBtn.title = "重试下载"
        installBtn.isEnabled = true
    }

    func windowWillClose(_ notification: Notification) {
        if isDownloading {
            isDownloading = false
            onCancelDownload?()
        }
    }

    @objc private func handleOpenReleases() {
        let url = release?.htmlURL ?? AppUpdateService.releasesPageURL
        onOpenReleasePage?(url)
    }

    @objc private func handleLaterOrCancel() {
        if isDownloading {
            isDownloading = false
            onCancelDownload?()
            progressBar.stopAnimation(nil)
            progressBar.isHidden = true
            statusLabel.isHidden = false
            statusLabel.textColor = .secondaryLabelColor
            statusLabel.stringValue = "已取消下载"
            laterBtn.title = "关闭"
            installBtn.title = "重新下载"
            installBtn.isEnabled = true
        } else {
            close()
        }
    }

    @objc private func handleInstall() {
        guard let release, !isDownloading, !isInstalling else { return }
        onInstallRequested?(release)
    }
}

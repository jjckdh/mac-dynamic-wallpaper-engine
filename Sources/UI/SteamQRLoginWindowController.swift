import AppKit
import Foundation

final class SteamQRLoginWindowController: NSWindowController, NSWindowDelegate {
    var onRetry: (() -> Void)?
    var onCancel: (() -> Void)?

    private let titleLabel = NSTextField(labelWithString: "使用 Steam 手机 App 扫码登录")
    private let subtitleLabel = NSTextField(
        wrappingLabelWithString: "一次扫码同时登录创意工坊分级浏览与壁纸下载，凭证仅保存在本机。"
    )
    private let qrCardView = NSView()
    private let qrImageView = NSImageView()
    private let spinner = NSProgressIndicator()
    private let statusLabel = NSTextField(wrappingLabelWithString: "正在准备 Steam 扫码组件...")
    private let retryBtn = NSButton(title: "刷新二维码", target: nil, action: nil)
    private let cancelBtn = NSButton(title: "取消", target: nil, action: nil)

    private var didFinishCleanly = false

    init() {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 470),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "Steam 扫码登录"
        win.isReleasedWhenClosed = false
        win.center()
        super.init(window: win)
        win.delegate = self
        setupUI(in: win)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI(in win: NSWindow) {
        let root = NSView(frame: win.contentLayoutRect)
        root.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = NSFont.systemFont(ofSize: 16, weight: .semibold)
        titleLabel.alignment = .center

        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.font = NSFont.systemFont(ofSize: 12)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.alignment = .center

        qrCardView.translatesAutoresizingMaskIntoConstraints = false
        qrCardView.wantsLayer = true
        qrCardView.layer?.backgroundColor = NSColor.white.cgColor
        qrCardView.layer?.cornerRadius = 14
        qrCardView.layer?.borderWidth = 1
        qrCardView.layer?.borderColor = NSColor.separatorColor.cgColor

        qrImageView.translatesAutoresizingMaskIntoConstraints = false
        qrImageView.imageScaling = .scaleProportionallyUpOrDown
        qrImageView.isHidden = true

        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.style = .spinning
        spinner.controlSize = .regular
        spinner.isDisplayedWhenStopped = false

        qrCardView.addSubview(qrImageView)
        qrCardView.addSubview(spinner)

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = NSFont.systemFont(ofSize: 12.5)
        statusLabel.textColor = .labelColor
        statusLabel.alignment = .center

        [retryBtn, cancelBtn].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            $0.bezelStyle = .rounded
            $0.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        }
        retryBtn.target = self
        retryBtn.action = #selector(handleRetryClick)
        cancelBtn.target = self
        cancelBtn.action = #selector(handleCancelClick)

        let btnStack = NSStackView(views: [retryBtn, cancelBtn])
        btnStack.orientation = .horizontal
        btnStack.alignment = .centerY
        btnStack.spacing = 12
        btnStack.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(titleLabel)
        root.addSubview(subtitleLabel)
        root.addSubview(qrCardView)
        root.addSubview(statusLabel)
        root.addSubview(btnStack)

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: 22),
            titleLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            titleLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),

            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 6),
            subtitleLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            subtitleLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),

            qrCardView.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 18),
            qrCardView.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            qrCardView.widthAnchor.constraint(equalToConstant: 260),
            qrCardView.heightAnchor.constraint(equalToConstant: 260),

            qrImageView.topAnchor.constraint(equalTo: qrCardView.topAnchor, constant: 12),
            qrImageView.leadingAnchor.constraint(equalTo: qrCardView.leadingAnchor, constant: 12),
            qrImageView.trailingAnchor.constraint(equalTo: qrCardView.trailingAnchor, constant: -12),
            qrImageView.bottomAnchor.constraint(equalTo: qrCardView.bottomAnchor, constant: -12),

            spinner.centerXAnchor.constraint(equalTo: qrCardView.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: qrCardView.centerYAnchor),

            statusLabel.topAnchor.constraint(equalTo: qrCardView.bottomAnchor, constant: 14),
            statusLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            statusLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),

            btnStack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18),
            btnStack.centerXAnchor.constraint(equalTo: root.centerXAnchor),
        ])

        win.contentView = root
        setLoading("正在准备 Steam 扫码组件...")
    }

    func setLoading(_ message: String) {
        statusLabel.textColor = .labelColor
        statusLabel.stringValue = message
        qrImageView.isHidden = true
        qrImageView.image = nil
        spinner.startAnimation(nil)
        retryBtn.isEnabled = false
    }

    func displayQRCode(_ image: NSImage, status: String) {
        statusLabel.textColor = .labelColor
        statusLabel.stringValue = status
        spinner.stopAnimation(nil)
        qrImageView.image = image
        qrImageView.isHidden = false
        retryBtn.isEnabled = true
    }

    func showError(_ message: String) {
        spinner.stopAnimation(nil)
        qrImageView.isHidden = true
        statusLabel.textColor = .systemRed
        statusLabel.stringValue = message
        retryBtn.isEnabled = true
    }

    func markCompletedAndClose() {
        didFinishCleanly = true
        spinner.stopAnimation(nil)
        close()
    }

    @objc private func handleRetryClick() {
        onRetry?()
    }

    @objc private func handleCancelClick() {
        close()
    }

    func windowWillClose(_ notification: Notification) {
        spinner.stopAnimation(nil)
        if !didFinishCleanly {
            onCancel?()
        }
    }
}

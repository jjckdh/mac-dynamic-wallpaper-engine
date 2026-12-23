import AppKit

final class StatusBarController {
    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private let titleInfoItem = NSMenuItem(title: "正在初始化引擎...", action: nil, keyEquivalent: "")
    private let metricsItem = NSMenuItem(title: "内存: -- MB | 帧率: --", action: nil, keyEquivalent: "")
    private let pauseItem = NSMenuItem(title: "暂停桌面渲染", action: #selector(handleTogglePause), keyEquivalent: "p")
    private let nextItem = NSMenuItem(title: "切换下一张壁纸", action: #selector(handleNextWallpaper), keyEquivalent: "n")
    private let openSystemSaverItem = NSMenuItem(title: "打开系统屏保设置", action: #selector(handleOpenSystemSaverSettings), keyEquivalent: "s")
    private let syncLockItem = NSMenuItem(title: "同步当前画面到系统锁屏", action: #selector(handleSyncLockScreen), keyEquivalent: "l")
    private let ecoItem = NSMenuItem(title: "开启极致省电 (15 FPS / 0.5x)", action: #selector(handleToggleEco), keyEquivalent: "e")
    private let openItem = NSMenuItem(title: "打开主控制窗口", action: #selector(handleOpenWindow), keyEquivalent: "o")
    private let updateItem = NSMenuItem(title: "检查软件更新...", action: #selector(handleCheckUpdate), keyEquivalent: "u")
    private let quitItem = NSMenuItem(title: "退出动态壁纸引擎", action: #selector(handleQuit), keyEquivalent: "q")

    var onTogglePause: (() -> Void)?
    var onNextWallpaper: (() -> Void)?
    var onOpenSystemSaverSettings: (() -> Void)?
    var onSyncLockScreenNow: (() -> Void)?
    var onToggleEcoMode: (() -> Void)?
    var onOpenControlWindow: (() -> Void)?
    var onCheckForUpdates: (() -> Void)?
    var onQuit: (() -> Void)?

    init() {
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        configureStatusButton()
        configureMenu()
    }

    private func configureStatusButton() {
        guard let btn = statusItem.button else { return }
        if let symbol = NSImage(systemSymbolName: "sparkles.tv", accessibilityDescription: "动态壁纸引擎") {
            symbol.isTemplate = true
            btn.image = symbol
        } else {
            btn.title = "壁纸"
        }
        btn.toolTip = "Mac动态壁纸引擎"
    }

    private func configureMenu() {
        titleInfoItem.isEnabled = false
        metricsItem.isEnabled = false

        [pauseItem, nextItem, openSystemSaverItem, syncLockItem, ecoItem, openItem, updateItem, quitItem].forEach {
            $0.target = self
        }

        menu.addItem(titleInfoItem)
        menu.addItem(metricsItem)
        menu.addItem(.separator())
        menu.addItem(pauseItem)
        menu.addItem(nextItem)
        menu.addItem(openSystemSaverItem)
        menu.addItem(syncLockItem)
        menu.addItem(ecoItem)
        menu.addItem(.separator())
        menu.addItem(openItem)
        menu.addItem(updateItem)
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    func updateTelemetry(_ snap: TelemetrySnapshot, manualPaused: Bool, ecoActive: Bool) {
        titleInfoItem.title = "当前壁纸：\(snap.activeWallpaperTitle)"
        metricsItem.title = String(
            format: "物理内存: %.1f MB · CPU: %.1f%% · %d FPS",
            snap.memoryMB,
            snap.cpuPercent,
            snap.effectiveFPS
        )
        pauseItem.title = manualPaused ? "恢复桌面渲染" : "暂停桌面渲染"
        ecoItem.state = ecoActive ? .on : .off
    }

    @objc private func handleTogglePause() {
        onTogglePause?()
    }

    @objc private func handleNextWallpaper() {
        onNextWallpaper?()
    }

    @objc private func handleOpenSystemSaverSettings() {
        onOpenSystemSaverSettings?()
    }

    @objc private func handleSyncLockScreen() {
        onSyncLockScreenNow?()
    }

    @objc private func handleToggleEco() {
        onToggleEcoMode?()
    }

    func updateAvailableBadge(latestVersion: String?) {
        if let latest = latestVersion, !latest.isEmpty {
            updateItem.title = "↑ 发现新版本 v\(latest)（点击更新）"
        } else {
            updateItem.title = "检查软件更新..."
        }
    }

    @objc private func handleCheckUpdate() {
        onCheckForUpdates?()
    }

    @objc private func handleOpenWindow() {
        onOpenControlWindow?()
    }

    @objc private func handleQuit() {
        onQuit?()
    }
}

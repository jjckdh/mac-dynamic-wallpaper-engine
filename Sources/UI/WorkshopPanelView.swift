import AppKit
import Foundation

final class WorkshopPanelView: NSView {
    private let hintLabel = ThemePalette.makeSubtitle("直接读取 Steam 创意工坊（431960）公开列表渲染为原生商店卡片，登录 Steam 账号后点一下即可下载并应用为桌面壁纸。")

    private let searchField = NSSearchField()
    private let sortPopup = NSPopUpButton()
    private let categoryPopup = NSPopUpButton()
    private let loginBtn = NSButton(title: "Steam 登录", target: nil, action: nil)
    private let toolsPopup = NSPopUpButton(frame: .zero, pullsDown: true)

    private let everyoneCheck = NSButton(checkboxWithTitle: "大众级", target: nil, action: nil)
    private let questionableCheck = NSButton(checkboxWithTitle: "家长指导级", target: nil, action: nil)
    private let matureCheck = NSButton(checkboxWithTitle: "成人级", target: nil, action: nil)

    private let scrollView = NSScrollView()
    private let gridHost = FlippedContentView()
    private let emptyHintLabel = NSTextField(labelWithString: "")

    private let prevPageBtn = NSButton(title: "◀ 上一页", target: nil, action: nil)
    private let pageLabel = NSTextField(labelWithString: "第 1 页")
    private let nextPageBtn = NSButton(title: "下一页 ▶", target: nil, action: nil)

    private let statusSpinner = NSProgressIndicator()
    private let statusLabel = ThemePalette.makeSubtitle("切入本页自动拉取工坊视频壁纸列表；也可在右上角工具菜单按工坊 ID 直接下载。")
    private let downloadProgressBar = NSProgressIndicator()
    private let downloadProgressLabel = NSTextField(labelWithString: "0%")
    private let stopBtn = NSButton(title: "停止", target: nil, action: nil)
    private let toggleLogBtn = NSButton(title: "展开日志", target: nil, action: nil)

    private let logScrollView = NSScrollView()
    private let logTextView = NSTextView()
    private var logHeightConstraint: NSLayoutConstraint?

    private var catalogItems: [WorkshopCatalogItem] = []
    private var downloadedIDs: Set<String> = []
    private var downloadedTitles: Set<String> = []
    private var downloadingItemID: String?
    private var currentPage: Int = 1
    private var isBusy = false
    private var isLogExpanded = false
    private var hasLoadedInitialCatalog = false

    private var savedUsername: String = ""
    private var steamCmdReady: Bool = false
    private var hasCachedLogin: Bool = false

    var onQueryCatalog: ((String, WorkshopSortOption, WorkshopCategoryTag, WorkshopAgeRatingFilter, Int) -> Void)?
    var onAgeFilterChanged: ((WorkshopAgeRatingFilter) -> Void)?
    var onOpenQRLogin: (() -> Void)?
    var onManageSteamAccount: (() -> Void)?
    var onReinstallDownloader: (() -> Void)?
    var onRequestPreviewImage: ((String, @escaping (NSImage?) -> Void) -> Void)?
    var onPreviewWorkshopItem: ((WorkshopCatalogItem) -> Void)?
    var onDownloadWorkshopItems: (([WorkshopCatalogItem]) -> Void)?
    var onDownloadRawWorkshopIDs: (([String]) -> Void)?
    var onLoginSteamAccount: ((String, String, String, [String]) -> Void)?
    var onInstallSteamCmd: (() -> Void)?
    var onPickCustomSteamCmd: ((URL) -> Void)?
    var onCancelDownload: (() -> Void)?
    var onScanLocal431960: (() -> Void)?
    var onChooseWorkshopFolders: (([URL]) -> Void)?
    var onOpenExternalWorkshop: (() -> Void)?
    var onOpenDownloadsFolder: (() -> Void)?
    var onChooseDownloadsFolder: ((URL) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setupUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func setupUI() {
        let title = ThemePalette.makeSectionTitle("Steam 创意工坊壁纸商店（AppID 431960）")
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hintLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.placeholderString = "搜索工坊壁纸或输 ID 回车"
        searchField.font = NSFont.systemFont(ofSize: 12)
        searchField.target = self
        searchField.action = #selector(handleSearchSubmit)
        searchField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 96).isActive = true

        sortPopup.translatesAutoresizingMaskIntoConstraints = false
        sortPopup.font = NSFont.systemFont(ofSize: 12)
        for opt in WorkshopSortOption.allCases {
            sortPopup.addItem(withTitle: opt.displayLabel)
            sortPopup.lastItem?.representedObject = opt.rawValue
        }
        sortPopup.target = self
        sortPopup.action = #selector(handleFilterChanged)
        sortPopup.setContentHuggingPriority(.required, for: .horizontal)

        categoryPopup.translatesAutoresizingMaskIntoConstraints = false
        categoryPopup.font = NSFont.systemFont(ofSize: 12)
        for cat in WorkshopCategoryTag.allCases {
            categoryPopup.addItem(withTitle: cat.displayLabel)
            categoryPopup.lastItem?.representedObject = cat.rawValue
        }
        categoryPopup.target = self
        categoryPopup.action = #selector(handleFilterChanged)
        categoryPopup.setContentHuggingPriority(.required, for: .horizontal)

        [loginBtn, prevPageBtn, nextPageBtn, stopBtn, toggleLogBtn].forEach {
            $0.bezelStyle = .rounded
            $0.font = NSFont.systemFont(ofSize: 12, weight: .medium)
            $0.translatesAutoresizingMaskIntoConstraints = false
            $0.setContentHuggingPriority(.required, for: .horizontal)
        }
        loginBtn.target = self
        loginBtn.action = #selector(handleOpenLoginSheet)

        toolsPopup.translatesAutoresizingMaskIntoConstraints = false
        toolsPopup.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        toolsPopup.setContentHuggingPriority(.required, for: .horizontal)
        toolsPopup.addItem(withTitle: "工具/导入")
        let menuSpecs: [(String, Selector, Bool)] = [
            ("打开壁纸下载目录", #selector(handleOpenDownloadsFolder), false),
            ("更改壁纸下载目录...", #selector(handleChooseDownloadsFolder), false),
            ("刷新当前页", #selector(handleRefreshCurrentPage), true),
            ("按工坊链接 / ID 下载...", #selector(handleOpenDirectIDSheet), false),
            ("扫描本地 431960 目录", #selector(handleScanLocal431960), true),
            ("选择工坊文件夹导入...", #selector(handleChooseFolders), false),
            ("重装 Steam 下载组件 (DepotDownloader)", #selector(handleReinstallDownloader), true),
            ("在外部浏览器打开创意工坊", #selector(handleOpenExternal), true),
        ]
        for (label, sel, addSep) in menuSpecs {
            if addSep {
                toolsPopup.menu?.addItem(.separator())
            }
            let item = NSMenuItem(title: label, action: sel, keyEquivalent: "")
            item.target = self
            toolsPopup.menu?.addItem(item)
        }

        let toolbarStack = NSStackView(views: [searchField, sortPopup, categoryPopup, loginBtn, toolsPopup])
        toolbarStack.orientation = .horizontal
        toolbarStack.alignment = .centerY
        toolbarStack.spacing = 6
        toolbarStack.translatesAutoresizingMaskIntoConstraints = false

        let ageLabel = NSTextField(labelWithString: "年龄分级:")
        ageLabel.font = NSFont.systemFont(ofSize: 12)
        ageLabel.textColor = .secondaryLabelColor
        ageLabel.translatesAutoresizingMaskIntoConstraints = false
        ageLabel.setContentHuggingPriority(.required, for: .horizontal)

        [everyoneCheck, questionableCheck, matureCheck].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            $0.font = NSFont.systemFont(ofSize: 12)
            $0.target = self
            $0.action = #selector(handleAgeCheckboxChanged)
            $0.setContentHuggingPriority(.required, for: .horizontal)
        }
        everyoneCheck.state = .on
        questionableCheck.state = .off
        matureCheck.state = .off

        let ageSpacer = NSView()
        ageSpacer.translatesAutoresizingMaskIntoConstraints = false
        ageSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        ageSpacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let ageFilterStack = NSStackView(views: [
            ageLabel, everyoneCheck, questionableCheck, matureCheck, ageSpacer,
        ])
        ageFilterStack.orientation = .horizontal
        ageFilterStack.alignment = .centerY
        ageFilterStack.spacing = 10
        ageFilterStack.translatesAutoresizingMaskIntoConstraints = false

        gridHost.translatesAutoresizingMaskIntoConstraints = true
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

        emptyHintLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyHintLabel.font = NSFont.systemFont(ofSize: 13)
        emptyHintLabel.textColor = .secondaryLabelColor
        emptyHintLabel.alignment = .center
        emptyHintLabel.isHidden = true

        prevPageBtn.target = self
        prevPageBtn.action = #selector(handlePrevPage)
        prevPageBtn.isEnabled = false

        pageLabel.translatesAutoresizingMaskIntoConstraints = false
        pageLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        pageLabel.textColor = .secondaryLabelColor
        pageLabel.setContentHuggingPriority(.required, for: .horizontal)

        nextPageBtn.target = self
        nextPageBtn.action = #selector(handleNextPage)

        statusSpinner.translatesAutoresizingMaskIntoConstraints = false
        statusSpinner.style = .spinning
        statusSpinner.controlSize = .small
        statusSpinner.isDisplayedWhenStopped = false

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = NSFont.systemFont(ofSize: 12)
        statusLabel.maximumNumberOfLines = 1
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        downloadProgressBar.translatesAutoresizingMaskIntoConstraints = false
        downloadProgressBar.style = .bar
        downloadProgressBar.isIndeterminate = false
        downloadProgressBar.minValue = 0
        downloadProgressBar.maxValue = 100
        downloadProgressBar.doubleValue = 0
        downloadProgressBar.controlSize = .small
        downloadProgressBar.isHidden = true
        downloadProgressBar.setAccessibilityLabel("下载进度")
        downloadProgressBar.widthAnchor.constraint(equalToConstant: 150).isActive = true
        downloadProgressBar.setContentHuggingPriority(.required, for: .horizontal)
        downloadProgressBar.setContentCompressionResistancePriority(.required, for: .horizontal)

        downloadProgressLabel.translatesAutoresizingMaskIntoConstraints = false
        downloadProgressLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        downloadProgressLabel.textColor = .secondaryLabelColor
        downloadProgressLabel.isHidden = true
        downloadProgressLabel.setContentHuggingPriority(.required, for: .horizontal)
        downloadProgressLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        stopBtn.target = self
        stopBtn.action = #selector(handleStopClick)
        stopBtn.isHidden = true

        toggleLogBtn.target = self
        toggleLogBtn.action = #selector(handleToggleLog)

        let bottomBarStack = NSStackView(views: [
            prevPageBtn, pageLabel, nextPageBtn,
            statusSpinner, statusLabel,
            downloadProgressBar, downloadProgressLabel,
            stopBtn, toggleLogBtn,
        ])
        bottomBarStack.orientation = .horizontal
        bottomBarStack.alignment = .centerY
        bottomBarStack.spacing = 8
        bottomBarStack.translatesAutoresizingMaskIntoConstraints = false

        logTextView.isEditable = false
        logTextView.isSelectable = true
        logTextView.drawsBackground = false
        logTextView.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        logTextView.textColor = .labelColor
        logTextView.isVerticallyResizable = true
        logTextView.isHorizontallyResizable = false
        logTextView.autoresizingMask = [.width]

        logScrollView.translatesAutoresizingMaskIntoConstraints = false
        logScrollView.hasVerticalScroller = true
        logScrollView.drawsBackground = true
        logScrollView.backgroundColor = NSColor.textBackgroundColor
        logScrollView.borderType = .bezelBorder
        logScrollView.documentView = logTextView
        logScrollView.isHidden = true
        let logH = logScrollView.heightAnchor.constraint(equalToConstant: 0)
        logHeightConstraint = logH

        addSubview(title)
        addSubview(hintLabel)
        addSubview(toolbarStack)
        addSubview(ageFilterStack)
        addSubview(scrollView)
        addSubview(emptyHintLabel)
        addSubview(bottomBarStack)
        addSubview(logScrollView)

        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            title.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -20),

            hintLabel.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
            hintLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            hintLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),

            toolbarStack.topAnchor.constraint(equalTo: hintLabel.bottomAnchor, constant: 12),
            toolbarStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            toolbarStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),

            ageFilterStack.topAnchor.constraint(equalTo: toolbarStack.bottomAnchor, constant: 8),
            ageFilterStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            ageFilterStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),

            scrollView.topAnchor.constraint(equalTo: ageFilterStack.bottomAnchor, constant: 10),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            scrollView.bottomAnchor.constraint(equalTo: bottomBarStack.topAnchor, constant: -10),

            emptyHintLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyHintLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            emptyHintLabel.leadingAnchor.constraint(greaterThanOrEqualTo: scrollView.leadingAnchor, constant: 24),
            emptyHintLabel.trailingAnchor.constraint(lessThanOrEqualTo: scrollView.trailingAnchor, constant: -24),

            bottomBarStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            bottomBarStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            bottomBarStack.bottomAnchor.constraint(equalTo: logScrollView.topAnchor, constant: -6),

            logScrollView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            logScrollView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            logScrollView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
            logH,
        ])
    }

    func loadInitialCatalogIfNeeded() {
        guard !hasLoadedInitialCatalog else { return }
        hasLoadedInitialCatalog = true
        triggerCurrentQuery()
    }

    func updateAccountStatus(username: String, steamCmdReady: Bool, hasCachedLogin: Bool = false) {
        self.savedUsername = username
        self.steamCmdReady = steamCmdReady
        self.hasCachedLogin = hasCachedLogin
        let clean = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty {
            loginBtn.title = "Steam 登录"
        } else {
            let short = clean.count > 9 ? String(clean.prefix(8)) + "…" : clean
            loginBtn.title = hasCachedLogin ? "已登录: \(short)" : "待验证: \(short)"
        }
    }

    func updateAgeFilter(_ filter: WorkshopAgeRatingFilter) {
        let normalized = filter.normalized
        everyoneCheck.state = normalized.showEveryone ? .on : .off
        questionableCheck.state = normalized.showQuestionable ? .on : .off
        matureCheck.state = normalized.showMature ? .on : .off
    }

    func refreshCurrentQuery() {
        triggerCurrentQuery()
    }

    func updateDownloadDirectoryDisplay(_ url: URL) {
        let dirName = url.lastPathComponent
        let parentName = url.deletingLastPathComponent().lastPathComponent
        let compactPath = parentName.isEmpty ? dirName : ".../\(parentName)/\(dirName)"
        hintLabel.stringValue = "点击任意卡片封面可预览动图/详情；工坊视频保存至：\(compactPath)（可在「工具/导入」中打开或更改）。"
    }

    func updateCatalog(
        _ items: [WorkshopCatalogItem],
        downloadedIDs: Set<String>,
        downloadedTitles: Set<String>,
        emptyMessage: String? = nil
    ) {
        hasLoadedInitialCatalog = true
        self.catalogItems = items
        self.downloadedIDs = downloadedIDs
        self.downloadedTitles = downloadedTitles
        if items.isEmpty {
            emptyHintLabel.stringValue = emptyMessage ?? "未搜索到匹配的创意工坊视频壁纸，可尝试更换关键词或筛选条件。"
            emptyHintLabel.isHidden = false
        } else {
            emptyHintLabel.isHidden = true
        }
        let existingIDs = gridHost.subviews.compactMap { ($0 as? WorkshopCardView)?.item.id }
        if existingIDs == items.map(\.id) {
            updateExistingCardStates()
        } else {
            rebuildGrid()
        }
    }

    func setStatus(_ text: String, busy: Bool, downloadingItemID: String? = nil) {
        self.isBusy = busy
        self.downloadingItemID = busy ? downloadingItemID : nil
        statusLabel.stringValue = text
        let showsDownloadProgress = busy && downloadingItemID != nil
        downloadProgressBar.isHidden = !showsDownloadProgress
        downloadProgressLabel.isHidden = !showsDownloadProgress
        if showsDownloadProgress {
            downloadProgressBar.isIndeterminate = true
            downloadProgressBar.doubleValue = 0
            downloadProgressBar.startAnimation(nil)
            downloadProgressLabel.stringValue = "连接中"
        } else {
            downloadProgressBar.stopAnimation(nil)
            downloadProgressBar.isIndeterminate = false
        }
        stopBtn.isHidden = !busy
        if busy {
            statusSpinner.startAnimation(nil)
        } else {
            statusSpinner.stopAnimation(nil)
        }
        updateExistingCardStates()
    }

    func updateDownloadStage(statusText: String, badgeText: String) {
        statusLabel.stringValue = statusText
        if downloadProgressBar.isIndeterminate {
            downloadProgressLabel.stringValue = badgeText
        }
    }

    func updateDownloadProgress(percent: Double, statusText: String? = nil) {
        let clamped = max(0, min(100, percent))
        if downloadProgressBar.isIndeterminate {
            downloadProgressBar.stopAnimation(nil)
            downloadProgressBar.isIndeterminate = false
        }
        downloadProgressBar.doubleValue = clamped
        downloadProgressLabel.stringValue = String(format: "%.0f%%", clamped)
        if let statusText {
            statusLabel.stringValue = statusText
        }
    }

    func setLogExpanded(_ expanded: Bool) {
        isLogExpanded = expanded
        logScrollView.isHidden = !expanded
        logHeightConstraint?.constant = expanded ? 108 : 0
        toggleLogBtn.title = expanded ? "收起日志" : "展开日志"
    }

    func appendLog(_ line: String) {
        let current = logTextView.string
        logTextView.string = current.isEmpty ? line : (current + "\n" + line)
        logTextView.scrollToEndOfDocument(nil)
    }

    func presentSteamLoginSheet(pendingItemIDs: [String] = []) {
        let alert = NSAlert()
        alert.messageText = pendingItemIDs.isEmpty ? "登录并缓存 Steam 账号" : "需要先登录 Steam 账号再下载壁纸"
        if hasCachedLogin && pendingItemIDs.isEmpty && !savedUsername.isEmpty {
            alert.informativeText = "当前账号「\(savedUsername)」已缓存本地登录凭证，日常下载无需重复输入密码；仅需切换账号或凭证过期时重新验证。密码绝不写盘保存。"
        } else {
            alert.informativeText = steamCmdReady
                ? "官方 SteamCMD 已就绪。登录后密码仅由 Valve 官方进程验证并缓存本地凭证，绝不写盘保存。"
                : "登录后软件将自动下载 Valve 官方 SteamCMD 组件并缓存凭证，密码绝不写盘保存。"
        }
        alert.addButton(withTitle: pendingItemIDs.isEmpty ? "登录并缓存凭证" : "登录并立即下载")
        alert.addButton(withTitle: "取消")

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 96))
        let userLabel = NSTextField(labelWithString: "Steam 账号:")
        userLabel.frame = NSRect(x: 0, y: 68, width: 82, height: 20)
        let userField = NSTextField(frame: NSRect(x: 86, y: 66, width: 254, height: 24))
        userField.placeholderString = "输入已购正版壁纸引擎的用户名"
        userField.stringValue = savedUsername

        let passLabel = NSTextField(labelWithString: "Steam 密码:")
        passLabel.frame = NSRect(x: 0, y: 36, width: 82, height: 20)
        let passField = NSSecureTextField(frame: NSRect(x: 86, y: 34, width: 254, height: 24))
        passField.placeholderString = "首次登录填写，留空复用已缓存凭证"

        let guardLabel = NSTextField(labelWithString: "令牌码(选填):")
        guardLabel.frame = NSRect(x: 0, y: 4, width: 82, height: 20)
        let guardField = NSTextField(frame: NSRect(x: 86, y: 2, width: 254, height: 24))
        guardField.placeholderString = "手机 App 确认留空，邮箱/令牌码填此"

        [userLabel, userField, passLabel, passField, guardLabel, guardField].forEach {
            container.addSubview($0)
        }
        alert.accessoryView = container

        let handleChoice: (NSApplication.ModalResponse) -> Void = { [weak self] resp in
            guard resp == .alertFirstButtonReturn else { return }
            self?.onLoginSteamAccount?(
                userField.stringValue,
                passField.stringValue,
                guardField.stringValue,
                pendingItemIDs
            )
        }
        if let win = window {
            alert.beginSheetModal(for: win, completionHandler: handleChoice)
        } else {
            handleChoice(alert.runModal())
        }
    }

    func presentDirectIDDownloadSheet() {
        let alert = NSAlert()
        alert.messageText = "按 Steam 创意工坊链接 / 物品 ID 下载"
        alert.informativeText = "粘贴创意工坊详情页网址（含 ?id=...）或纯数字 ID，支持一次粘贴多个。"
        alert.addButton(withTitle: "立即下载并应用")
        alert.addButton(withTitle: "取消")

        let inputField = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 26))
        inputField.placeholderString = "https://steamcommunity.com/sharedfiles/filedetails/?id=..."
        alert.accessoryView = inputField

        let handleChoice: (NSApplication.ModalResponse) -> Void = { [weak self] resp in
            guard resp == .alertFirstButtonReturn else { return }
            let ids = SteamWorkshopService.extractWorkshopIDs(from: inputField.stringValue)
            if !ids.isEmpty {
                self?.onDownloadRawWorkshopIDs?(ids)
            }
        }
        if let win = window {
            alert.beginSheetModal(for: win, completionHandler: handleChoice)
        } else {
            handleChoice(alert.runModal())
        }
    }

    private func selectedSort() -> WorkshopSortOption {
        if let raw = sortPopup.selectedItem?.representedObject as? String,
           let opt = WorkshopSortOption(rawValue: raw) {
            return opt
        }
        return .trend
    }

    private func selectedCategory() -> WorkshopCategoryTag {
        if let raw = categoryPopup.selectedItem?.representedObject as? String,
           let cat = WorkshopCategoryTag(rawValue: raw) {
            return cat
        }
        return .allVideo
    }

    private func currentAgeFilter() -> WorkshopAgeRatingFilter {
        WorkshopAgeRatingFilter(
            showEveryone: everyoneCheck.state == .on,
            showQuestionable: questionableCheck.state == .on,
            showMature: matureCheck.state == .on
        ).normalized
    }

    private func triggerCurrentQuery() {
        pageLabel.stringValue = "第 \(currentPage) 页"
        prevPageBtn.isEnabled = currentPage > 1
        onQueryCatalog?(searchField.stringValue, selectedSort(), selectedCategory(), currentAgeFilter(), currentPage)
    }

    private func updateExistingCardStates() {
        for case let card as WorkshopCardView in gridHost.subviews {
            let downloaded = downloadedIDs.contains(card.item.id) || downloadedTitles.contains(card.item.title)
            let isThisDownloading = (downloadingItemID == card.item.id)
            card.updateState(
                isDownloaded: downloaded,
                isDownloading: isThisDownloading,
                anyBusy: isBusy
            )
        }
    }

    private func rebuildGrid() {
        gridHost.subviews.forEach {
            ($0 as? WorkshopCardView)?.clearPreviewImage()
            $0.removeFromSuperview()
        }
        for item in catalogItems {
            let downloaded = downloadedIDs.contains(item.id) || downloadedTitles.contains(item.title)
            let isThisDownloading = (downloadingItemID == item.id)
            let card = WorkshopCardView(
                item: item,
                isDownloaded: downloaded,
                isDownloading: isThisDownloading,
                anyBusy: isBusy
            )
            card.onDownloadClicked = { [weak self] picked in
                self?.onDownloadWorkshopItems?([picked])
            }
            card.onPreviewClicked = { [weak self] picked in
                self?.onPreviewWorkshopItem?(picked)
            }
            if !item.previewImageURL.isEmpty {
                onRequestPreviewImage?(item.previewImageURL) { [weak card] img in
                    guard let card, card.item.id == item.id else { return }
                    card.setPreviewImage(img)
                }
            }
            gridHost.addSubview(card)
        }
        layoutCards()
    }

    override func layout() {
        super.layout()
        layoutCards()
    }

    @objc private func scrollFrameChanged() {
        layoutCards()
    }

    private func layoutCards() {
        let contentW = max(240.0, scrollView.contentSize.width)
        let cardW: CGFloat = 224
        let cardH: CGFloat = 212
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

    @objc private func handleSearchSubmit() {
        let trimmed = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let directIDs = SteamWorkshopService.extractWorkshopIDs(from: trimmed)
        if !directIDs.isEmpty && (trimmed.contains("steamcommunity.com") || trimmed.allSatisfy({ $0.isASCII && $0.isNumber })) {
            onDownloadRawWorkshopIDs?(directIDs)
            return
        }
        currentPage = 1
        triggerCurrentQuery()
    }

    @objc private func handleFilterChanged() {
        currentPage = 1
        triggerCurrentQuery()
    }

    @objc private func handleAgeCheckboxChanged() {
        if everyoneCheck.state != .on && questionableCheck.state != .on && matureCheck.state != .on {
            everyoneCheck.state = .on
        }
        let filter = currentAgeFilter()
        currentPage = 1
        onAgeFilterChanged?(filter)
        triggerCurrentQuery()
    }

    @objc private func handleReinstallDownloader() {
        onReinstallDownloader?()
    }

    @objc private func handleRefreshCurrentPage() {
        triggerCurrentQuery()
    }

    @objc private func handlePrevPage() {
        guard currentPage > 1 else { return }
        currentPage -= 1
        triggerCurrentQuery()
    }

    @objc private func handleNextPage() {
        currentPage += 1
        triggerCurrentQuery()
    }

    @objc private func handleOpenLoginSheet() {
        let clean = savedUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        if hasCachedLogin && !clean.isEmpty {
            onManageSteamAccount?()
        } else {
            onOpenQRLogin?()
        }
    }

    @objc private func handleOpenDirectIDSheet() {
        presentDirectIDDownloadSheet()
    }

    @objc private func handleStopClick() {
        onCancelDownload?()
    }

    @objc private func handleToggleLog() {
        setLogExpanded(!isLogExpanded)
    }

    @objc private func handleScanLocal431960() {
        onScanLocal431960?()
    }

    @objc private func handleChooseFolders() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "选择 431960 工坊壁纸包文件夹"
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            onChooseWorkshopFolders?(panel.urls)
        }
    }

    @objc private func handleInstallSteamCmd() {
        onInstallSteamCmd?()
    }

    @objc private func handlePickSteamCmd() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "选择 steamcmd 可执行文件"
        if panel.runModal() == .OK, let url = panel.url {
            onPickCustomSteamCmd?(url)
        }
    }

    @objc private func handleOpenDownloadsFolder() {
        onOpenDownloadsFolder?()
    }

    @objc private func handleChooseDownloadsFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择工坊壁纸保存目录"
        if panel.runModal() == .OK, let url = panel.url {
            onChooseDownloadsFolder?(url)
        }
    }

    @objc private func handleOpenExternal() {
        onOpenExternalWorkshop?()
    }
}

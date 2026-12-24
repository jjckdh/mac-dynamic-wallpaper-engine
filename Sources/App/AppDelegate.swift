import AppKit
import Darwin
import Foundation
import QuartzCore
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let resourceMonitor = ResourceMonitor()
    private let library = WallpaperLibrary()
    private lazy var powerGovernor = PowerGovernor(
        policy: library.settings.powerPolicy,
        resourceMonitor: resourceMonitor
    )
    private lazy var windowManager = DesktopWindowManager(
        initialWallpaper: library.activeWallpaper(),
        perDisplayWallpapers: library.perDisplayWallpapers(),
        settings: library.settings
    )
    private lazy var playlistScheduler = PlaylistScheduler(config: library.settings.playlist)
    private lazy var workshopService = SteamWorkshopService(baseDirectory: library.baseDirectory)
    private let systemSaverService = SystemScreenSaverService()
    private lazy var lockScreenSyncService = LockScreenSyncService(baseDirectory: library.baseDirectory)
    private let updateService = AppUpdateService()

    private var controlWindow: ControlWindowController?
    private var statusBar: StatusBarController?
    private var telemetryTimer: Timer?
    private var localWorkshopWatchTimer: Timer?
    private var didBecomeActiveObserver: NSObjectProtocol?
    private var steamQRLoginController: SteamQRLoginWindowController?
    private var workshopPreviewController: WorkshopPreviewWindowController?
    private var updateWindowController: UpdateWindowController?
    private var latestAvailableRelease: AppReleaseInfo?
    private var isCheckingUpdates = false
    private var isWorkshopDownloadActive = false
    private var autoScannedLocalWorkshopFolders: Set<String> = []
    private var lastLocalWorkshopDirModDate: Date?
    private var lastPlaybackErrorPath: String?
    private var lastPlaybackErrorAt: Date = .distantPast
    private var isShowingPlaybackErrorAlert = false
    private var lastLoggedCustomDirIssue: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        URLCache.shared.memoryCapacity = 2 * 1024 * 1024
        URLCache.shared.diskCapacity = 0

        let targetDir = workshopService.resolvedDownloadsDirectory()
        let migratedIDs = library.migrateWorkshopVideos(to: targetDir)
        for wid in migratedIDs {
            workshopService.cleanupCachedWorkshopFolder(itemID: wid)
        }
        library.repairMissingVideoPaths(
            searchDirectories: workshopService.legacySearchDirectories() + [library.mediaDirectory],
            localSteamWorkshopDir: workshopService.defaultLocalWorkshopDirectory()
        )

        autoScannedLocalWorkshopFolders = Set(library.items.compactMap { $0.workshopItemID })

        windowManager.start()
        setupStatusBar()
        setupControlWindow()
        wireCallbacks()

        powerGovernor.startMonitoring()
        playlistScheduler.reschedule()
        if library.settings.screenSaver.autoSyncSystemSaver {
            syncActiveWallpaperToSystemSaver()
        }

        telemetryTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            self?.refreshTelemetry()
        }
        localWorkshopWatchTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            self?.autoDetectLocalSteamWorkshopDownloads()
        }
        didBecomeActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.autoDetectLocalSteamWorkshopDownloads()
        }
        refreshTelemetry()
        showControlWindow()
        autoDetectLocalSteamWorkshopDownloads()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in
            self?.checkForUpdates(interactive: false)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showControlWindow()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        telemetryTimer?.invalidate()
        localWorkshopWatchTimer?.invalidate()
        if let observer = didBecomeActiveObserver {
            NotificationCenter.default.removeObserver(observer)
            didBecomeActiveObserver = nil
        }
        powerGovernor.stopMonitoring()
        playlistScheduler.stop()
        library.saveSettings()
        library.saveCatalog()
    }

    private func setupStatusBar() {
        statusBar = StatusBarController()
        statusBar?.onTogglePause = { [weak self] in self?.toggleManualPause() }
        statusBar?.onNextWallpaper = { [weak self] in self?.advanceToNextWallpaper() }
        statusBar?.onOpenSystemSaverSettings = { [weak self] in self?.systemSaverService.openSystemScreenSaverSettings() }
        statusBar?.onSyncLockScreenNow = { [weak self] in self?.syncCurrentWallpaperToLockScreen(showAlert: true) }
        statusBar?.onToggleEcoMode = { [weak self] in self?.toggleEcoPreset() }
        statusBar?.onOpenControlWindow = { [weak self] in self?.showControlWindow() }
        statusBar?.onCheckForUpdates = { [weak self] in self?.checkForUpdates(interactive: true) }
        statusBar?.onQuit = { NSApp.terminate(nil) }
    }

    private func setupControlWindow() {
        let controller = ControlWindowController()
        controlWindow = controller

        reloadGalleryPanel()
        controller.performancePanel.applyPolicy(library.settings.powerPolicy)
        controller.playbackPanel.updateValues(settings: library.settings)
        controller.playbackPanel.updateSystemSaverStatus(installed: systemSaverService.isPluginInstalled())
        refreshWorkshopEnvironmentUI()
    }

    private func reloadGalleryPanel() {
        let displays = DesktopWindowManager.currentDisplays()
        controlWindow?.galleryPanel.reload(
            items: library.items,
            activeID: library.activeWallpaper()?.id,
            displays: displays,
            displayAssignments: library.settings.displayWallpaperIds
        )
    }

    private func mainDisplayWallpaper() -> WallpaperItem? {
        let displays = DesktopWindowManager.currentDisplays()
        let mainDisplay = displays.first(where: \.isMain) ?? displays.first
        return library.wallpaper(forDisplayKey: mainDisplay?.key)
    }

    private func refreshGalleryAndDesktopDisplays() {
        reloadGalleryPanel()
        refreshTelemetry()
    }

    private func wireCallbacks() {
        powerGovernor.onPolicyChanged = { [weak self] eval, _ in
            guard let self else { return }
            self.windowManager.applyGovernorState(
                effectiveFPS: eval.effectiveFPS,
                paused: eval.state.isPaused
            )
            self.refreshTelemetry()
        }

        playlistScheduler.onAdvanceRequested = { [weak self] _ in
            self?.advanceToNextWallpaper()
        }

        controlWindow?.onTogglePause = { [weak self] in
            self?.toggleManualPause()
        }
        controlWindow?.onCheckForUpdates = { [weak self] in
            self?.checkForUpdates(interactive: true)
        }
        controlWindow?.onTabChanged = { [weak self] tab in
            if tab == .workshop {
                self?.controlWindow?.workshopPanel.loadInitialCatalogIfNeeded()
            }
        }
        controlWindow?.onWindowClosed = { [weak self] in
            self?.workshopPreviewController?.dismissAndCleanup()
            self?.workshopService.clearPreviewCache()
            self?.windowManager.trimCaches()
            CATransaction.flush()
            malloc_zone_pressure_relief(nil, 0)
        }

        windowManager.onScreensChanged = { [weak self] _ in
            self?.refreshGalleryAndDesktopDisplays()
        }
        windowManager.onPlaybackError = { [weak self] path, detail in
            self?.handleDesktopPlaybackError(videoPath: path, detail: detail)
        }

        controlWindow?.galleryPanel.onSelectWallpaperForDisplay = { [weak self] item, displayKey in
            self?.activateWallpaper(item, targetDisplayKey: displayKey)
        }
        controlWindow?.galleryPanel.onTargetDisplayChanged = { [weak self] _ in
            self?.reloadGalleryPanel()
        }
        controlWindow?.galleryPanel.onSyncAllDisplays = { [weak self] in
            guard let self else { return }
            self.library.clearAllDisplayOverrides()
            self.windowManager.applyWallpapers(
                defaultWallpaper: self.library.activeWallpaper(),
                perDisplay: [:]
            )
            self.reloadGalleryPanel()
            self.controlWindow?.playbackPanel.updateValues(settings: self.library.settings)
            if self.library.settings.screenSaver.autoSyncSystemSaver {
                self.syncActiveWallpaperToSystemSaver()
            }
            if self.library.settings.screenSaver.syncLockScreenStill {
                self.syncCurrentWallpaperToLockScreen(showAlert: false)
            }
            self.refreshTelemetry()
        }
        controlWindow?.galleryPanel.onToggleFavorite = { [weak self] item in
            guard let self else { return }
            self.library.toggleFavorite(id: item.id)
            self.reloadGalleryPanel()
        }
        controlWindow?.galleryPanel.onDeleteWallpaper = { [weak self] item in
            guard let self else { return }
            if self.library.removeWallpaper(id: item.id) {
                self.windowManager.applyWallpapers(
                    defaultWallpaper: self.library.activeWallpaper(),
                    perDisplay: self.library.perDisplayWallpapers()
                )
                self.reloadGalleryPanel()
                self.controlWindow?.playbackPanel.updateValues(settings: self.library.settings)
                self.refreshWorkshopDownloadedState()
                if self.library.settings.screenSaver.autoSyncSystemSaver {
                    self.syncActiveWallpaperToSystemSaver()
                }
                self.refreshTelemetry()
            }
        }
        controlWindow?.galleryPanel.onImportVideoURLs = { [weak self] urls in
            self?.handleVideoImports(urls)
        }

        controlWindow?.performancePanel.onPolicyUpdated = { [weak self] newPolicy in
            guard let self else { return }
            self.library.settings.powerPolicy = newPolicy
            self.library.saveSettings()
            self.powerGovernor.updatePolicy(newPolicy)
            let eval = self.powerGovernor.latestEvaluation().evaluation
            self.windowManager.updateSettings(
                self.library.settings,
                effectiveFPS: eval.effectiveFPS,
                paused: eval.state.isPaused
            )
            self.refreshTelemetry()
        }
        controlWindow?.performancePanel.onTrimMemory = { [weak self] in
            self?.workshopService.clearPreviewCache()
            self?.windowManager.trimCaches()
            CATransaction.flush()
            malloc_zone_pressure_relief(nil, 0)
            self?.refreshTelemetry()
        }

        controlWindow?.playbackPanel.onSettingsChanged = { [weak self] newSettings in
            guard let self else { return }
            self.library.settings = newSettings
            self.library.saveSettings()
            self.playlistScheduler.updateConfig(newSettings.playlist)
            let eval = self.powerGovernor.latestEvaluation().evaluation
            self.windowManager.updateSettings(
                newSettings,
                effectiveFPS: eval.effectiveFPS,
                paused: eval.state.isPaused
            )
            if newSettings.screenSaver.autoSyncSystemSaver {
                self.syncActiveWallpaperToSystemSaver()
            }
        }
        controlWindow?.playbackPanel.onNextWallpaper = { [weak self] in
            self?.advanceToNextWallpaper()
        }
        controlWindow?.playbackPanel.onInstallSystemSaver = { [weak self] in
            self?.installOrUpdateSystemSaver()
        }
        controlWindow?.playbackPanel.onOpenSystemSaverSettings = { [weak self] in
            self?.systemSaverService.openSystemScreenSaverSettings()
        }
        controlWindow?.playbackPanel.onRevealSystemSaver = { [weak self] in
            guard let self else { return }
            if !self.systemSaverService.isPluginInstalled() {
                _ = try? self.systemSaverService.installOrUpdatePlugin()
                self.controlWindow?.playbackPanel.updateSystemSaverStatus(installed: self.systemSaverService.isPluginInstalled())
            }
            self.systemSaverService.revealInstalledPluginInFinder()
        }
        controlWindow?.playbackPanel.onSyncLockScreenNow = { [weak self] in
            self?.syncCurrentWallpaperToLockScreen(showAlert: true)
        }

        controlWindow?.workshopPanel.onQueryCatalog = { [weak self] search, sort, category, ageFilter, page in
            self?.fetchNativeWorkshopCatalog(search: search, sort: sort, category: category, ageFilter: ageFilter, page: page)
        }
        controlWindow?.workshopPanel.onAgeFilterChanged = { [weak self] newFilter in
            guard let self else { return }
            self.workshopService.settings.ageFilter = newFilter
            self.workshopService.saveSettings()
            if newFilter.includesMature && !self.workshopService.hasUnifiedLogin() {
                self.promptQRLoginForMatureFilter()
            }
        }
        controlWindow?.workshopPanel.onOpenQRLogin = { [weak self] in
            self?.openSteamQRLoginWindow(pendingItemIDs: [])
        }
        controlWindow?.workshopPanel.onManageSteamAccount = { [weak self] in
            self?.presentManageSteamAccountAlert()
        }
        controlWindow?.workshopPanel.onReinstallDownloader = { [weak self] in
            self?.reinstallDepotDownloader()
        }
        controlWindow?.workshopPanel.onRequestPreviewImage = { [weak self] urlString, completion in
            self?.workshopService.loadPreviewImage(from: urlString, completion: completion)
        }
        controlWindow?.workshopPanel.onPreviewWorkshopItem = { [weak self] item in
            self?.openWorkshopPreviewWindow(for: item)
        }
        controlWindow?.workshopPanel.onDownloadWorkshopItems = { [weak self] items in
            guard let self, let first = items.first else { return }
            if let existing = self.library.findWallpaper(workshopItemID: first.id, title: first.title),
               self.library.isVideoFileAvailable(existing) {
                self.activateWallpaper(existing)
                self.controlWindow?.workshopPanel.setStatus("已切换到已下载壁纸：\(existing.title)", busy: false)
                return
            }
            let ids = items.map { $0.id }
            if let session = self.workshopService.unifiedSession, session.isValid {
                self.startWorkshopDownload(itemIDs: ids, downloadingItemID: first.id, username: session.accountName, password: nil, guardCode: nil)
            } else {
                let savedUser = self.workshopService.settings.steamUsername.trimmingCharacters(in: .whitespacesAndNewlines)
                if savedUser.isEmpty || !self.workshopService.hasCachedSteamCredentials() {
                    self.openSteamQRLoginWindow(pendingItemIDs: ids)
                } else {
                    self.startWorkshopDownload(itemIDs: ids, downloadingItemID: first.id, username: savedUser, password: nil, guardCode: nil)
                }
            }
        }
        controlWindow?.workshopPanel.onDownloadRawWorkshopIDs = { [weak self] ids in
            guard let self else { return }
            if let session = self.workshopService.unifiedSession, session.isValid {
                self.startWorkshopDownload(itemIDs: ids, downloadingItemID: ids.first, username: session.accountName, password: nil, guardCode: nil)
            } else {
                let savedUser = self.workshopService.settings.steamUsername.trimmingCharacters(in: .whitespacesAndNewlines)
                if savedUser.isEmpty || !self.workshopService.hasCachedSteamCredentials() {
                    self.openSteamQRLoginWindow(pendingItemIDs: ids)
                } else {
                    self.startWorkshopDownload(itemIDs: ids, downloadingItemID: ids.first, username: savedUser, password: nil, guardCode: nil)
                }
            }
        }
        controlWindow?.workshopPanel.onOpenExternalWorkshop = { [weak self] in
            self?.workshopService.openWorkshopInBrowser()
        }
        controlWindow?.workshopPanel.onLoginSteamAccount = { [weak self] user, pass, guardCode, pendingIDs in
            self?.handleWorkshopLogin(username: user, password: pass, guardCode: guardCode, pendingItemIDs: pendingIDs)
        }
        controlWindow?.workshopPanel.onInstallSteamCmd = { [weak self] in
            self?.installOfficialSteamCmd()
        }
        controlWindow?.workshopPanel.onPickCustomSteamCmd = { [weak self] url in
            guard let self else { return }
            self.workshopService.settings.customSteamCmdPath = url.path
            self.workshopService.saveSettings()
            self.refreshWorkshopEnvironmentUI()
            self.controlWindow?.workshopPanel.appendLog("[配置] 已指定自定义 SteamCMD 路径：\(url.path)")
        }
        controlWindow?.workshopPanel.onCancelDownload = { [weak self] in
            self?.workshopService.cancelActiveDownload()
            self?.controlWindow?.workshopPanel.appendLog("[操作] 正在尝试停止 SteamCMD 进程...")
        }
        controlWindow?.workshopPanel.onScanLocal431960 = { [weak self] in
            self?.scanDefaultLocalWorkshop431960()
        }
        controlWindow?.workshopPanel.onChooseWorkshopFolders = { [weak self] urls in
            self?.handleWorkshopFolderImports(urls, showAlert: true)
        }
        controlWindow?.workshopPanel.onOpenDownloadsFolder = { [weak self] in
            self?.workshopService.openDownloadsDirectoryInFinder()
        }
        controlWindow?.workshopPanel.onChooseDownloadsFolder = { [weak self] url in
            self?.applyCustomDownloadsFolder(url)
        }
    }

    private func showControlWindow() {
        NSApp.activate(ignoringOtherApps: true)
        controlWindow?.showWindow(nil)
        controlWindow?.window?.makeKeyAndOrderFront(nil)
    }

    private func checkForUpdates(interactive: Bool) {
        if interactive, let cached = latestAvailableRelease {
            presentUpdateWindow(for: cached)
            return
        }
        guard !isCheckingUpdates else { return }
        isCheckingUpdates = true

        updateService.checkForUpdates { [weak self] result in
            guard let self else { return }
            self.isCheckingUpdates = false
            switch result {
            case .success(let checkResult):
                switch checkResult {
                case .updateAvailable(let release):
                    self.latestAvailableRelease = release
                    self.controlWindow?.updateAvailableBadge(latestVersion: release.version)
                    self.statusBar?.updateAvailableBadge(latestVersion: release.version)
                    if interactive {
                        self.presentUpdateWindow(for: release)
                    }
                case .upToDate(let current, let latest):
                    self.latestAvailableRelease = nil
                    self.controlWindow?.updateAvailableBadge(latestVersion: nil)
                    self.statusBar?.updateAvailableBadge(latestVersion: nil)
                    if interactive {
                        let alert = NSAlert()
                        alert.messageText = "当前已是最新版本"
                        alert.informativeText = "Mac动态壁纸引擎 v\(current) 已是最新版本（GitHub 最新版：v\(latest)）。"
                        alert.alertStyle = .informational
                        if let win = self.controlWindow?.window, win.isVisible {
                            alert.beginSheetModal(for: win)
                        } else {
                            alert.runModal()
                        }
                    }
                }
            case .failure(let error):
                guard interactive else { return }
                let alert = NSAlert()
                alert.messageText = "检查更新失败"
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: "前往 GitHub Releases")
                alert.addButton(withTitle: "关闭")
                alert.alertStyle = .warning
                let handleChoice: (NSApplication.ModalResponse) -> Void = { resp in
                    if resp == .alertFirstButtonReturn {
                        NSWorkspace.shared.open(AppUpdateService.releasesPageURL)
                    }
                }
                if let win = self.controlWindow?.window, win.isVisible {
                    alert.beginSheetModal(for: win, completionHandler: handleChoice)
                } else {
                    handleChoice(alert.runModal())
                }
            }
        }
    }

    private func presentUpdateWindow(for release: AppReleaseInfo) {
        let ctrl: UpdateWindowController
        if let existing = updateWindowController {
            ctrl = existing
        } else {
            let created = UpdateWindowController()
            created.onInstallRequested = { [weak self, weak created] pickedRelease in
                guard let self, let created else { return }
                created.setDownloading(progress: -1, statusText: "正在连接 GitHub 下载 \(pickedRelease.tagName)...")
                self.updateService.downloadAndInstall(
                    pickedRelease,
                    onProgress: { [weak created] fraction, written, expected in
                        let writtenStr = ByteCountFormatter.string(fromByteCount: written, countStyle: .file)
                        let statusText: String
                        if expected > 0 {
                            let totalStr = ByteCountFormatter.string(fromByteCount: expected, countStyle: .file)
                            statusText = String(format: "正在下载：%@ / %@（%.0f%%）", writtenStr, totalStr, max(0, fraction) * 100.0)
                        } else {
                            statusText = "正在下载：\(writtenStr)"
                        }
                        created?.setDownloading(progress: fraction, statusText: statusText)
                    },
                    onStage: { [weak created] msg in
                        created?.setInstalling(statusText: msg)
                    },
                    completion: { [weak created] installResult in
                        switch installResult {
                        case .success:
                            NSApp.terminate(nil)
                        case .failure(let error):
                            created?.setError(error.localizedDescription)
                        }
                    }
                )
            }
            created.onCancelDownload = { [weak self] in
                self?.updateService.cancelActiveDownload()
            }
            created.onOpenReleasePage = { url in
                NSWorkspace.shared.open(url)
            }
            updateWindowController = created
            ctrl = created
        }
        NSApp.activate(ignoringOtherApps: true)
        ctrl.present(release: release, currentVersion: AppUpdateService.currentAppVersion())
    }

    private func openWorkshopPreviewWindow(for item: WorkshopCatalogItem) {
        let previewCtrl: WorkshopPreviewWindowController
        if let existing = workshopPreviewController {
            previewCtrl = existing
        } else {
            let created = WorkshopPreviewWindowController()
            created.onPrimaryAction = { [weak self] pickedItem, localWallpaper in
                guard let self else { return }
                if let existing = localWallpaper {
                    self.activateWallpaper(existing)
                    self.controlWindow?.workshopPanel.setStatus("已切换到已下载壁纸：\(existing.title)", busy: false)
                    return
                }
                if let session = self.workshopService.unifiedSession, session.isValid {
                    self.startWorkshopDownload(itemIDs: [pickedItem.id], downloadingItemID: pickedItem.id, username: session.accountName, password: nil, guardCode: nil)
                } else {
                    let savedUser = self.workshopService.settings.steamUsername.trimmingCharacters(in: .whitespacesAndNewlines)
                    if savedUser.isEmpty || !self.workshopService.hasCachedSteamCredentials() {
                        self.openSteamQRLoginWindow(pendingItemIDs: [pickedItem.id])
                    } else {
                        self.startWorkshopDownload(itemIDs: [pickedItem.id], downloadingItemID: pickedItem.id, username: savedUser, password: nil, guardCode: nil)
                    }
                }
            }
            created.onOpenExternal = { pickedItem in
                if let url = URL(string: pickedItem.detailURL) {
                    NSWorkspace.shared.open(url)
                }
            }
            workshopPreviewController = created
            previewCtrl = created
        }

        let matched = library.findWallpaper(workshopItemID: item.id, title: item.title)
        let localMatch = matched.flatMap { library.isVideoFileAvailable($0) ? $0 : nil }
        let generation = previewCtrl.present(item: item, localWallpaper: localMatch)

        if localMatch == nil && !item.previewImageURL.isEmpty {
            workshopService.loadPreviewImage(from: item.previewImageURL) { [weak previewCtrl] thumb in
                previewCtrl?.setThumbnailPlaceholder(thumb, generation: generation)
            }
            let previewTask = workshopService.fetchRawPreviewData(from: item.previewImageURL) { [weak previewCtrl] result in
                switch result {
                case .success(let payload):
                    previewCtrl?.applyPreviewData(payload.data, isAnimatedGIF: payload.isAnimatedGIF, generation: generation)
                case .failure:
                    previewCtrl?.applyPreviewFailure(generation: generation)
                }
            }
            previewCtrl.setPreviewTask(previewTask)
        }

        let detailTask = workshopService.fetchWorkshopItemDetail(itemID: item.id) { [weak previewCtrl] result in
            if case .success(let detail) = result {
                previewCtrl?.applyDetail(detail, generation: generation)
            }
        }
        previewCtrl.setDetailTask(detailTask)
    }

    private func applyCustomDownloadsFolder(_ url: URL) {
        let previousDir = workshopService.resolvedDownloadsDirectory()
        workshopService.settings.customDownloadDirectory = url.path
        workshopService.saveSettings()
        lastLoggedCustomDirIssue = nil
        let migratedIDs = library.migrateWorkshopVideos(to: url, fromDirectories: [previousDir])
        for wid in migratedIDs {
            workshopService.cleanupCachedWorkshopFolder(itemID: wid)
        }
        library.repairMissingVideoPaths(
            searchDirectories: workshopService.legacySearchDirectories() + [library.mediaDirectory],
            localSteamWorkshopDir: workshopService.defaultLocalWorkshopDirectory()
        )
        windowManager.applyWallpapers(
            defaultWallpaper: library.activeWallpaper(),
            perDisplay: library.perDisplayWallpapers()
        )
        reloadGalleryPanel()
        refreshWorkshopDownloadedState()
        refreshWorkshopEnvironmentUI()
        controlWindow?.workshopPanel.setStatus("已更新工坊下载目录（迁移 \(migratedIDs.count) 项已有壁纸）。", busy: false)
        controlWindow?.workshopPanel.appendLog("[配置] 工坊壁纸下载目录已更新：\(url.path)（迁移 \(migratedIDs.count) 项）")
    }

    private func activateWallpaper(_ item: WallpaperItem, targetDisplayKey: String? = nil) {
        var resolved = item
        var status = WallpaperLibrary.videoAccessStatus(for: resolved)
        if status != .available {
            if case .missing = status {
                library.repairMissingVideoPaths(
                    searchDirectories: workshopService.legacySearchDirectories() + [library.mediaDirectory],
                    localSteamWorkshopDir: workshopService.defaultLocalWorkshopDirectory()
                )
            }
            if let refreshed = library.items.first(where: { $0.id == item.id }) {
                resolved = refreshed
                status = WallpaperLibrary.videoAccessStatus(for: refreshed)
            }
            if status != .available {
                reloadGalleryPanel()
                refreshWorkshopDownloadedState()
                presentUnavailableWallpaperAlert(for: resolved, status: status, targetDisplayKey: targetDisplayKey)
                return
            }
        }

        library.setWallpaper(id: resolved.id, forDisplayKey: targetDisplayKey)
        windowManager.applyWallpapers(
            defaultWallpaper: library.activeWallpaper(),
            perDisplay: library.perDisplayWallpapers()
        )
        reloadGalleryPanel()
        controlWindow?.playbackPanel.updateValues(settings: library.settings)
        if library.settings.screenSaver.autoSyncSystemSaver {
            syncActiveWallpaperToSystemSaver()
        }
        if library.settings.screenSaver.syncLockScreenStill {
            syncCurrentWallpaperToLockScreen(showAlert: false)
        }
        refreshTelemetry()
    }

    private func triggerWorkshopRedownload(for item: WallpaperItem) {
        guard let wid = item.workshopItemID?.trimmingCharacters(in: .whitespacesAndNewlines), !wid.isEmpty else {
            return
        }
        controlWindow?.selectTab(.workshop)
        if let session = workshopService.unifiedSession, session.isValid {
            startWorkshopDownload(itemIDs: [wid], downloadingItemID: wid, username: session.accountName, password: nil, guardCode: nil)
        } else {
            let savedUser = workshopService.settings.steamUsername.trimmingCharacters(in: .whitespacesAndNewlines)
            if savedUser.isEmpty || !workshopService.hasCachedSteamCredentials() {
                openSteamQRLoginWindow(pendingItemIDs: [wid])
            } else {
                startWorkshopDownload(itemIDs: [wid], downloadingItemID: wid, username: savedUser, password: nil, guardCode: nil)
            }
        }
    }

    private func presentUnavailableWallpaperAlert(for item: WallpaperItem, status: VideoAccessStatus, targetDisplayKey: String?) {
        switch status {
        case .available:
            return
        case .iCloudPlaceholder(let stubURL):
            let started = WallpaperLibrary.triggerICloudDownload(at: stubURL)
            let alert = NSAlert()
            alert.messageText = "视频文件已被 iCloud 卸载到云端"
            alert.informativeText = """
            「\(item.title)」对应的视频已被 macOS「优化 Mac 储存空间」移至 iCloud 云端，本地仅保留占位文件：
            \(stubURL.path)

            \(started ? "已自动向系统发起 iCloud 下载请求，请等待下载完成后点击「立即重试播放」。" : "请先在访达中点击该文件旁的云朵图标将其下载回本地。")
            建议不要将动态壁纸保存至 iCloud 同步目录（桌面/文稿/iCloud 云盘），以免再次被自动卸载。
            """
            alert.alertStyle = .informational
            alert.addButton(withTitle: "立即重试播放")
            alert.addButton(withTitle: "手动定位本地文件...")
            alert.addButton(withTitle: "删除失效卡片")
            alert.addButton(withTitle: "关闭")
            let handleChoice: (NSApplication.ModalResponse) -> Void = { [weak self] resp in
                guard let self else { return }
                switch resp {
                case .alertFirstButtonReturn:
                    self.activateWallpaper(item, targetDisplayKey: targetDisplayKey)
                case .alertSecondButtonReturn:
                    self.relinkMissingWallpaperViaOpenPanel(item: item, targetDisplayKey: targetDisplayKey)
                case .alertThirdButtonReturn:
                    self.deleteMissingWallpaperCard(item)
                default:
                    break
                }
            }
            if let win = controlWindow?.window, win.isVisible {
                alert.beginSheetModal(for: win, completionHandler: handleChoice)
            } else {
                handleChoice(alert.runModal())
            }
            return

        case .permissionDenied(let deniedPath):
            let hasWorkshopID = !(item.workshopItemID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            let alert = NSAlert()
            alert.messageText = "无权读取壁纸视频文件"
            alert.informativeText = """
            macOS 隐私保护当前拒绝读取「\(item.title)」：
            \(deniedPath)

            常见原因：应用更新或系统重启后，桌面 / 文稿 / 下载 / 外接硬盘等受保护目录的授权被重置。请点击「重新授权该目录...」重新选择对应文件夹即可恢复。
            """
            alert.alertStyle = .warning
            alert.addButton(withTitle: "重新授权该目录...")
            alert.addButton(withTitle: "手动定位视频文件...")
            if hasWorkshopID {
                alert.addButton(withTitle: "重新从创意工坊下载")
            }
            alert.addButton(withTitle: "删除失效卡片")
            alert.addButton(withTitle: "取消")
            let handleChoice: (NSApplication.ModalResponse) -> Void = { [weak self] resp in
                guard let self else { return }
                if resp == .alertFirstButtonReturn {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    panel.allowsMultipleSelection = false
                    panel.directoryURL = URL(fileURLWithPath: deniedPath).deletingLastPathComponent()
                    panel.prompt = "授权访问此目录"
                    if panel.runModal() == .OK {
                        self.reloadGalleryPanel()
                        self.refreshWorkshopDownloadedState()
                        self.activateWallpaper(item, targetDisplayKey: targetDisplayKey)
                    }
                } else if resp == .alertSecondButtonReturn {
                    self.relinkMissingWallpaperViaOpenPanel(item: item, targetDisplayKey: targetDisplayKey)
                } else if hasWorkshopID && resp == .alertThirdButtonReturn {
                    self.triggerWorkshopRedownload(for: item)
                } else if (!hasWorkshopID && resp == .alertThirdButtonReturn)
                    || (hasWorkshopID && resp.rawValue == NSApplication.ModalResponse.alertThirdButtonReturn.rawValue + 1) {
                    self.deleteMissingWallpaperCard(item)
                }
            }
            if let win = controlWindow?.window, win.isVisible {
                alert.beginSheetModal(for: win, completionHandler: handleChoice)
            } else {
                handleChoice(alert.runModal())
            }
            return

        case .missing:
            presentMissingWallpaperAlert(for: item, targetDisplayKey: targetDisplayKey)
        }
    }

    private func handleDesktopPlaybackError(videoPath: String, detail: String) {
        let now = Date()
        if isShowingPlaybackErrorAlert {
            return
        }
        if lastPlaybackErrorPath == videoPath && now.timeIntervalSince(lastPlaybackErrorAt) < 3.0 {
            return
        }
        lastPlaybackErrorPath = videoPath
        lastPlaybackErrorAt = now
        isShowingPlaybackErrorAlert = true

        let matchedItem = library.items.first(where: { $0.videoPath == videoPath })
        let hasWorkshopID = !(matchedItem?.workshopItemID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let titleLine = matchedItem.map { "壁纸：「\($0.title)」\n" } ?? ""

        let alert = NSAlert()
        alert.messageText = "壁纸视频播放失败"
        alert.informativeText = """
        \(titleLine)文件路径：\(videoPath)
        错误详情：\(detail)

        可能是文件损坏、编码格式不受硬件解码支持、iCloud 占位文件或目录访问权限失效。
        """
        alert.alertStyle = .warning
        if hasWorkshopID {
            alert.addButton(withTitle: "重新从创意工坊下载")
        }
        if matchedItem != nil {
            alert.addButton(withTitle: "手动定位视频文件...")
        }
        alert.addButton(withTitle: "关闭")

        let handleChoice: (NSApplication.ModalResponse) -> Void = { [weak self] resp in
            guard let self else { return }
            self.isShowingPlaybackErrorAlert = false
            guard let item = matchedItem else { return }
            if hasWorkshopID {
                if resp == .alertFirstButtonReturn {
                    self.triggerWorkshopRedownload(for: item)
                } else if resp == .alertSecondButtonReturn {
                    self.relinkMissingWallpaperViaOpenPanel(item: item, targetDisplayKey: nil)
                }
            } else if resp == .alertFirstButtonReturn {
                self.relinkMissingWallpaperViaOpenPanel(item: item, targetDisplayKey: nil)
            }
        }

        if let win = controlWindow?.window, win.isVisible {
            alert.beginSheetModal(for: win, completionHandler: handleChoice)
        } else {
            handleChoice(alert.runModal())
        }
    }

    private func presentMissingWallpaperAlert(for item: WallpaperItem, targetDisplayKey: String?) {
        let missingPath = item.videoPath ?? "（路径为空）"
        let alert = NSAlert()
        alert.messageText = "找不到壁纸视频源文件"
        alert.informativeText = """
        「\(item.title)」对应的视频文件已移动、被删除或当前无读取权限：
        \(missingPath)

        旧版软件默认将工坊壁纸保存在应用包同级目录，移动或更新应用后可能丢失路径。新版已改为永久保存至「~/Movies/Mac动态壁纸引擎-工坊壁纸」。
        """
        alert.alertStyle = .warning

        let hasWorkshopID = !(item.workshopItemID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        if hasWorkshopID {
            alert.addButton(withTitle: "重新从创意工坊下载")
        }
        alert.addButton(withTitle: "手动定位视频文件...")
        alert.addButton(withTitle: "删除失效卡片")
        alert.addButton(withTitle: "取消")

        let handleChoice: (NSApplication.ModalResponse) -> Void = { [weak self] resp in
            guard let self else { return }
            if hasWorkshopID {
                switch resp {
                case .alertFirstButtonReturn:
                    if let wid = item.workshopItemID?.trimmingCharacters(in: .whitespacesAndNewlines), !wid.isEmpty {
                        self.controlWindow?.selectTab(.workshop)
                        if let session = self.workshopService.unifiedSession, session.isValid {
                            self.startWorkshopDownload(itemIDs: [wid], downloadingItemID: wid, username: session.accountName, password: nil, guardCode: nil)
                        } else {
                            let savedUser = self.workshopService.settings.steamUsername.trimmingCharacters(in: .whitespacesAndNewlines)
                            if savedUser.isEmpty || !self.workshopService.hasCachedSteamCredentials() {
                                self.openSteamQRLoginWindow(pendingItemIDs: [wid])
                            } else {
                                self.startWorkshopDownload(itemIDs: [wid], downloadingItemID: wid, username: savedUser, password: nil, guardCode: nil)
                            }
                        }
                    }
                case .alertSecondButtonReturn:
                    self.relinkMissingWallpaperViaOpenPanel(item: item, targetDisplayKey: targetDisplayKey)
                case .alertThirdButtonReturn:
                    self.deleteMissingWallpaperCard(item)
                default:
                    break
                }
            } else {
                switch resp {
                case .alertFirstButtonReturn:
                    self.relinkMissingWallpaperViaOpenPanel(item: item, targetDisplayKey: targetDisplayKey)
                case .alertSecondButtonReturn:
                    self.deleteMissingWallpaperCard(item)
                default:
                    break
                }
            }
        }

        if let win = controlWindow?.window, win.isVisible {
            alert.beginSheetModal(for: win, completionHandler: handleChoice)
        } else {
            handleChoice(alert.runModal())
        }
    }

    private func relinkMissingWallpaperViaOpenPanel(item: WallpaperItem, targetDisplayKey: String?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie, UTType(filenameExtension: "m4v") ?? .movie]
        panel.prompt = "关联该视频文件"
        if panel.runModal() == .OK, let pickedURL = panel.url,
           let updated = library.relinkVideoFile(id: item.id, to: pickedURL) {
            refreshWorkshopDownloadedState()
            activateWallpaper(updated, targetDisplayKey: targetDisplayKey)
        }
    }

    private func deleteMissingWallpaperCard(_ item: WallpaperItem) {
        if library.removeWallpaper(id: item.id) {
            windowManager.applyWallpapers(
                defaultWallpaper: library.activeWallpaper(),
                perDisplay: library.perDisplayWallpapers()
            )
            reloadGalleryPanel()
            controlWindow?.playbackPanel.updateValues(settings: library.settings)
            refreshWorkshopDownloadedState()
            refreshTelemetry()
        }
    }

    private func syncActiveWallpaperToSystemSaver() {
        let item = mainDisplayWallpaper()
        let settings = library.settings
        DispatchQueue.global(qos: .utility).async { [weak self] in
            _ = try? self?.systemSaverService.syncActiveWallpaper(item: item, settings: settings)
        }
    }

    private func installOrUpdateSystemSaver() {
        do {
            let installedURL = try systemSaverService.installOrUpdatePlugin()
            _ = try systemSaverService.syncActiveWallpaper(item: mainDisplayWallpaper(), settings: library.settings)
            controlWindow?.playbackPanel.updateSystemSaverStatus(installed: true)

            let alert = NSAlert()
            alert.messageText = "系统原生屏保插件安装成功"
            alert.informativeText = """
            已将 MacDynamicWallpaper.saver 安装至：\(installedURL.path)，并已同步当前壁纸与刷新系统屏保扩展缓存。

            • 新版 macOS（Sonoma / Sequoia / Tahoe）：请在「系统设置 → 墙纸 → 点击右上角『屏幕保护程序…』→ 勾选『自定义』→ 滑到弹窗最下方『其他』」中选择「MacDynamicWallpaper」。
            • 旧版 macOS：请在「系统设置 → 屏幕保护程序」滑到最下方「其他」中选择「MacDynamicWallpaper」。

            提示：若安装前「系统设置」已处于打开状态且列表尚未立即刷出，按 ⌘Q 完全退出并重新打开一次「系统设置」（或点击下方「在访达中定位插件」双击一次 MacDynamicWallpaper.saver）即可。
            """
            alert.addButton(withTitle: "打开系统屏保设置")
            alert.addButton(withTitle: "在访达中定位插件")
            alert.addButton(withTitle: "知道了")
            alert.alertStyle = .informational
            let handleChoice: (NSApplication.ModalResponse) -> Void = { [weak self] response in
                if response == .alertFirstButtonReturn {
                    self?.systemSaverService.openSystemScreenSaverSettings()
                } else if response == .alertSecondButtonReturn {
                    self?.systemSaverService.revealInstalledPluginInFinder()
                }
            }
            if let win = controlWindow?.window, win.isVisible {
                alert.beginSheetModal(for: win, completionHandler: handleChoice)
            } else {
                handleChoice(alert.runModal())
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "系统屏保插件安装失败"
            alert.informativeText = error.localizedDescription
            alert.alertStyle = .warning
            if let win = controlWindow?.window, win.isVisible {
                alert.beginSheetModal(for: win)
            } else {
                alert.runModal()
            }
        }
    }

    private func syncCurrentWallpaperToLockScreen(showAlert: Bool) {
        guard let item = mainDisplayWallpaper() else {
            if showAlert {
                let alert = NSAlert()
                alert.messageText = "请先选择视频壁纸"
                alert.informativeText = "当前壁纸资源库为空，请先导入本地视频或从创意工坊下载后再同步锁屏静帧。"
                alert.alertStyle = .informational
                if let win = controlWindow?.window, win.isVisible {
                    alert.beginSheetModal(for: win)
                } else {
                    alert.runModal()
                }
            }
            return
        }
        let fillMode = library.settings.playback.fillMode
        lockScreenSyncService.syncToSystemLockScreen(item: item, fillMode: fillMode) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                if showAlert {
                    let alert = NSAlert()
                    alert.messageText = "系统锁屏静帧已同步"
                    alert.informativeText = "已将「\(item.title)」的高清静帧同步到系统锁屏与底层墙纸，按下 Control + Command + Q 锁屏即可看到与当前动态桌面一致的视觉画面。"
                    alert.alertStyle = .informational
                    if let win = self.controlWindow?.window, win.isVisible {
                        alert.beginSheetModal(for: win)
                    } else {
                        alert.runModal()
                    }
                }
            case .failure(let error):
                if showAlert {
                    let alert = NSAlert()
                    alert.messageText = "锁屏静帧同步失败"
                    alert.informativeText = error.localizedDescription
                    alert.alertStyle = .warning
                    if let win = self.controlWindow?.window, win.isVisible {
                        alert.beginSheetModal(for: win)
                    } else {
                        alert.runModal()
                    }
                }
            }
        }
    }

    private func toggleManualPause() {
        powerGovernor.setManualPaused(!powerGovernor.isManualPaused())
        refreshTelemetry()
    }

    private func toggleEcoPreset() {
        var policy = library.settings.powerPolicy
        let alreadyEco = policy.targetFPS <= 15 && policy.resolutionScale <= 0.55
        if alreadyEco {
            policy.targetFPS = 30
            policy.resolutionScale = 0.75
        } else {
            policy.targetFPS = 15
            policy.resolutionScale = 0.50
        }
        library.settings.powerPolicy = policy
        library.saveSettings()
        powerGovernor.updatePolicy(policy)
        let eval = powerGovernor.latestEvaluation().evaluation
        windowManager.updateSettings(library.settings, effectiveFPS: eval.effectiveFPS, paused: eval.state.isPaused)
        controlWindow?.performancePanel.applyPolicy(policy)
        refreshTelemetry()
    }

    private func advanceToNextWallpaper() {
        guard !library.items.isEmpty else { return }
        let displays = DesktopWindowManager.currentDisplays()
        if !library.settings.displayWallpaperIds.isEmpty && displays.count > 1 {
            var changed = false
            for display in displays {
                if let current = library.wallpaper(forDisplayKey: display.key),
                   let nextID = playlistScheduler.selectNextID(
                       items: library.items,
                       currentID: current.id,
                       shuffle: library.settings.playlist.shuffle
                   ) {
                    library.setWallpaper(id: nextID, forDisplayKey: display.key)
                    changed = true
                }
            }
            if changed {
                windowManager.applyWallpapers(
                    defaultWallpaper: library.activeWallpaper(),
                    perDisplay: library.perDisplayWallpapers()
                )
                reloadGalleryPanel()
                controlWindow?.playbackPanel.updateValues(settings: library.settings)
                if library.settings.screenSaver.autoSyncSystemSaver {
                    syncActiveWallpaperToSystemSaver()
                }
                if library.settings.screenSaver.syncLockScreenStill {
                    syncCurrentWallpaperToLockScreen(showAlert: false)
                }
                refreshTelemetry()
            }
            return
        }

        guard let current = library.activeWallpaper(),
              let nextID = playlistScheduler.selectNextID(
                  items: library.items,
                  currentID: current.id,
                  shuffle: library.settings.playlist.shuffle
              ),
              let nextItem = library.items.first(where: { $0.id == nextID }) else {
            return
        }
        activateWallpaper(nextItem, targetDisplayKey: nil)
    }

    private func handleVideoImports(_ urls: [URL]) {
        var dirURLs: [URL] = []
        var fileURLs: [URL] = []
        let fm = FileManager.default
        for url in urls {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                dirURLs.append(url)
            } else {
                fileURLs.append(url)
            }
        }

        if !dirURLs.isEmpty {
            handleWorkshopFolderImports(dirURLs, showAlert: fileURLs.isEmpty)
        }

        var lastImported: WallpaperItem?
        var errors: [String] = []
        for url in fileURLs {
            do {
                lastImported = try library.importVideo(from: url)
            } catch {
                errors.append(error.localizedDescription)
            }
        }
        if let imported = lastImported {
            let targetDisplay = controlWindow?.galleryPanel.selectedTargetDisplayKey()
            activateWallpaper(imported, targetDisplayKey: targetDisplay)
        }
        if let firstErr = errors.first, lastImported == nil && dirURLs.isEmpty {
            let alert = NSAlert()
            alert.messageText = "视频导入提示"
            alert.informativeText = firstErr
            alert.runModal()
        }
    }

    private func refreshWorkshopEnvironmentUI() {
        let ready = workshopService.resolveDepotDownloaderExecutable() != nil || workshopService.resolveSteamCmdExecutable() != nil
        let cachedLogin = workshopService.hasCachedSteamCredentials()
        let displayUser = workshopService.unifiedSession?.accountName ?? workshopService.settings.steamUsername
        controlWindow?.workshopPanel.updateAccountStatus(
            username: displayUser,
            steamCmdReady: ready,
            hasCachedLogin: cachedLogin
        )
        controlWindow?.workshopPanel.updateAgeFilter(workshopService.settings.ageFilter)
        controlWindow?.workshopPanel.updateDownloadDirectoryDisplay(workshopService.resolvedDownloadsDirectory())
        if let issue = workshopService.customDownloadDirectoryIssue() {
            if lastLoggedCustomDirIssue != issue {
                lastLoggedCustomDirIssue = issue
                controlWindow?.workshopPanel.appendLog("[警告] \(issue)")
            }
            if !isWorkshopDownloadActive {
                controlWindow?.workshopPanel.setStatus("自定义保存目录不可用，请重新授权或更换目录。", busy: false)
            }
        } else {
            lastLoggedCustomDirIssue = nil
        }
    }

    private func promptQRLoginForMatureFilter() {
        let alert = NSAlert()
        alert.messageText = "查看成人级壁纸需要先登录 Steam 账号"
        alert.informativeText = "扫码一次即可同时用于分级浏览和壁纸下载，凭证仅保存在本机。"
        alert.addButton(withTitle: "Steam 扫码登录")
        alert.addButton(withTitle: "取消")
        alert.alertStyle = .informational
        let handleChoice: (NSApplication.ModalResponse) -> Void = { [weak self] resp in
            if resp == .alertFirstButtonReturn {
                self?.openSteamQRLoginWindow(pendingItemIDs: [])
            }
        }
        if let win = controlWindow?.window, win.isVisible {
            alert.beginSheetModal(for: win, completionHandler: handleChoice)
        } else {
            handleChoice(alert.runModal())
        }
    }

    private func presentManageSteamAccountAlert() {
        let account = workshopService.unifiedSession?.accountName ?? workshopService.settings.steamUsername
        let alert = NSAlert()
        alert.messageText = "当前已登录 Steam 账号「\(account)」"
        alert.informativeText = "工坊分级浏览与壁纸下载共用此登录态，凭证仅保存在本机。"
        alert.addButton(withTitle: "切换账号（重新扫码）")
        alert.addButton(withTitle: "退出登录")
        alert.addButton(withTitle: "取消")
        alert.alertStyle = .informational
        let handleChoice: (NSApplication.ModalResponse) -> Void = { [weak self] resp in
            guard let self else { return }
            if resp == .alertFirstButtonReturn {
                self.openSteamQRLoginWindow(pendingItemIDs: [])
            } else if resp == .alertSecondButtonReturn {
                self.workshopService.logoutUnifiedAccount()
                self.refreshWorkshopEnvironmentUI()
                self.controlWindow?.workshopPanel.appendLog("[账号] 已退出 Steam 登录并清理本地凭证。")
                self.controlWindow?.workshopPanel.setStatus("已退出 Steam 登录。", busy: false)
                self.controlWindow?.workshopPanel.refreshCurrentQuery()
            }
        }
        if let win = controlWindow?.window, win.isVisible {
            alert.beginSheetModal(for: win, completionHandler: handleChoice)
        } else {
            handleChoice(alert.runModal())
        }
    }

    private func openSteamQRLoginWindow(pendingItemIDs: [String]) {
        if let existing = steamQRLoginController {
            existing.showWindow(nil)
            existing.window?.makeKeyAndOrderFront(nil)
            return
        }
        let qrCtrl = SteamQRLoginWindowController()
        qrCtrl.onRetry = { [weak self, weak qrCtrl] in
            guard let self, let qrCtrl else { return }
            self.workshopService.cancelActiveQRLogin()
            self.runQRLoginFlow(in: qrCtrl, pendingItemIDs: pendingItemIDs)
        }
        qrCtrl.onCancel = { [weak self] in
            self?.workshopService.cancelActiveQRLogin()
            self?.steamQRLoginController = nil
        }
        steamQRLoginController = qrCtrl
        qrCtrl.showWindow(nil)
        qrCtrl.window?.makeKeyAndOrderFront(nil)
        runQRLoginFlow(in: qrCtrl, pendingItemIDs: pendingItemIDs)
    }

    private func runQRLoginFlow(in qrCtrl: SteamQRLoginWindowController, pendingItemIDs: [String]) {
        qrCtrl.setLoading("正在向 Steam 请求登录二维码...")
        workshopService.startQRLogin(
            onStatus: { [weak qrCtrl] msg in
                qrCtrl?.setLoading(msg)
            },
            onQRImage: { [weak qrCtrl] img in
                qrCtrl?.displayQRCode(img, status: "请打开手机 Steam App 扫一扫确认登录")
            },
            logHandler: { [weak self] line in
                self?.controlWindow?.workshopPanel.appendLog(line)
            },
            completion: { [weak self, weak qrCtrl] result in
                guard let self else { return }
                switch result {
                case .success(let session):
                    qrCtrl?.markCompletedAndClose()
                    self.steamQRLoginController = nil
                    self.refreshWorkshopEnvironmentUI()
                    self.controlWindow?.workshopPanel.setStatus("已登录 Steam 账号「\(session.accountName)」，工坊浏览与下载已就绪。", busy: false)
                    self.controlWindow?.workshopPanel.refreshCurrentQuery()
                    if !pendingItemIDs.isEmpty {
                        self.startWorkshopDownload(
                            itemIDs: pendingItemIDs,
                            downloadingItemID: pendingItemIDs.first,
                            username: session.accountName,
                            password: nil,
                            guardCode: nil
                        )
                    }
                case .failure(let error):
                    if case SteamWorkshopError.downloadCancelled = error {
                        return
                    }
                    qrCtrl?.showError("登录未完成：\(error.localizedDescription)")
                }
            }
        )
    }

    private func reinstallDepotDownloader() {
        controlWindow?.workshopPanel.setStatus("正在下载并安装 Steam 下载组件 (DepotDownloader)...", busy: true)
        workshopService.installDepotDownloader(
            logHandler: { [weak self] line in
                self?.controlWindow?.workshopPanel.appendLog(line)
            },
            completion: { [weak self] result in
                guard let self else { return }
                self.refreshWorkshopEnvironmentUI()
                switch result {
                case .success(let path):
                    self.controlWindow?.workshopPanel.setStatus("Steam 下载组件已就绪（\(path.lastPathComponent)）。", busy: false)
                case .failure(let error):
                    self.controlWindow?.workshopPanel.setStatus("下载组件安装失败：\(error.localizedDescription)", busy: false)
                    let alert = NSAlert()
                    alert.messageText = "Steam 下载组件安装失败"
                    alert.informativeText = error.localizedDescription
                    alert.alertStyle = .warning
                    if let win = self.controlWindow?.window, win.isVisible {
                        alert.beginSheetModal(for: win)
                    } else {
                        alert.runModal()
                    }
                }
            }
        )
    }

    private func installOfficialSteamCmd() {
        controlWindow?.workshopPanel.setStatus("正在下载并安装官方 SteamCMD 组件...", busy: true)
        workshopService.installOfficialSteamCMD(
            logHandler: { [weak self] line in
                self?.controlWindow?.workshopPanel.appendLog(line)
            },
            completion: { [weak self] result in
                guard let self else { return }
                self.refreshWorkshopEnvironmentUI()
                switch result {
                case .success(let path):
                    self.controlWindow?.workshopPanel.setStatus("官方 SteamCMD 已安装就绪（\(path.lastPathComponent)）。", busy: false)
                case .failure(let error):
                    self.controlWindow?.workshopPanel.setStatus("官方 SteamCMD 安装失败：\(error.localizedDescription)", busy: false)
                    let alert = NSAlert()
                    alert.messageText = "官方 SteamCMD 安装失败"
                    alert.informativeText = error.localizedDescription
                    alert.alertStyle = .warning
                    if let win = self.controlWindow?.window, win.isVisible {
                        alert.beginSheetModal(for: win)
                    } else {
                        alert.runModal()
                    }
                }
            }
        )
    }

    private func handleWorkshopLogin(username: String, password: String, guardCode: String, pendingItemIDs: [String]) {
        if !pendingItemIDs.isEmpty {
            startWorkshopDownload(
                itemIDs: pendingItemIDs,
                downloadingItemID: pendingItemIDs.first,
                username: username,
                password: password,
                guardCode: guardCode
            )
            return
        }

        controlWindow?.workshopPanel.setStatus("正在登录并验证 Steam 账号凭证...", busy: true)
        workshopService.verifyAndCacheLogin(
            username: username,
            password: password,
            guardCode: guardCode,
            logHandler: { [weak self] line in
                self?.controlWindow?.workshopPanel.appendLog(line)
            },
            completion: { [weak self] result in
                guard let self else { return }
                self.refreshWorkshopEnvironmentUI()
                switch result {
                case .success:
                    self.controlWindow?.workshopPanel.setStatus("Steam 账号「\(username)」已登录并缓存本地凭证，后续点击壁纸将免密直接下载。", busy: false)
                case .failure(let error):
                    self.controlWindow?.workshopPanel.setStatus("Steam 登录未通过：\(error.localizedDescription)", busy: false)
                    let alert = NSAlert()
                    alert.messageText = "Steam 账号登录未完成"
                    alert.informativeText = error.localizedDescription
                    alert.alertStyle = .warning
                    if let win = self.controlWindow?.window, win.isVisible {
                        alert.beginSheetModal(for: win)
                    } else {
                        alert.runModal()
                    }
                }
            }
        )
    }

    private var currentWorkshopCatalog: [WorkshopCatalogItem] = []

    private func refreshWorkshopDownloadedState(emptyMessage: String? = nil) {
        let availableItems = library.items.filter { library.isVideoFileAvailable($0) }
        let ids = Set(availableItems.compactMap { $0.workshopItemID })
        let titles = Set(availableItems.map { $0.title })
        controlWindow?.workshopPanel.updateCatalog(
            currentWorkshopCatalog,
            downloadedIDs: ids,
            downloadedTitles: titles,
            emptyMessage: emptyMessage
        )
    }

    private func fetchNativeWorkshopCatalog(
        search: String,
        sort: WorkshopSortOption,
        category: WorkshopCategoryTag,
        ageFilter: WorkshopAgeRatingFilter,
        page: Int
    ) {
        if !isWorkshopDownloadActive {
            controlWindow?.workshopPanel.setStatus("正在从 Steam 创意工坊拉取第 \(page) 页（\(category.displayLabel)）...", busy: true)
        }
        workshopService.fetchWorkshopCatalog(
            searchText: search,
            sort: sort,
            category: category,
            ageFilter: ageFilter,
            page: page
        ) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let fetchResult):
                let items = fetchResult.items
                self.currentWorkshopCatalog = items
                if fetchResult.webSessionExpired {
                    self.controlWindow?.workshopPanel.appendLog("[账号] Steam 登录态已过期，请点击右上角账号按钮重新扫码登录。")
                }
                let msg: String?
                if !items.isEmpty {
                    msg = nil
                } else if fetchResult.webSessionExpired {
                    msg = "Steam 登录态已过期，请点击右上角重新扫码登录。"
                } else if ageFilter.includesMature && !self.workshopService.hasUnifiedLogin() {
                    msg = "查看成人级壁纸需要先登录 Steam 账号。\n点击右上角「Steam 登录」扫码一次，即可同时解锁分级列表与壁纸下载。"
                } else if ageFilter.includesMature {
                    msg = "当前筛选第 \(page) 页未匹配到条目。\n请确认你的 Steam 账号商店偏好设置中已勾选允许查看「成人内容 / 仅限成人的色情内容」，或尝试更换筛选条件。"
                } else {
                    msg = "当前筛选第 \(page) 页未匹配到创意工坊条目。"
                }
                self.refreshWorkshopDownloadedState(emptyMessage: msg)
                if !self.isWorkshopDownloadActive {
                    if fetchResult.webSessionExpired {
                        self.controlWindow?.workshopPanel.setStatus("Steam 登录态已过期，请重新扫码登录。", busy: false)
                    } else {
                        self.controlWindow?.workshopPanel.setStatus("已加载「\(category.displayLabel)」第 \(page) 页共 \(items.count) 张壁纸。", busy: false)
                    }
                }
            case .failure(let error):
                self.currentWorkshopCatalog = []
                self.refreshWorkshopDownloadedState(emptyMessage: "拉取工坊列表失败：\(error.localizedDescription)\n可点右上角「工具/导入 → 按工坊链接/ID 下载」或选择本地 431960 文件夹。")
                if !self.isWorkshopDownloadActive {
                    self.controlWindow?.workshopPanel.setStatus("工坊列表拉取失败：\(error.localizedDescription)", busy: false)
                }
            }
        }
    }

    private func startWorkshopDownload(
        itemIDs: [String],
        downloadingItemID: String?,
        username: String,
        password: String?,
        guardCode: String?,
        skipCustomDirCheck: Bool = false
    ) {
        if !skipCustomDirCheck, let issue = workshopService.customDownloadDirectoryIssue() {
            let alert = NSAlert()
            alert.messageText = "自定义壁纸保存目录当前不可用"
            alert.informativeText = """
            \(issue)

            为避免新下载的壁纸与旧壁纸分散保存到不同目录，请先重新授权或更换目录，或恢复默认目录（~/Movies/Mac动态壁纸引擎-工坊壁纸）。
            """
            alert.alertStyle = .warning
            alert.addButton(withTitle: "重新授权/选择目录...")
            alert.addButton(withTitle: "恢复默认目录（~/Movies）并下载")
            alert.addButton(withTitle: "取消")

            let handleChoice: (NSApplication.ModalResponse) -> Void = { [weak self] resp in
                guard let self else { return }
                switch resp {
                case .alertFirstButtonReturn:
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    panel.canCreateDirectories = true
                    panel.allowsMultipleSelection = false
                    if let custom = self.workshopService.settings.customDownloadDirectory, !custom.isEmpty {
                        let parent = URL(fileURLWithPath: custom).deletingLastPathComponent()
                        if FileManager.default.fileExists(atPath: parent.path) {
                            panel.directoryURL = parent
                        }
                    }
                    panel.prompt = "选择并授权此目录"
                    if panel.runModal() == .OK, let picked = panel.url {
                        self.applyCustomDownloadsFolder(picked)
                        self.startWorkshopDownload(
                            itemIDs: itemIDs,
                            downloadingItemID: downloadingItemID,
                            username: username,
                            password: password,
                            guardCode: guardCode,
                            skipCustomDirCheck: true
                        )
                    }
                case .alertSecondButtonReturn:
                    let previousDir = self.workshopService.resolvedDownloadsDirectory()
                    self.workshopService.settings.customDownloadDirectory = nil
                    self.workshopService.saveSettings()
                    let defaultDir = self.workshopService.resolvedDownloadsDirectory()
                    let migratedIDs = self.library.migrateWorkshopVideos(to: defaultDir, fromDirectories: [previousDir])
                    for wid in migratedIDs {
                        self.workshopService.cleanupCachedWorkshopFolder(itemID: wid)
                    }
                    self.refreshWorkshopEnvironmentUI()
                    self.startWorkshopDownload(
                        itemIDs: itemIDs,
                        downloadingItemID: downloadingItemID,
                        username: username,
                        password: password,
                        guardCode: guardCode,
                        skipCustomDirCheck: true
                    )
                default:
                    break
                }
            }
            if let win = controlWindow?.window, win.isVisible {
                alert.beginSheetModal(for: win, completionHandler: handleChoice)
            } else {
                handleChoice(alert.runModal())
            }
            return
        }

        let activeDownloadID = downloadingItemID ?? itemIDs.first
        isWorkshopDownloadActive = true
        controlWindow?.workshopPanel.setStatus("正在下载工坊物品（\(itemIDs.joined(separator: ", "))）...", busy: true, downloadingItemID: activeDownloadID)
        workshopService.ensureReadyAndDownload(
            itemIDs: itemIDs,
            username: username,
            password: password,
            guardCode: guardCode,
            progressHandler: { [weak self] event in
                guard let self, self.isWorkshopDownloadActive else { return }
                switch event.kind {
                case .stage(let statusText, let badgeText):
                    self.controlWindow?.workshopPanel.updateDownloadStage(statusText: statusText, badgeText: badgeText)
                case .percentage(let pct, let statusText):
                    self.controlWindow?.workshopPanel.updateDownloadProgress(percent: pct, statusText: statusText)
                }
            },
            logHandler: { [weak self] line in
                self?.controlWindow?.workshopPanel.appendLog(line)
            },
            completion: { [weak self] result in
                guard let self else { return }
                self.isWorkshopDownloadActive = false
                self.refreshWorkshopEnvironmentUI()
                switch result {
                case .success(let dirs):
                    self.controlWindow?.workshopPanel.appendLog("[完成] 获取到 \(dirs.count) 个工坊物品目录，正在解析 project.json 导入...")
                    self.controlWindow?.workshopPanel.setStatus("下载完成，正在导入并设为当前壁纸...", busy: false)
                    self.handleWorkshopFolderImports(dirs, showAlert: true)
                case .failure(let error):
                    self.controlWindow?.workshopPanel.setStatus("下载失败：\(error.localizedDescription)", busy: false)
                    self.controlWindow?.workshopPanel.appendLog("[失败] \(error.localizedDescription)")
                    let isAuthError: Bool = {
                        if case SteamWorkshopError.authenticationRequired = error { return true }
                        if case SteamWorkshopError.emptyUsername = error { return true }
                        return false
                    }()
                    let alert = NSAlert()
                    alert.informativeText = error.localizedDescription
                    alert.alertStyle = .warning
                    let handleChoice: (NSApplication.ModalResponse) -> Void
                    if isAuthError {
                        alert.messageText = "Steam 登录凭证需要验证"
                        alert.addButton(withTitle: "打开 Steam 扫码登录")
                        alert.addButton(withTitle: "关闭")
                        handleChoice = { [weak self] resp in
                            if resp == .alertFirstButtonReturn {
                                self?.openSteamQRLoginWindow(pendingItemIDs: itemIDs)
                            }
                        }
                    } else {
                        alert.messageText = "Steam 创意工坊下载未完成"
                        alert.addButton(withTitle: "重试下载")
                        alert.addButton(withTitle: "切换/重登账号")
                        alert.addButton(withTitle: "关闭")
                        handleChoice = { [weak self] resp in
                            guard let self else { return }
                            if resp == .alertFirstButtonReturn {
                                let retryUser = self.workshopService.unifiedSession?.accountName
                                    ?? self.workshopService.settings.steamUsername.trimmingCharacters(in: .whitespacesAndNewlines)
                                let fallbackUser = retryUser.isEmpty ? username : retryUser
                                self.startWorkshopDownload(
                                    itemIDs: itemIDs,
                                    downloadingItemID: activeDownloadID,
                                    username: fallbackUser,
                                    password: nil,
                                    guardCode: nil
                                )
                            } else if resp == .alertSecondButtonReturn {
                                self.openSteamQRLoginWindow(pendingItemIDs: itemIDs)
                            }
                        }
                    }
                    if let win = self.controlWindow?.window, win.isVisible {
                        alert.beginSheetModal(for: win, completionHandler: handleChoice)
                    } else {
                        handleChoice(alert.runModal())
                    }
                }
            }
        )
    }

    private func autoDetectLocalSteamWorkshopDownloads() {
        guard !isWorkshopDownloadActive else { return }
        let fm = FileManager.default
        let localDir = workshopService.defaultLocalWorkshopDirectory()
        guard fm.fileExists(atPath: localDir.path) else { return }

        let dirValues = try? localDir.resourceValues(forKeys: [.contentModificationDateKey])
        let modDate = dirValues?.contentModificationDate
        if let modDate, let lastMod = lastLocalWorkshopDirModDate, modDate == lastMod {
            return
        }

        guard let children = try? fm.contentsOfDirectory(
            at: localDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        let existingIDs = Set(library.items.compactMap { $0.workshopItemID })
        var readyDirs: [URL] = []
        var hasPendingDownload = false

        for subDir in children {
            let isDir = (try? subDir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir else { continue }
            let folderID = subDir.lastPathComponent
            guard folderID.count >= 4, folderID.allSatisfy({ $0.isASCII && $0.isNumber }) else { continue }
            if autoScannedLocalWorkshopFolders.contains(folderID) || existingIDs.contains(folderID) {
                autoScannedLocalWorkshopFolders.insert(folderID)
                continue
            }

            if SteamWorkshopService.isCompleteVideoWorkshopPackage(at: subDir) {
                autoScannedLocalWorkshopFolders.insert(folderID)
                readyDirs.append(subDir)
                continue
            }

            let manifestURL = subDir.appendingPathComponent("project.json")
            if let data = try? Data(contentsOf: manifestURL),
               let manifest = try? JSONDecoder().decode(WorkshopProjectManifest.self, from: data) {
                let typeLower = (manifest.type ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let ext = URL(fileURLWithPath: (manifest.file ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
                    .pathExtension.lowercased()
                if (!typeLower.isEmpty && typeLower != "video") || !["mp4", "mov", "m4v"].contains(ext) {
                    autoScannedLocalWorkshopFolders.insert(folderID)
                    continue
                }
            }
            hasPendingDownload = true
        }

        lastLocalWorkshopDirModDate = hasPendingDownload ? nil : modDate

        if !readyDirs.isEmpty {
            let importedReport = workshopService.scanAndImportWorkshopFolders(urls: readyDirs, into: library)
            if !importedReport.importedItems.isEmpty {
                controlWindow?.workshopPanel.appendLog("[自动导入] 检测到本机 Steam 下载的工坊壁纸：\(importedReport.summaryText)")
                controlWindow?.workshopPanel.setStatus("已自动导入本机 Steam 下载的工坊壁纸：\(importedReport.importedItems.map(\.title).joined(separator: "、"))", busy: false)
                refreshWorkshopDownloadedState()
                if let firstImported = importedReport.importedItems.first {
                    let targetDisplay = controlWindow?.galleryPanel.selectedTargetDisplayKey()
                    activateWallpaper(firstImported, targetDisplayKey: targetDisplay)
                }
            }
        }
    }

    private func scanDefaultLocalWorkshop431960() {
        let localDir = workshopService.defaultLocalWorkshopDirectory()
        let cacheDir = workshopService.workshopCacheDirectory.appendingPathComponent("steamapps/workshop/content/\(SteamWorkshopService.workshopAppID)", isDirectory: true)
        var scanTargets: [URL] = []
        if FileManager.default.fileExists(atPath: cacheDir.path) {
            scanTargets.append(cacheDir)
        }
        if FileManager.default.fileExists(atPath: localDir.path) {
            scanTargets.append(localDir)
        }
        guard !scanTargets.isEmpty else {
            let msg = "未在本地发现已下载的 431960 目录，请先使用上方 SteamCMD 下载，或点击“选择工坊文件夹...”手动导入。"
            controlWindow?.workshopPanel.appendLog("[提示] \(msg)")
            let alert = NSAlert()
            alert.messageText = "未找到本地 431960 工坊目录"
            alert.informativeText = msg
            if let win = controlWindow?.window, win.isVisible {
                alert.beginSheetModal(for: win)
            } else {
                alert.runModal()
            }
            return
        }
        handleWorkshopFolderImports(scanTargets, showAlert: true)
    }

    private func handleWorkshopFolderImports(_ urls: [URL], showAlert: Bool) {
        let report = workshopService.scanAndImportWorkshopFolders(urls: urls, into: library)
        controlWindow?.workshopPanel.appendLog("[导入] \(report.summaryText)")
        controlWindow?.workshopPanel.setStatus(report.summaryText, busy: false)
        refreshWorkshopDownloadedState()
        if let firstImported = report.importedItems.first {
            let targetDisplay = controlWindow?.galleryPanel.selectedTargetDisplayKey()
            activateWallpaper(firstImported, targetDisplayKey: targetDisplay)
        } else {
            reloadGalleryPanel()
        }
        if showAlert {
            let alert = NSAlert()
            alert.messageText = "创意工坊壁纸包导入完成"
            alert.informativeText = report.summaryText
            alert.alertStyle = .informational
            if let win = controlWindow?.window, win.isVisible {
                alert.beginSheetModal(for: win)
            } else {
                alert.runModal()
            }
        }
    }

    private func refreshTelemetry() {
        let mem = resourceMonitor.memoryFootprintMB()
        let cpu = resourceMonitor.sampleCpuPercent()
        resourceMonitor.recordSample(memoryMB: mem.physFootprintMB, cpuPercent: cpu)

        let pwr = resourceMonitor.powerSourceStatus()
        let gov = powerGovernor.latestEvaluation()
        let displays = DesktopWindowManager.currentDisplays()
        let resolvedTitles = Set(displays.compactMap { library.wallpaper(forDisplayKey: $0.key)?.title })
        let active = mainDisplayWallpaper()
        let displayTitle: String
        if resolvedTitles.count > 1 {
            displayTitle = "多屏独立 (\(displays.count) 屏)"
        } else {
            displayTitle = active?.title ?? "未选择壁纸"
        }

        let snap = TelemetrySnapshot(
            memoryMB: mem.physFootprintMB,
            residentMB: mem.residentMB,
            cpuPercent: cpu,
            effectiveFPS: active != nil ? gov.evaluation.effectiveFPS : 0,
            screenCount: windowManager.screenCount(),
            governorState: gov.evaluation.state,
            stateReason: active != nil ? gov.evaluation.reason : "当前未选择视频壁纸（待机中）",
            activeWallpaperTitle: displayTitle,
            activeRendererKind: active?.kind.displayLabel ?? "待机",
            onBattery: pwr.onBattery,
            lowPowerMode: pwr.lowPowerMode,
            occlusionRatio: gov.occlusionRatio,
            timestamp: Date()
        )

        let ecoActive = library.settings.powerPolicy.targetFPS <= 15 && library.settings.powerPolicy.resolutionScale <= 0.55
        controlWindow?.updateFooterTelemetry(snap, manualPaused: powerGovernor.isManualPaused())
        controlWindow?.performancePanel.updateTelemetry(snap, samples: resourceMonitor.historySamples())
        statusBar?.updateTelemetry(snap, manualPaused: powerGovernor.isManualPaused(), ecoActive: ecoActive)
    }
}

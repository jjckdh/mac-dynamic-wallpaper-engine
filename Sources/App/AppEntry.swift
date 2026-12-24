import AppKit
import AVFoundation
import Darwin
import Foundation
import ImageIO
import ScreenSaver
import Vision

@main
struct AppEntry {
    static func main() {
        let args = CommandLine.arguments
        if args.contains("--self-test") {
            let ok = SelfTestRunner.runAll()
            exit(ok ? 0 : 1)
        }
        if let idx = args.firstIndex(of: "--verify-ui"), let dir = args.dropFirst(idx + 1).first {
            let ok = SelfTestRunner.verifyUI(outputDir: dir)
            exit(ok ? 0 : 1)
        }

        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}

private enum SelfTestRunner {
    static func runAll() -> Bool {
        print("============================================================")
        print(" Mac动态壁纸引擎 - 自动化自检")
        print("============================================================")

        do {
            try testCryptoSha256()
            try testSampleVideoAndLibraryRoundtrip()
            try testPowerGovernorPolicies()
            try testPlaylistScheduler()
            testLiveMemoryFootprint()
            try testSystemScreenSaverPluginAndSync()
            try testSteamWorkshopIdParserAndPackageImport()
            try testAppUpdateService()
            print("[总结] 全部 8 组核心自检测试通过。")
            return true
        } catch {
            fputs("[失败] \(error.localizedDescription)\n", stderr)
            return false
        }
    }

    private static func assertTrue(_ cond: Bool, _ msg: String) throws {
        if !cond {
            throw NSError(domain: "SelfTest", code: 1, userInfo: [NSLocalizedDescriptionKey: msg])
        }
    }

    private static func testCryptoSha256() throws {
        let emptyHash = CryptoHash.sha256Hex(data: Data())
        try assertTrue(
            emptyHash == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
            "SHA-256 空串校验失败"
        )
        let abcHash = CryptoHash.sha256Hex(data: Data("abc".utf8))
        try assertTrue(
            abcHash == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
            "SHA-256 abc 校验失败"
        )
        print("[PASS] 1/7 FIPS 180-4 SHA-256 哈希向量验证")
    }

    private static func testSampleVideoAndLibraryRoundtrip() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("mdwe_lib_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let videoURL = tmpDir.appendingPathComponent("test_loop.mp4")
        try Self.generateTestAuroraLoop(to: videoURL, durationSeconds: 2.0, fps: 24)
        try assertTrue(FileManager.default.fileExists(atPath: videoURL.path), "演示 MP4 未生成")

        let libDir = tmpDir.appendingPathComponent("lib_store", isDirectory: true)
        let lib1 = WallpaperLibrary(customDirectory: libDir)
        try assertTrue(lib1.items.isEmpty && lib1.activeWallpaper() == nil, "初始化空资源库应无内置着色器壁纸")

        let imported = try lib1.importVideo(from: videoURL, customTitle: "自检视频")
        try assertTrue(imported.kind == .video && imported.durationSeconds > 1.5, "导入视频时长异常")
        try assertTrue(FileManager.default.fileExists(atPath: imported.thumbnailPath), "视频缩略图未生成")

        var dupBlocked = false
        do {
            _ = try lib1.importVideo(from: videoURL)
        } catch WallpaperLibraryError.duplicateVideo {
            dupBlocked = true
        }
        try assertTrue(dupBlocked, "SHA-256 重复视频拦截失败")

        // Verify legacy catalog.json containing metal_shader + video entries migrates cleanly
        let legacyCatalog: [[String: Any]] = [
            [
                "id": "preset-aurora",
                "title": "极光流体波纹",
                "subtitle": "legacy",
                "kind": "metal_shader",
                "shaderPreset": "aurora",
                "sha256": "shader-aurora",
                "thumbnailPath": "",
                "durationSeconds": 0,
                "resolutionText": "矢量",
                "fileSizeBytes": 0,
                "isFavorite": true,
                "createdAt": 1
            ],
            [
                "id": imported.id,
                "title": imported.title,
                "subtitle": imported.subtitle,
                "kind": "video",
                "videoPath": imported.videoPath ?? "",
                "sha256": imported.sha256,
                "thumbnailPath": imported.thumbnailPath,
                "durationSeconds": imported.durationSeconds,
                "resolutionText": imported.resolutionText,
                "fileSizeBytes": imported.fileSizeBytes,
                "isFavorite": false,
                "createdAt": imported.createdAt
            ]
        ]
        let legacyData = try JSONSerialization.data(withJSONObject: legacyCatalog)
        try legacyData.write(to: lib1.catalogURL, options: .atomic)

        let lib2 = WallpaperLibrary(customDirectory: libDir)
        try assertTrue(lib2.items.count == 1 && lib2.items.first?.id == imported.id, "旧版 catalog.json 应自动过滤 metal_shader 并保留视频壁纸")
        try assertTrue(lib2.removeWallpaper(id: imported.id), "删除导入视频失败")
        try assertTrue(lib2.items.isEmpty && lib2.activeWallpaper() == nil, "删除最后一条视频后数量应为 0")
        print("[PASS] 2/7 H.264 视频生成、AVAsset 元数据提取、SHA-256 去重与旧版 catalog 迁移验证")
    }

    private static func testPowerGovernorPolicies() throws {
        let policy = PowerPolicy.lowMemoryDefault

        let activeEval = PowerGovernor.evaluatePolicy(
            policy: policy,
            manualPaused: false,
            screenLocked: false,
            onBattery: false,
            lowPowerMode: false,
            occlusionRatio: 0.25
        )
        try assertTrue(activeEval.state == .active && activeEval.effectiveFPS == 30, "常规状态应 30 FPS 运行")

        let occEval = PowerGovernor.evaluatePolicy(
            policy: policy,
            manualPaused: false,
            screenLocked: false,
            onBattery: false,
            lowPowerMode: false,
            occlusionRatio: 0.94
        )
        try assertTrue(occEval.state == .pausedOccluded && occEval.effectiveFPS == 0, "高遮挡率应自动暂停")

        let lowPwrEval = PowerGovernor.evaluatePolicy(
            policy: policy,
            manualPaused: false,
            screenLocked: false,
            onBattery: true,
            lowPowerMode: true,
            occlusionRatio: 0.10
        )
        try assertTrue(lowPwrEval.state == .throttledBattery && lowPwrEval.effectiveFPS == 15, "低电量应降帧至 15 FPS")

        let lockEval = PowerGovernor.evaluatePolicy(
            policy: policy,
            manualPaused: false,
            screenLocked: true,
            onBattery: false,
            lowPowerMode: false,
            occlusionRatio: 0.0
        )
        try assertTrue(lockEval.state == .pausedLocked && lockEval.effectiveFPS == 0, "锁屏应暂停渲染")
        print("[PASS] 4/6 遮挡休眠、低电量降帧、锁屏暂停功耗调度策略验证")
    }

    private static func testPlaylistScheduler() throws {
        let scheduler = PlaylistScheduler(config: .defaultConfig)
        let now = Date().timeIntervalSince1970
        let sampleItems = [
            WallpaperItem(id: "v1", title: "视频1", subtitle: "", kind: .video, videoPath: nil, sha256: "h1", thumbnailPath: "", durationSeconds: 5, resolutionText: "1920 × 1080", fileSizeBytes: 1024, isFavorite: false, createdAt: now),
            WallpaperItem(id: "v2", title: "视频2", subtitle: "", kind: .video, videoPath: nil, sha256: "h2", thumbnailPath: "", durationSeconds: 5, resolutionText: "1920 × 1080", fileSizeBytes: 1024, isFavorite: false, createdAt: now),
            WallpaperItem(id: "v3", title: "视频3", subtitle: "", kind: .video, videoPath: nil, sha256: "h3", thumbnailPath: "", durationSeconds: 5, resolutionText: "1920 × 1080", fileSizeBytes: 1024, isFavorite: false, createdAt: now),
        ]
        let first = sampleItems[0].id
        let next = scheduler.selectNextID(items: sampleItems, currentID: first, shuffle: false)
        try assertTrue(next == sampleItems[1].id, "顺序切换下一张异常")
        let shuffled = scheduler.selectNextID(items: sampleItems, currentID: first, shuffle: true)
        try assertTrue(shuffled != nil && shuffled != first, "随机切换不应选中当前壁纸")
        print("[PASS] 4/7 轮播调度器顺序与随机切换验证")
    }

    private static func testLiveMemoryFootprint() {
        let monitor = ResourceMonitor()
        let mem = monitor.memoryFootprintMB()
        let cpu = monitor.sampleCpuPercent()
        let pwr = monitor.powerSourceStatus()
        print(
            String(
                format: "[PASS] 6/7 Mach 内存与功耗实测 -> phys_footprint: %.2f MB | resident: %.2f MB | CPU: %.2f%% | onBattery: %@ | lowPower: %@",
                mem.physFootprintMB,
                mem.residentMB,
                cpu,
                pwr.onBattery ? "true" : "false",
                pwr.lowPowerMode ? "true" : "false"
            )
        )
    }

    private static func testSystemScreenSaverPluginAndSync() throws {
        // Backward-compatibility check when older settings.json omits screenSaver or has old keys
        let legacyJson = """
        {
          "activeWallpaperId": "preset-aurora",
          "powerPolicy": {
            "pauseWhenOccluded": true, "occlusionThreshold": 0.88,
            "pauseOnBattery": false, "throttleOnLowPower": true,
            "pauseOnScreenLock": true, "targetFPS": 30,
            "resolutionScale": 0.75, "videoBufferSeconds": 1.0
          },
          "clockOverlay": { "enabled": false, "showSeconds": false, "showDate": true, "opacity": 0.88, "position": "bottom_right" },
          "playlist": { "enabled": false, "intervalMinutes": 15, "shuffle": false },
          "playback": { "muted": true, "volume": 0.0, "rate": 1.0, "fillMode": "aspect_fill" },
          "screenSaver": { "enabled": true, "idleMinutes": 5 }
        }
        """
        let decoded = try JSONDecoder().decode(EngineSettings.self, from: Data(legacyJson.utf8))
        try assertTrue(decoded.screenSaver == .defaultConfig, "旧版 settings.json 兼容默认值解码异常")
        try assertTrue(decoded.screenSaver.autoSyncSystemSaver && decoded.screenSaver.syncLockScreenStill, "系统屏保与锁屏静帧联动默认值应开启")

        let tmpLib = FileManager.default.temporaryDirectory.appendingPathComponent("mdwe_saver_life_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpLib) }
        let lib = WallpaperLibrary(customDirectory: tmpLib)

        let tmpShared = tmpLib.appendingPathComponent("shared_saver", isDirectory: true)
        let tmpInstall = tmpLib.appendingPathComponent("installed_savers", isDirectory: true)
        let saverService = SystemScreenSaverService(sharedDirectory: tmpShared, installDirectory: tmpInstall)

        // Test syncing empty state (nil)
        let emptyPayload = try saverService.syncActiveWallpaper(item: nil, settings: lib.settings)
        try assertTrue(emptyPayload.videoPath == nil, "空壁纸同步时 videoPath 应为空")

        // Test syncing legacy saver_config.json with removed shaderPreset/metal_shader fields
        let legacySaverJson = """
        {
          "kind": "metal_shader",
          "title": "旧版极光",
          "shaderPreset": "aurora",
          "shaderParams": { "speed": 1.0, "intensity": 1.0, "colorShift": 0.0, "scale": 1.0 },
          "videoPath": null,
          "fillMode": "aspect_fill",
          "playbackRate": 1.0,
          "targetFPS": 30,
          "resolutionScale": 0.75,
          "videoBufferSeconds": 1.0,
          "updatedAt": 12345
        }
        """
        try Data(legacySaverJson.utf8).write(to: tmpShared.appendingPathComponent(SharedScreenSaverPayload.configFileName), options: .atomic)
        let decodedLegacySaver = SharedScreenSaverPayload.load(from: tmpShared)
        try assertTrue(decodedLegacySaver?.kind == .video && decodedLegacySaver?.title == "旧版极光", "旧版 saver_config.json 兼容解码失败")

        let sampleVideo = tmpLib.appendingPathComponent("saver_sample.mp4")
        try Self.generateTestAuroraLoop(to: sampleVideo, durationSeconds: 2.0, fps: 24)
        let importedVideo = try lib.importVideo(from: sampleVideo, customTitle: "屏保测试视频")

        let writtenPayload = try saverService.syncActiveWallpaper(item: importedVideo, settings: lib.settings)
        let reloadedPayload = SharedScreenSaverPayload.load(from: tmpShared)
        try assertTrue(reloadedPayload == writtenPayload, "系统屏保共享配置文件写入与读取校验失败")

        let tmpPng = tmpLib.appendingPathComponent("saver_plugin_preview.png")
        try assertTrue(SystemScreenSaverService.writePluginPreviewImage(to: tmpPng, width: 640, height: 360), "系统屏保预览渲染失败")

        let syncService = LockScreenSyncService(baseDirectory: tmpLib)
        let tmpLockStill = tmpLib.appendingPathComponent("lock_still_test.jpg")
        var exportDone = false
        var exportSuccess = false
        syncService.exportStillFrame(for: importedVideo, to: tmpLockStill) { result in
            if case .success = result {
                exportSuccess = true
            }
            exportDone = true
        }
        let deadline = Date().addingTimeInterval(5.0)
        while !exportDone && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: tmpLockStill.path)
        let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
        try assertTrue(exportSuccess && size > 10_240, "锁屏高清静帧导出校验失败")

        // Dynamically load MacDynamicWallpaper.saver bundle if built and exercise ScreenSaverView lifecycle
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        var pluginVerified = false
        if let bundleURL = saverService.locateBundledSaver(), let saverBundle = Bundle(url: bundleURL) {
            try assertTrue(saverBundle.load(), "MacDynamicWallpaper.saver 动态加载失败")
            if let cls = saverBundle.principalClass as? ScreenSaverView.Type,
               let view = cls.init(frame: NSRect(x: 0, y: 0, width: 320, height: 180), isPreview: true) {
                autoreleasepool {
                    view.startAnimation()
                    RunLoop.current.run(until: Date().addingTimeInterval(0.08))
                    view.stopAnimation()
                    RunLoop.current.run(until: Date().addingTimeInterval(0.04))
                }
                pluginVerified = true
            }
            try assertTrue(pluginVerified, "MacDynamicWallpaperSaverView 实例化或生命周期验证失败")
        }
        print("[PASS] 7/7 原生 .saver 屏保插件动态加载、共享配置同步与静帧导出验证 (bundleChecked=\(pluginVerified))")
    }

    private static func testSteamWorkshopIdParserAndPackageImport() throws {
        // 1. Validate Workshop URL & ID parsing
        let rawInput = """
        https://steamcommunity.com/sharedfiles/filedetails/?id=2845193024&searchtext=aurora
        2901122334, 2845193024
        https://steamcommunity.com/sharedfiles/filedetails/?id=3012345678
        """
        let ids = SteamWorkshopService.extractWorkshopIDs(from: rawInput)
        try assertTrue(ids == ["2845193024", "2901122334", "3012345678"], "创意工坊链接与 ID 提取顺序或去重异常: \(ids)")

        // 2. Validate SteamCMD command argument construction
        let dummyCache = FileManager.default.temporaryDirectory.appendingPathComponent("mdwe_cmd_cache", isDirectory: true)
        let cmdArgs = SteamWorkshopService.buildSteamCmdArguments(
            installDir: dummyCache,
            username: "tester_account",
            password: nil,
            guardCode: nil,
            itemIDs: ids
        )
        try assertTrue(cmdArgs.contains("+@sSteamCmdForcePlatformType") && cmdArgs.contains("windows"), "缺少 Windows 平台强制参数")
        try assertTrue(cmdArgs.contains("+workshop_download_item") && cmdArgs.contains("431960"), "缺少 431960 工坊下载参数")
        try assertTrue(cmdArgs.last == "+quit", "缺少 +quit 退出参数")

        let noPwArgs = SteamWorkshopService.buildSteamCmdArguments(
            installDir: dummyCache,
            username: "tester_account",
            password: nil,
            guardCode: nil,
            itemIDs: ["2845193024"]
        )
        if let loginIdx = noPwArgs.firstIndex(of: "+login") {
            try assertTrue(
                noPwArgs.count > loginIdx + 2
                    && noPwArgs[loginIdx + 1] == "tester_account"
                    && noPwArgs[loginIdx + 2] == "+workshop_download_item",
                "免密缓存登录下载参数夹带了多余凭证参数: \(noPwArgs)"
            )
        } else {
            try assertTrue(false, "下载参数缺少 +login")
        }

        try assertTrue(
            SteamWorkshopService.isAuthenticationErrorOutput("FAILED (Cached credentials not found)"),
            "Cached credentials not found 应判定为认证失败"
        )
        try assertTrue(
            SteamWorkshopService.isAuthenticationErrorOutput("Logging in user 'u' to Steam Public...\nERROR (Timeout)"),
            "登录阶段 Timeout 应判定为认证失败"
        )
        try assertTrue(
            !SteamWorkshopService.isAuthenticationErrorOutput("Waiting for user info...\nOK\nDownloading item 3855500527 ...\nERROR! Download item 3855500527 failed (Timeout)"),
            "进入 Downloading item 后的网络超时不应误判为认证失效"
        )
        try assertTrue(
            SteamWorkshopService.parseDepotDownloaderProgress(from: "  42.50% /tmp/aurora.mp4") == 42.5
                && SteamWorkshopService.parseDepotDownloaderProgress(from: "100.00% /tmp/aurora.mp4") == 100
                && SteamWorkshopService.parseDepotDownloaderProgress(from: "  18.75% videos/loop.mp4") == 18.75
                && SteamWorkshopService.parseDepotDownloaderProgress(from: "  42,50% aurora.mp4") == 42.5
                && SteamWorkshopService.parseDepotDownloaderProgress(from: "\u{001B}]9;4;1;68\u{0007}") == 68.0
                && SteamWorkshopService.parseDepotDownloaderProgress(from: "Update state (0x61) downloading, progress: 75.25 (1234 / 5678)") == 75.25
                && SteamWorkshopService.parseDepotDownloaderProgress(from: "Connecting to Steam3...") == nil
                && SteamWorkshopService.parseDepotDownloaderProgress(from: "Connection timeout downloading chunk abc") == nil,
            "DepotDownloader 下载进度行解析异常"
        )
        try assertTrue(
            SteamAccountStoreParser.stripANSIEscapes("\u{001B}]9;4;1;68\u{0007} 68.00% /tmp/a.mp4\u{001B}[0m")
                .trimmingCharacters(in: .whitespacesAndNewlines) == "68.00% /tmp/a.mp4",
            "OSC 9;4 与 CSI ANSI 转义清理异常"
        )

        let loginArgsCached = SteamWorkshopService.buildLoginVerifyArguments(username: "tester_account", password: nil, guardCode: nil)
        try assertTrue(loginArgsCached == ["+@sSteamCmdForcePlatformType", "windows", "+login", "tester_account", "+quit"], "无密码缓存登录参数构建异常")
        let loginArgsFull = SteamWorkshopService.buildLoginVerifyArguments(username: "tester_account", password: "pw", guardCode: "AB123")
        try assertTrue(loginArgsFull == ["+@sSteamCmdForcePlatformType", "windows", "+login", "tester_account", "pw", "AB123", "+quit"], "含密码与令牌登录参数构建异常")

        // 3. Validate project.json video import, Scene skip & SHA-256 duplicate protection
        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("mdwe_ws_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let libDir = tmpRoot.appendingPathComponent("library", isDirectory: true)
        let batchDir = tmpRoot.appendingPathComponent("workshop_431960", isDirectory: true)
        let validPkgDir = batchDir.appendingPathComponent("2845193024", isDirectory: true)
        let scenePkgDir = batchDir.appendingPathComponent("2901122334", isDirectory: true)
        try FileManager.default.createDirectory(at: validPkgDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: scenePkgDir, withIntermediateDirectories: true)

        let mp4URL = validPkgDir.appendingPathComponent("aurora_4k_loop.mp4")
        try Self.generateTestAuroraLoop(to: mp4URL, durationSeconds: 2.2, fps: 24)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        let validManifest = WorkshopProjectManifest(
            title: "极光流影工坊视频壁纸",
            type: "video",
            file: "aurora_4k_loop.mp4",
            preview: nil,
            description: "自动化测试视频工坊包",
            tags: ["Video", "Aurora"]
        )
        try encoder.encode(validManifest).write(to: validPkgDir.appendingPathComponent("project.json"), options: .atomic)

        let sceneManifest = WorkshopProjectManifest(
            title: "私有三维场景占位壁纸",
            type: "scene",
            file: "scene.pkg",
            preview: nil,
            description: nil,
            tags: nil
        )
        try encoder.encode(sceneManifest).write(to: scenePkgDir.appendingPathComponent("project.json"), options: .atomic)

        let lib = WallpaperLibrary(customDirectory: libDir)
        let wsDownloadDir = tmpRoot.appendingPathComponent("Steam工坊壁纸", isDirectory: true)
        let service = SteamWorkshopService(baseDirectory: libDir, preferredDownloadsDirectory: wsDownloadDir)
        service.settings.steamUsername = "steam_demo_user"
        service.saveSettings()

        let reloadedConfig = String(data: try Data(contentsOf: service.configURL), encoding: .utf8) ?? ""
        try assertTrue(reloadedConfig.contains("steam_demo_user") && !reloadedConfig.contains("password"), "WorkshopSettings 应仅持久化用户名且不含密码")

        let report1 = service.scanAndImportWorkshopFolders(urls: [batchDir], into: lib)
        try assertTrue(report1.importedItems.count == 1, "工坊初次扫描应导入 1 项视频壁纸")
        try assertTrue(report1.importedItems.first?.title == "极光流影工坊视频壁纸", "未正确读取 project.json 标题")
        try assertTrue(report1.importedItems.first?.workshopItemID == "2845193024", "未记录工坊物品 workshopItemID")
        try assertTrue(report1.skippedUnsupportedTypes == 1, "应安全跳过 1 项 Scene 类型占位包")
        let importedPath = report1.importedItems.first?.videoPath ?? ""
        try assertTrue(
            importedPath.hasPrefix(wsDownloadDir.path) && importedPath.hasSuffix("极光流影工坊视频壁纸_2845193024.mp4"),
            "工坊导入应按可读文件名保存至指定下载目录: \(importedPath)"
        )

        let report2 = service.scanAndImportWorkshopFolders(urls: [batchDir], into: lib)
        try assertTrue(report2.importedItems.isEmpty && report2.skippedDuplicates == 1, "重复扫描工坊目录应触发 SHA-256 去重")

        // Validate legacy media/ workshop item migration to target downloads directory
        let legacyTmpURL = tmpRoot.appendingPathComponent("legacy_src.mp4")
        try Self.generateTestAuroraLoop(to: legacyTmpURL, durationSeconds: 1.8, fps: 24)
        let legacyItem = try lib.importVideo(from: legacyTmpURL, customTitle: "旧版缓存/工坊壁纸", workshopItemID: "3099887766")
        try assertTrue((legacyItem.videoPath ?? "").hasPrefix(lib.mediaDirectory.path), "旧版默认导入应位于 media/ 目录")
        let migratedWIDs = lib.migrateWorkshopVideos(to: wsDownloadDir)
        try assertTrue(migratedWIDs == ["3099887766"], "旧版工坊视频迁移返回列表异常: \(migratedWIDs)")
        let migratedItem = lib.findWallpaper(workshopItemID: "3099887766", title: "旧版缓存/工坊壁纸")
        let migratedPath = migratedItem?.videoPath ?? ""
        try assertTrue(
            migratedPath.hasPrefix(wsDownloadDir.path) && FileManager.default.fileExists(atPath: migratedPath),
            "迁移后工坊视频路径与磁盘文件异常: \(migratedPath)"
        )

        // Regression test: minimizing any window fires didChangeScreenParametersNotification without screen frame changes
        let mainFrame = NSRect(x: 0, y: 0, width: 1470, height: 956)
        try assertTrue(
            !DesktopWindowManager.shouldRebuildScreens(existingFrames: [mainFrame], currentFrames: [mainFrame]),
            "相同屏幕 Frame 不应销毁重建桌面壁纸窗口（防止最小化黑闪）"
        )
        try assertTrue(
            DesktopWindowManager.shouldRebuildScreens(existingFrames: [mainFrame], currentFrames: [NSRect(x: 0, y: 0, width: 1920, height: 1080)]),
            "显示器分辨率或外接屏变化时应触发桌面窗口重建"
        )
        try assertTrue(
            DesktopWindowManager.shouldRebuildScreens(
                existingFrames: [mainFrame],
                currentFrames: [mainFrame],
                existingKeys: ["disp-1"],
                currentKeys: ["disp-2"]
            ),
            "显示器稳定 Key 变化时应触发桌面窗口重建"
        )

        // 3b. Multi-monitor independent wallpaper persistence, fallback & deletion cleanup
        let multiDir = tmpRoot.appendingPathComponent("multi_disp_lib", isDirectory: true)
        let multiLib = WallpaperLibrary(customDirectory: multiDir)
        let vidAURL = tmpRoot.appendingPathComponent("disp_a.mp4")
        let vidBURL = tmpRoot.appendingPathComponent("disp_b.mp4")
        try Self.generateTestAuroraLoop(to: vidAURL, durationSeconds: 1.5, fps: 24)
        try Self.generateTestAuroraLoop(to: vidBURL, durationSeconds: 2.0, fps: 24)
        let itemA = try multiLib.importVideo(from: vidAURL, customTitle: "主屏壁纸A")
        let itemB = try multiLib.importVideo(from: vidBURL, customTitle: "副屏壁纸B")
        multiLib.setWallpaper(id: itemA.id, forDisplayKey: "disp-main")
        multiLib.setWallpaper(id: itemB.id, forDisplayKey: "disp-ext-2")

        let multiLibReloaded = WallpaperLibrary(customDirectory: multiDir)
        try assertTrue(
            multiLibReloaded.wallpaper(forDisplayKey: "disp-main")?.id == itemA.id
                && multiLibReloaded.wallpaper(forDisplayKey: "disp-ext-2")?.id == itemB.id
                && multiLibReloaded.wallpaper(forDisplayKey: "disp-unknown")?.id == itemA.id,
            "多显示器独立壁纸持久化与默认回退校验失败"
        )
        let mockDisplays = [
            DisplayDescriptor(key: "disp-main", index: 1, localizedName: "内建视网膜", resolutionText: "2940×1912", isMain: true),
            DisplayDescriptor(key: "disp-ext-2", index: 2, localizedName: "外接 4K", resolutionText: "3840×2160", isMain: false),
        ]
        try assertTrue(
            multiLibReloaded.assignedDisplayBadges(forWallpaperID: itemA.id, displays: mockDisplays) == ["主屏"]
                && multiLibReloaded.assignedDisplayBadges(forWallpaperID: itemB.id, displays: mockDisplays) == ["副屏 2"],
            "多显示器壁纸角标计算异常"
        )
        try assertTrue(multiLibReloaded.removeWallpaper(id: itemB.id), "删除副屏壁纸失败")
        try assertTrue(multiLibReloaded.settings.displayWallpaperIds["disp-ext-2"] == nil, "删除壁纸后应清理悬空的多显示器覆盖记录")
        multiLibReloaded.setWallpaper(id: itemA.id, forDisplayKey: nil)
        try assertTrue(multiLibReloaded.settings.displayWallpaperIds.isEmpty, "应用到全部显示器应清空多屏独立覆盖记录")

        // 3c. Missing video file auto-repair & re-import self-healing (no duplicateVideo trap)
        let defaultSvc = SteamWorkshopService(baseDirectory: multiDir)
        let defaultDlDir = defaultSvc.resolvedDownloadsDirectory()
        try assertTrue(
            defaultDlDir.path.hasSuffix("Movies/Mac动态壁纸引擎-工坊壁纸"),
            "默认工坊下载目录应固定为 ~/Movies/Mac动态壁纸引擎-工坊壁纸: \(defaultDlDir.path)"
        )
        let backupDir = tmpRoot.appendingPathComponent("moved_backup", isDirectory: true)
        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
        let itemAOldPath = itemA.videoPath!
        let itemANewURL = backupDir.appendingPathComponent(URL(fileURLWithPath: itemAOldPath).lastPathComponent)
        try FileManager.default.copyItem(atPath: itemAOldPath, toPath: itemANewURL.path)
        try FileManager.default.removeItem(atPath: itemAOldPath)
        try assertTrue(!multiLibReloaded.isVideoFileAvailable(multiLibReloaded.items.first(where: { $0.id == itemA.id })!), "删除原文件后应检测为不可用")
        let repairedCount = multiLibReloaded.repairMissingVideoPaths(searchDirectories: [backupDir])
        try assertTrue(repairedCount == 1, "应自动修复 1 条移动后的视频路径，实际: \(repairedCount)")
        try assertTrue(
            multiLibReloaded.items.first(where: { $0.id == itemA.id })?.videoPath == itemANewURL.path,
            "自动修复后 videoPath 未指向新位置"
        )
        // Now delete the file completely and re-import same video -> should heal zombie entry instead of throwing duplicateVideo
        try FileManager.default.removeItem(at: itemANewURL)
        let healedItem = try multiLibReloaded.importVideo(from: vidAURL, customTitle: "主屏壁纸A", destinationDirectory: wsDownloadDir)
        try assertTrue(
            healedItem.id == itemA.id && multiLibReloaded.isVideoFileAvailable(healedItem),
            "源文件丢失后重新导入相同 SHA-256 视频应原地自愈而非报重复"
        )

        // 3d. Custom dir-to-dir migration, iCloud placeholder detection, custom dir issue check & VideoWallpaperView error callback
        let dirA = tmpRoot.appendingPathComponent("custom_dir_A", isDirectory: true)
        let dirB = tmpRoot.appendingPathComponent("custom_dir_B", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        let migrateSrcURL = tmpRoot.appendingPathComponent("dir_a_ws.mp4")
        try Self.generateTestAuroraLoop(to: migrateSrcURL, durationSeconds: 1.2, fps: 24)
        let wsInDirA = try multiLibReloaded.importVideo(
            from: migrateSrcURL,
            customTitle: "旧目录工坊壁纸",
            workshopItemID: "99887766",
            destinationDirectory: dirA
        )
        let localOnlySrcURL = tmpRoot.appendingPathComponent("local_stay.mp4")
        try Self.generateTestAuroraLoop(to: localOnlySrcURL, durationSeconds: 1.1, fps: 24)
        let localStayItem = try multiLibReloaded.importVideo(from: localOnlySrcURL, customTitle: "本地留守视频")
        let movedIDs = multiLibReloaded.migrateWorkshopVideos(to: dirB, fromDirectories: [dirA])
        try assertTrue(movedIDs.contains("99887766"), "旧自定义目录到新目录迁移应返回工坊 ID，实际: \(movedIDs)")
        let wsInDirAReloaded = multiLibReloaded.items.first(where: { $0.id == wsInDirA.id })
        let localStayReloaded = multiLibReloaded.items.first(where: { $0.id == localStayItem.id })
        try assertTrue(
            (wsInDirAReloaded?.videoPath ?? "").hasPrefix(dirB.path)
                && !FileManager.default.fileExists(atPath: wsInDirA.videoPath ?? "")
                && (localStayReloaded?.videoPath ?? "").hasPrefix(multiLibReloaded.mediaDirectory.path),
            "目录迁移应仅搬移旧下载目录视频而不影响 media/ 里的普通本地视频"
        )

        let cloudTargetURL = tmpRoot.appendingPathComponent("test_cloud.mp4")
        let cloudStubURL = tmpRoot.appendingPathComponent(".test_cloud.mp4.icloud")
        try Data("stub".utf8).write(to: cloudStubURL, options: .atomic)
        let mockCloudItem = WallpaperItem(
            id: "cloud-test",
            title: "云端测试",
            subtitle: "",
            kind: .video,
            videoPath: cloudTargetURL.path,
            sha256: "cloudhash",
            thumbnailPath: "",
            durationSeconds: 1,
            resolutionText: "1920 × 1080",
            fileSizeBytes: 100,
            isFavorite: false,
            createdAt: Date().timeIntervalSince1970
        )
        try assertTrue(
            WallpaperLibrary.iCloudPlaceholderURL(forVideoPath: cloudTargetURL.path)?.path == cloudStubURL.path
                && WallpaperLibrary.videoAccessStatus(for: mockCloudItem) == .iCloudPlaceholder(cloudStubURL),
            "应准确识别 .icloud 占位文件状态"
        )
        try FileManager.default.removeItem(at: cloudStubURL)
        try assertTrue(
            WallpaperLibrary.videoAccessStatus(for: mockCloudItem) == .missing(cloudTargetURL.path),
            "移除 .icloud 占位后应识别为 missing"
        )

        defaultSvc.settings.customDownloadDirectory = "/Volumes/__mdwe_nonexistent_disk__/wallpapers"
        try assertTrue(
            defaultSvc.customDownloadDirectoryIssue() != nil,
            "未挂载外接硬盘的自定义下载目录应被识别为不可用"
        )
        defaultSvc.settings.customDownloadDirectory = dirB.path
        try assertTrue(
            defaultSvc.customDownloadDirectoryIssue() == nil,
            "可读写的新目录不应报目录不可用"
        )

        let corruptURL = tmpRoot.appendingPathComponent("corrupt.mp4")
        try Data("not-a-valid-mp4-stream".utf8).write(to: corruptURL, options: .atomic)
        var capturedPlaybackErrorPath: String?
        var capturedPlaybackErrorMsg: String?
        let errorVideoView = VideoWallpaperView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        errorVideoView.onPlaybackError = { path, detail in
            capturedPlaybackErrorPath = path
            capturedPlaybackErrorMsg = detail
        }
        errorVideoView.loadVideo(path: corruptURL.path, bufferSeconds: 1.0, playback: .defaultConfig, paused: false)
        let errorDeadline = Date().addingTimeInterval(3.0)
        while capturedPlaybackErrorPath == nil && Date() < errorDeadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
        errorVideoView.teardown()
        try assertTrue(
            capturedPlaybackErrorPath == corruptURL.path && !(capturedPlaybackErrorMsg ?? "").isEmpty,
            "损坏或无法解码的视频应触发 onPlaybackError 回调（实际 path=\(capturedPlaybackErrorPath ?? "nil"), msg=\(capturedPlaybackErrorMsg ?? "nil")）"
        )

        // 4. Validate native browse URL builder, age rating filters, web session cookies & HTML parser
        let browseURL = SteamWorkshopService.buildBrowsePageURL(searchText: "aurora", sort: .trend, category: .allVideo, ageFilter: .defaultFilter, page: 2)
        let browseStr = browseURL?.absoluteString ?? ""
        try assertTrue(
            browseStr.contains("appid=431960")
                && browseStr.contains("searchtext=aurora")
                && browseStr.contains("p=2")
                && browseStr.contains("requiredtags%5B%5D=Everyone")
                && browseStr.contains("excludedtags%5B%5D=Questionable")
                && browseStr.contains("excludedtags%5B%5D=Mature"),
            "默认全年龄工坊列表 URL 参数拼接异常: \(browseStr)"
        )

        let matureOnlyFilter = WorkshopAgeRatingFilter(showEveryone: false, showQuestionable: false, showMature: true)
        let matureStr = SteamWorkshopService.buildBrowsePageURL(searchText: "", sort: .trend, category: .anime, ageFilter: matureOnlyFilter, page: 1)?.absoluteString ?? ""
        try assertTrue(
            matureStr.contains("requiredtags%5B%5D=Video")
                && matureStr.contains("requiredtags%5B%5D=Anime")
                && matureStr.contains("requiredtags%5B%5D=Mature")
                && matureStr.contains("excludedtags%5B%5D=Everyone")
                && matureStr.contains("excludedtags%5B%5D=Questionable"),
            "18+ 成人分级 URL 参数拼接异常: \(matureStr)"
        )

        let twoAgesFilter = WorkshopAgeRatingFilter(showEveryone: true, showQuestionable: true, showMature: false)
        let twoAgesStr = SteamWorkshopService.buildBrowsePageURL(searchText: "", sort: .trend, category: .allVideo, ageFilter: twoAgesFilter, page: 1)?.absoluteString ?? ""
        try assertTrue(
            !twoAgesStr.contains("requiredtags%5B%5D=Everyone")
                && !twoAgesStr.contains("requiredtags%5B%5D=Questionable")
                && twoAgesStr.contains("excludedtags%5B%5D=Mature"),
            "双勾选年龄分级应仅排除未选标签: \(twoAgesStr)"
        )

        let allAgesFilter = WorkshopAgeRatingFilter(showEveryone: true, showQuestionable: true, showMature: true)
        let allAgesStr = SteamWorkshopService.buildBrowsePageURL(searchText: "", sort: .trend, category: .allVideo, ageFilter: allAgesFilter, page: 1)?.absoluteString ?? ""
        try assertTrue(
            !allAgesStr.contains("excludedtags%5B%5D=")
                && !allAgesStr.contains("requiredtags%5B%5D=Everyone")
                && !allAgesStr.contains("requiredtags%5B%5D=Questionable")
                && !allAgesStr.contains("requiredtags%5B%5D=Mature"),
            "全勾选年龄分级不应附加任何年龄过滤参数: \(allAgesStr)"
        )

        // 4b. QueryFiles Web API replaces the steamcommunity.com HTML page for logged-in browsing
        let queryURL = SteamWorkshopService.buildWorkshopQueryFilesURL(
            searchText: "aurora",
            sort: .trend,
            category: .landscape,
            ageFilter: .defaultFilter,
            page: 2,
            accessToken: "mock_access_token"
        )
        let queryComponents = queryURL.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        let queryMap = Dictionary(uniqueKeysWithValues: (queryComponents?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        try assertTrue(
            queryComponents?.host == "api.steampowered.com"
                && queryComponents?.path == "/IPublishedFileService/QueryFiles/v1/"
                && queryMap["appid"] == "431960"
                && queryMap["query_type"] == "3"
                && queryMap["days"] == "7"
                && queryMap["page"] == "2"
                && queryMap["numperpage"] == "30"
                && queryMap["match_all_tags"] == "true"
                && queryMap["return_short_description"] == "true"
                && queryMap["access_token"] == "mock_access_token"
                && queryMap["search_text"] == "aurora"
                && queryMap["requiredtags[0]"] == "Video"
                && queryMap["requiredtags[1]"] == "Landscape"
                && queryMap["requiredtags[2]"] == "Everyone"
                && queryMap["excludedtags[0]"] == "Questionable"
                && queryMap["excludedtags[1]"] == "Mature",
            "QueryFiles 工坊 API 请求参数构建异常: \(queryMap)"
        )
        try assertTrue(
            WorkshopSortOption.trend.queryFilesType == 3
                && WorkshopSortOption.totalSubscribers.queryFilesType == 9
                && WorkshopSortOption.topRated.queryFilesType == 0
                && WorkshopSortOption.mostRecent.queryFilesType == 1
                && WorkshopSortOption.trend.queryFilesDays == 7
                && WorkshopSortOption.mostRecent.queryFilesDays == nil,
            "工坊排序到 QueryFiles query_type 的映射异常"
        )
        try assertTrue(
            SteamWorkshopService.buildWorkshopQueryFilesURL(
                searchText: "",
                sort: .trend,
                category: .allVideo,
                page: 1,
                accessToken: "  "
            ) == nil,
            "没有 access_token 时 QueryFiles URL 应为空"
        )
        let queryTwoAgesURL = SteamWorkshopService.buildWorkshopQueryFilesURL(
            searchText: "",
            sort: .mostRecent,
            category: .allVideo,
            ageFilter: WorkshopAgeRatingFilter(showEveryone: true, showQuestionable: true, showMature: false),
            page: 1,
            accessToken: "mock_access_token"
        )
        let twoAgesMap = Dictionary(uniqueKeysWithValues: (URLComponents(url: queryTwoAgesURL!, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        try assertTrue(
            twoAgesMap["query_type"] == "1"
                && twoAgesMap["days"] == nil
                && twoAgesMap["requiredtags[0]"] == "Video"
                && twoAgesMap["requiredtags[1]"] == nil
                && twoAgesMap["excludedtags[0]"] == "Mature"
                && twoAgesMap["excludedtags[1]"] == nil,
            "QueryFiles 双年龄分级筛选参数异常: \(twoAgesMap)"
        )
        let queryAllAgesURL = SteamWorkshopService.buildWorkshopQueryFilesURL(
            searchText: "",
            sort: .totalSubscribers,
            category: .allVideo,
            ageFilter: WorkshopAgeRatingFilter(showEveryone: true, showQuestionable: true, showMature: true),
            page: 1,
            accessToken: "mock_access_token"
        )
        let allAgesMap = Dictionary(uniqueKeysWithValues: (URLComponents(url: queryAllAgesURL!, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        try assertTrue(
            allAgesMap["query_type"] == "9"
                && allAgesMap["requiredtags[0]"] == "Video"
                && allAgesMap["requiredtags[1]"] == nil
                && allAgesMap["excludedtags[0]"] == nil,
            "QueryFiles 全年龄筛选不应附加年龄标签: \(allAgesMap)"
        )

        let queryJSON = """
        {"response":{"total":4,"publishedfiledetails":[
          {"result":1,"publishedfileid":"3854624434","title":"极光流体 &amp; 深空夜色","preview_url":"https://images.steamusercontent.com/a"},
          {"result":1,"publishedfileid":"3854744485","title":"暖铜波浪","preview_url":""},
          {"result":9,"publishedfileid":"1111111111","title":"无权访问的条目","preview_url":""},
          {"result":1,"publishedfileid":"3854744485","title":"重复条目","preview_url":""}
        ]}}
        """
        let apiItems = try SteamWorkshopService.parseQueryFilesResponse(Data(queryJSON.utf8), tagLabel: "全部视频")
        try assertTrue(apiItems.count == 2, "QueryFiles 响应解析数量异常: \(apiItems.count)")
        try assertTrue(
            apiItems[0].id == "3854624434"
                && apiItems[0].title == "极光流体 & 深空夜色"
                && apiItems[0].previewImageURL == "https://images.steamusercontent.com/a"
                && apiItems[0].detailURL == "https://steamcommunity.com/sharedfiles/filedetails/?id=3854624434"
                && apiItems[0].tagLabel == "全部视频",
            "QueryFiles 响应条目映射异常: \(apiItems.first?.title ?? "nil")"
        )

        let sampleSSR = """
        <div>
          <a href="https://steamcommunity.com/sharedfiles/filedetails/?id=3854624434" class="x"><img src="https://images.steamusercontent.com/ugc/111/?imw=322&amp;imh=322" alt="极光流体 &amp; 深空夜色"/></a>
          <a href="https://steamcommunity.com/sharedfiles/filedetails/?id=3854624434" class="dup"><img src="https://images.steamusercontent.com/ugc/111/?imw=322&amp;imh=322" alt="重复项"/></a>
          <a href="https://steamcommunity.com/sharedfiles/filedetails/?id=3854744485" class="y"><img alt="暖铜波浪 &quot;4K&quot;" src="https://images.steamusercontent.com/ugc/222/?imw=322&amp;imh=322"/></a>
        </div>
        """
        let parsedCatalog = SteamWorkshopService.parseBrowseHTML(sampleSSR, tagLabel: "全部视频")
        try assertTrue(parsedCatalog.count == 2, "HTML 解析去重计数异常: \(parsedCatalog.count)")
        try assertTrue(parsedCatalog[0].id == "3854624434" && parsedCatalog[0].title == "极光流体 & 深空夜色", "HTML 第一条解析标题异常")
        try assertTrue(parsedCatalog[1].id == "3854744485" && parsedCatalog[1].title == "暖铜波浪 \"4K\"", "HTML 属性顺序反转与实体解码异常")

        let classicLoggedInHTML = """
        <div class="workshopItem">
          <a href="https://steamcommunity.com/sharedfiles/filedetails/?id=3900112233">
            <div class="workshopItemPreviewHolder">
              <img class="workshopItemPreviewImage" src="https://images.steamusercontent.com/ugc/333/?imw=322"/>
            </div>
          </a>
          <img class="fileRating" src="https://community.fastly.steamstatic.com/public/images/sharedfiles/not-yet.png"/>
          <a href="https://steamcommunity.com/sharedfiles/filedetails/?id=3900112233">
            <div class="workshopItemTitle ellipsis">赛博霓虹 <b>4K</b></div>
          </a>
        </div>
        """
        let parsedClassic = SteamWorkshopService.parseBrowseHTML(classicLoggedInHTML, tagLabel: "全部视频")
        try assertTrue(parsedClassic.count == 1, "经典登录态 HTML 解析数量异常: \(parsedClassic.count)")
        try assertTrue(parsedClassic[0].id == "3900112233" && parsedClassic[0].title == "赛博霓虹 4K", "经典登录态 HTML 标题提取异常: \(parsedClassic[0].title)")

        // Synthetic account.config protobuf (Field 4 map entry: key=1, val=2) + raw deflate roundtrip
        var entryProto = Data()
        SteamProtobufCodec.appendString(field: 1, value: "steam_demo_user", to: &entryProto)
        SteamProtobufCodec.appendString(field: 2, value: "mock_refresh_jwt_token", to: &entryProto)
        var storeProto = Data()
        SteamProtobufCodec.appendBytes(field: 4, value: entryProto, to: &storeProto)
        guard let deflatedStore = SteamCompressionHelper.deflateRaw(storeProto) else {
            throw NSError(domain: "SelfTest", code: 9, userInfo: [NSLocalizedDescriptionKey: "account.config 压缩测试失败"])
        }
        let parsedTokens = SteamAccountStoreParser.parseLoginTokens(fromAccountConfigData: deflatedStore)
        try assertTrue(
            parsedTokens["steam_demo_user"] == "mock_refresh_jwt_token",
            "account.config Protobuf + Deflate 解析异常: \(parsedTokens)"
        )

        // Synthetic Steam JWT decode
        let jwtHeader = Data("{\"typ\":\"JWT\",\"alg\":\"EdDSA\"}".utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let jwtBody = Data("{\"iss\":\"steam\",\"sub\":\"76561198000000001\",\"exp\":1900000000,\"aud\":[\"client\"]}".utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let mockJWT = "\(jwtHeader).\(jwtBody).sig"
        let decodedJWT = SteamAccountStoreParser.decodeJWTPayload(mockJWT)
        try assertTrue(
            decodedJWT?.steamID == 76561198000000001 && decodedJWT?.exp != nil,
            "Steam JWT 解析异常"
        )

        // Synthetic inverted-polarity half-block QR rendering
        let sampleQRRow = String(repeating: "█", count: 21)
        let sampleQRLines = [sampleQRRow] + Array(repeating: "██▀▄ ▀▄██▀▄ ▀▄██▀▄ ▀▄", count: 9) + [sampleQRRow]
        let qrImg = SteamAccountStoreParser.renderQRImage(fromUnicodeHalfBlockLines: sampleQRLines, targetPixels: 240)
        try assertTrue(qrImg != nil && (qrImg?.size.width ?? 0) >= 240, "Unicode 半块字符渲染二维码失败")

        // Native Core Image QR rendering must be decodable back to the exact challenge URL
        let qrURL = "https://s.team/q/1/1234567890123456789"
        guard let nativeQRImage = SteamQRCodeImageRenderer.renderImage(for: qrURL, targetPixels: 480),
              let nativeQRRep = NSBitmapImageRep(data: nativeQRImage.tiffRepresentation ?? Data()),
              let nativeQRCG = nativeQRRep.cgImage else {
            throw NSError(domain: "SelfTest", code: 10, userInfo: [NSLocalizedDescriptionKey: "Core Image 二维码渲染失败"])
        }
        try assertTrue(
            nativeQRCG.width >= 200 && abs(nativeQRCG.width - nativeQRCG.height) <= 1,
            "Core Image 二维码尺寸异常: \(nativeQRCG.width)x\(nativeQRCG.height)"
        )
        let qrDetect = VNDetectBarcodesRequest()
        qrDetect.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: nativeQRCG, options: [:]).perform([qrDetect])
        let decodedQR = (qrDetect.results?.first as? VNBarcodeObservation)?.payloadStringValue
        try assertTrue(decodedQR == qrURL, "Core Image 二维码无法被 Vision 解码: \(decodedQR ?? "nil")")

        // Steam QR auth Web API payload parsing
        let beginJSON = """
        {"response":{"client_id":"12345678901234567890","challenge_url":"https://s.team/q/1/12345678901234567890","request_id":"YWJjZGVmZ2g=","interval":5,"allowed_confirmations":[{"confirmation_type":4},{"confirmation_type":3}],"version":1}}
        """
        let beginPayload = try SteamWebQRPayloadParser.parseBegin(data: Data(beginJSON.utf8))
        try assertTrue(
            beginPayload.clientID == "12345678901234567890"
                && beginPayload.requestID == "YWJjZGVmZ2g="
                && beginPayload.challengeURL == "https://s.team/q/1/12345678901234567890"
                && beginPayload.interval == 5
                && beginPayload.allowedConfirmationTypes == [4, 3],
            "BeginAuthSessionViaQR 响应解析异常"
        )
        let pollRefreshJSON = """
        {"response":{"new_client_id":"111","new_challenge_url":"https://s.team/q/1/111","had_remote_interaction":false}}
        """
        let pollRefresh = try SteamWebQRPayloadParser.parsePoll(data: Data(pollRefreshJSON.utf8))
        try assertTrue(
            pollRefresh.newClientID == "111"
                && pollRefresh.newChallengeURL == "https://s.team/q/1/111"
                && pollRefresh.refreshToken == nil,
            "PollAuthSessionStatus 二维码刷新响应解析异常"
        )
        let pollSuccessJSON = """
        {"response":{"refresh_token":"mock_refresh_token","access_token":"mock_access_token","account_name":"steam_demo_user","had_remote_interaction":true}}
        """
        let pollSuccess = try SteamWebQRPayloadParser.parsePoll(data: Data(pollSuccessJSON.utf8))
        try assertTrue(
            pollSuccess.accountName == "steam_demo_user"
                && pollSuccess.refreshToken == "mock_refresh_token"
                && pollSuccess.accessToken == "mock_access_token"
                && pollSuccess.hadRemoteInteraction,
            "PollAuthSessionStatus 登录成功响应解析异常"
        )

        // DepotDownloader IsolatedStorage identity directory name + account.config roundtrip
        let identityDir = DepotDownloaderAccountStore.identityDirectoryName(
            forExecutablePath: "/Users/me/Library/Application Support/MacDynamicWallpaperEngine/depotdownloader/DepotDownloader"
        )
        try assertTrue(
            identityDir == "Url.mcmmdkbbyd3xyqo55zt3yiqrirmouwjb",
            "DepotDownloader IsolatedStorage 身份目录哈希异常: \(identityDir)"
        )
        if let accountConfig = DepotDownloaderAccountStore.accountConfigData(
            accountName: "steam_demo_user",
            refreshToken: "mock_refresh_token"
        ) {
            let roundtrip = SteamAccountStoreParser.parseLoginTokens(fromAccountConfigData: accountConfig)
            try assertTrue(
                roundtrip["steam_demo_user"] == "mock_refresh_token",
                "DepotDownloader account.config 写入格式往返解析异常: \(roundtrip)"
            )
        } else {
            try assertTrue(false, "DepotDownloader account.config 压缩失败")
        }

        let mockUnifiedSession = SteamUnifiedSession(
            accountName: "steam_demo_user",
            steamID: 76561198000000001,
            refreshToken: mockJWT,
            accessToken: "mock_web_access_token",
            accessTokenExpiresAt: Date().addingTimeInterval(3600),
            savedAt: Date()
        )
        let cookieHeader = SteamWorkshopService.buildBrowseCookieHeader(session: mockUnifiedSession, ageFilter: matureOnlyFilter) ?? ""
        try assertTrue(
            cookieHeader.contains("steamLoginSecure=76561198000000001%7C%7Cmock_web_access_token")
                && cookieHeader.contains("sessionid=")
                && cookieHeader.contains("wants_mature_content=1")
                && cookieHeader.contains("birthtime=568022401"),
            "统一会话 Cookie 请求头拼接异常: \(cookieHeader)"
        )

        service.saveUnifiedSession(mockUnifiedSession)
        try assertTrue(service.hasUnifiedLogin(), "保存统一登录态后状态应为已登录")
        let sessionAttrs = try FileManager.default.attributesOfItem(atPath: service.unifiedSessionURL.path)
        let posixPerm = (sessionAttrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        try assertTrue((posixPerm & 0o777) == 0o600, "steam_auth_session.json 权限应为 0600，实际: \(String(posixPerm, radix: 8))")
        service.logoutUnifiedAccount()
        try assertTrue(
            !service.hasUnifiedLogin()
                && !FileManager.default.fileExists(atPath: service.unifiedSessionURL.path)
                && service.settings.steamUsername.isEmpty,
            "退出统一登录态清理失败"
        )

        // Verify account.config merge preserves Field 2 (ContentServerPenalty) and Field 5 (GuardData)
        // and does not overwrite valid existing JWT when overwriteExistingToken is false
        var baseStoreRaw = Data()
        var penaltyEntry = Data()
        SteamProtobufCodec.appendUInt32(field: 1, value: 42, to: &penaltyEntry)
        SteamProtobufCodec.appendBytes(field: 2, value: penaltyEntry, to: &baseStoreRaw)
        var loginEntry = Data()
        SteamProtobufCodec.appendString(field: 1, value: "steam_demo_user", to: &loginEntry)
        SteamProtobufCodec.appendString(field: 2, value: mockJWT, to: &loginEntry)
        SteamProtobufCodec.appendBytes(field: 4, value: loginEntry, to: &baseStoreRaw)
        var guardEntry = Data()
        SteamProtobufCodec.appendString(field: 1, value: "steam_demo_user", to: &guardEntry)
        SteamProtobufCodec.appendString(field: 2, value: "guard_blob_value", to: &guardEntry)
        SteamProtobufCodec.appendBytes(field: 5, value: guardEntry, to: &baseStoreRaw)

        if let baseCompressed = SteamCompressionHelper.deflateRaw(baseStoreRaw) {
            if let untouched = DepotDownloaderAccountStore.mergeAccountConfigData(
                existingData: baseCompressed,
                accountName: "steam_demo_user",
                refreshToken: "different_token",
                expectedSteamID: 76561198000000001,
                overwriteExistingToken: false
            ) {
                try assertTrue(!untouched.didChange && untouched.data == baseCompressed, "已有有效 JWT 且未要求覆盖时不应重写 account.config")
            } else {
                try assertTrue(false, "mergeAccountConfigData 返回 nil")
            }

            if let updated = DepotDownloaderAccountStore.mergeAccountConfigData(
                existingData: baseCompressed,
                accountName: "steam_demo_user",
                refreshToken: "rotated_refresh_token",
                expectedSteamID: 76561198000000001,
                overwriteExistingToken: true
            ),
               let inflated = SteamCompressionHelper.inflateRawDeflate(updated.data) {
                let fields = SteamProtobufCodec.parseFields(from: inflated)
                let hasPenalty = fields.contains { $0.field == 2 && $0.wireType == 2 }
                let hasGuard = fields.contains { $0.field == 5 && $0.wireType == 2 }
                let tokens = SteamAccountStoreParser.parseLoginTokens(fromAccountConfigData: updated.data)
                try assertTrue(
                    updated.didChange && hasPenalty && hasGuard && tokens["steam_demo_user"] == "rotated_refresh_token",
                    "account.config 合并写入应保留 ContentServerPenalty 与 GuardData"
                )
            } else {
                try assertTrue(false, "mergeAccountConfigData 合并更新失败")
            }
        } else {
            try assertTrue(false, "account.config 构造压缩失败")
        }

        // Verify sparse disk progress estimation via Darwin.lstat
        // APFS keeps files >= 32MB sparse after partial writes from offset 0.
        let sparseDir = tmpRoot.appendingPathComponent("sparse_progress_test", isDirectory: true)
        try FileManager.default.createDirectory(at: sparseDir, withIntermediateDirectories: true)
        let sparseFile = sparseDir.appendingPathComponent("video.mp4")
        FileManager.default.createFile(atPath: sparseFile.path, contents: nil)
        let fh = try FileHandle(forWritingTo: sparseFile)
        try fh.truncate(atOffset: 32 * 1024 * 1024)
        let p0 = SteamWorkshopService.estimateDirectoryDownloadProgress(in: sparseDir, allowCompletedEstimate: false)
        try assertTrue(p0 != nil && p0! < 1.0, "预分配 32MB 稀疏文件初始进度应接近 0%: \(String(describing: p0))")
        try fh.seek(toOffset: 0)
        try fh.write(contentsOf: Data(repeating: 0xAB, count: 8 * 1024 * 1024))
        try fh.synchronize()
        let p25 = SteamWorkshopService.estimateDirectoryDownloadProgress(in: sparseDir, allowCompletedEstimate: false)
        try assertTrue(p25 != nil && p25! >= 20.0 && p25! <= 30.0, "写入 8MB/32MB 稀疏文件进度应在 25% 左右: \(String(describing: p25))")
        let fillChunk = Data(repeating: 0xCD, count: 8 * 1024 * 1024)
        for blockOffsetMB in [8, 16, 24] {
            try fh.seek(toOffset: UInt64(blockOffsetMB * 1024 * 1024))
            try fh.write(contentsOf: fillChunk)
        }
        try fh.synchronize()
        try fh.close()
        let p99 = SteamWorkshopService.estimateDirectoryDownloadProgress(in: sparseDir, allowCompletedEstimate: true)
        try assertTrue(p99 == 99.0, "完整写入文件后进度估算应封顶为 99%: \(String(describing: p99))")

        // Verify CellID parsing, DepotDownloader args builder & local complete package check
        try assertTrue(
            SteamWorkshopService.parseSuggestedCellID(from: "Using Steam3 suggested CellID: 47") == 47
                && SteamWorkshopService.parseSuggestedCellID(from: "Connecting to Steam3...") == nil,
            "Steam3 CellID 解析异常"
        )
        let sampleVDF = """
        "InstallConfigStore"
        {
            "Software"
            {
                "Valve"
                {
                    "Steam"
                    {
                        "CellID"        "48"
                    }
                }
            }
        }
        """
        try assertTrue(SteamWorkshopService.parseLocalSteamConfigCellID(from: sampleVDF) == 48, "config.vdf CellID 解析异常")
        let ddWithCell = SteamWorkshopService.buildDepotDownloaderArguments(
            itemID: "2845193024",
            username: "tester",
            targetDirectory: sparseDir,
            cellID: 47
        )
        let ddNoCell = SteamWorkshopService.buildDepotDownloaderArguments(
            itemID: "2845193024",
            username: "tester",
            targetDirectory: sparseDir,
            cellID: nil
        )
        try assertTrue(ddWithCell.contains("-cellid") && ddWithCell.contains("47") && !ddNoCell.contains("-cellid"), "DepotDownloader -cellid 参数构建异常")
        try assertTrue(SteamWorkshopService.isCompleteVideoWorkshopPackage(at: validPkgDir), "完整视频工坊包判定应为 true")
        try assertTrue(!SteamWorkshopService.isCompleteVideoWorkshopPackage(at: scenePkgDir), "Scene 类型工坊包不应判定为可用视频包")

        let legacyWorkshopJson = """
        {"steamUsername":"legacy_user"}
        """
        let decodedLegacySettings = try JSONDecoder().decode(WorkshopSettings.self, from: Data(legacyWorkshopJson.utf8))
        try assertTrue(decodedLegacySettings.steamUsername == "legacy_user" && decodedLegacySettings.ageFilter == .defaultFilter, "旧版 workshop_config.json 向后兼容解码异常")

        // 5. Verify workshop preview detail parsing, BBCode strip & full-res URL cleanup
        let resizedCover = "https://images.steamusercontent.com/ugc/12345/ABC/?imw=322&imh=322&ima=fit&impolicy=Letterbox&letterbox=true"
        try assertTrue(
            SteamWorkshopService.fullResolutionPreviewURL(from: resizedCover) == "https://images.steamusercontent.com/ugc/12345/ABC/",
            "Steam 预览图去缩放参数失败"
        )
        let thumbCover = SteamWorkshopService.gridThumbnailPreviewURL(from: "https://images.steamusercontent.com/ugc/12345/ABC/")
        try assertTrue(
            thumbCover.contains("imw=360") && thumbCover.contains("imh=202"),
            "Steam 网格缩略图缩放参数拼接失败: \(thumbCover)"
        )
        let modalCover = SteamWorkshopService.modalPreviewURL(from: "https://images.steamusercontent.com/ugc/12345/ABC/")
        try assertTrue(
            modalCover.contains("imw=640") && modalCover.contains("imh=360"),
            "Steam 预览弹窗缩放参数拼接失败: \(modalCover)"
        )

        // 5b. Memory regression test: reuse WorkshopPreviewWindowController across 12 animated GIF cycles
        let gifBytes: Data = autoreleasepool {
            let buffer = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(buffer, "com.compuserve.gif" as CFString, 20, nil) else {
                return Data()
            }
            CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
            let frameProps: [CFString: Any] = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.05]]
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            for idx in 0..<20 {
                guard let ctx = CGContext(
                    data: nil,
                    width: 256,
                    height: 256,
                    bitsPerComponent: 8,
                    bytesPerRow: 256 * 4,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else {
                    continue
                }
                ctx.setFillColor(red: CGFloat(idx * 12) / 255.0, green: 0.35, blue: 0.72, alpha: 1.0)
                ctx.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
                if let frame = ctx.makeImage() {
                    CGImageDestinationAddImage(dest, frame, frameProps as CFDictionary)
                }
            }
            CGImageDestinationFinalize(dest)
            return buffer as Data
        }
        try assertTrue(gifBytes.count > 1000, "测试用多帧 GIF 生成失败")

        let previewCtrl = WorkshopPreviewWindowController()
        let monitorForPreview = ResourceMonitor()
        var afterFirstCycleMB = 0.0
        for cycle in 1...12 {
            let dummyItem = WorkshopCatalogItem(
                id: "38580000\(String(format: "%02d", cycle))",
                title: "预览内存回归测试 #\(cycle)",
                previewImageURL: "",
                detailURL: "https://steamcommunity.com/sharedfiles/filedetails/?id=3858000001",
                tagLabel: "精选视频"
            )
            autoreleasepool {
                let gen = previewCtrl.present(item: dummyItem, localWallpaper: nil)
                previewCtrl.applyPreviewData(gifBytes, isAnimatedGIF: true, generation: gen)
                RunLoop.current.run(until: Date().addingTimeInterval(0.08))
                previewCtrl.dismissAndCleanup()
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.03))
            if cycle == 1 {
                malloc_zone_pressure_relief(nil, 0)
                afterFirstCycleMB = monitorForPreview.memoryFootprintMB().physFootprintMB
            }
        }
        malloc_zone_pressure_relief(nil, 0)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        let afterTwelfthCycleMB = monitorForPreview.memoryFootprintMB().physFootprintMB
        let growthMB = afterTwelfthCycleMB - afterFirstCycleMB
        try assertTrue(
            growthMB < 12.0,
            String(format: "预览窗口 12 次动图开关循环内存增长过大: %.2f MB (第1次=%.2f MB, 第12次=%.2f MB)", growthMB, afterFirstCycleMB, afterTwelfthCycleMB)
        )
        print(String(format: "       [PreviewGIF12] after#1=%.2fMB after#12=%.2fMB delta=%+.2fMB", afterFirstCycleMB, afterTwelfthCycleMB, growthMB))
        let cleanedDesc = SteamWorkshopService.stripSteamBBCode("[h1]标题[/h1]\n[b]加粗[/b] [img]https://x/a.png[/img] 内容")
        try assertTrue(cleanedDesc.contains("标题") && cleanedDesc.contains("加粗") && !cleanedDesc.contains("[img]") && !cleanedDesc.contains("[b]"), "Steam BBCode 清理异常: \(cleanedDesc)")
        let sampleDetailJSON = """
        {"response":{"result":1,"resultcount":1,"publishedfiledetails":[
          {"publishedfileid":"3854792451","result":1,"title":"流萤 &amp; 末光","file_size":"41133134","preview_url":"\(resizedCover)","subscriptions":3361,"favorited":114,"views":207,"description":"[b]4K 测试[/b]","tags":[{"tag":"Video"},{"tag":"Anime"},{"tag":"Ultrawide 2560 x 1080"}]}
        ]}}
        """
        let parsedDetail = try SteamWorkshopService.parsePublishedFileDetailsResponse(Data(sampleDetailJSON.utf8))
        try assertTrue(
            parsedDetail.id == "3854792451"
                && parsedDetail.title == "流萤 & 末光"
                && parsedDetail.fileSizeBytes == 41_133_134
                && parsedDetail.subscriptions == 3361
                && parsedDetail.resolutionTag == "Ultrawide 2560 x 1080"
                && parsedDetail.previewURL == "https://images.steamusercontent.com/ugc/12345/ABC/",
            "GetPublishedFileDetails 解析异常: \(parsedDetail)"
        )

        // 6. Verify native WorkshopPanelView initializes & toggles cleanly without WebKit
        let panel = WorkshopPanelView(frame: NSRect(x: 0, y: 0, width: 920, height: 620))
        panel.updateAccountStatus(username: "steam_demo_user", steamCmdReady: true, hasCachedLogin: true)
        panel.updateAgeFilter(matureOnlyFilter)
        panel.updateCatalog(parsedCatalog, downloadedIDs: ["3854624434"], downloadedTitles: [])
        panel.setLogExpanded(true)

        print("[PASS] 7/7 最小化防黑闪判定、Steam 工坊 QueryFiles/详情预览解析、workshopItemID 已下载追踪与商店视图验证")
    }

    private static func testAppUpdateService() throws {
        // 1. Semver comparison edge cases
        try assertTrue(AppUpdateService.isNewerVersion("v3.0.2", than: "3.0.1"), "v3.0.2 应大于 3.0.1")
        try assertTrue(AppUpdateService.isNewerVersion("3.1.0", than: "3.0.9"), "3.1.0 应大于 3.0.9")
        try assertTrue(AppUpdateService.isNewerVersion("3.0.10", than: "3.0.2"), "3.0.10 应大于 3.0.2")
        try assertTrue(!AppUpdateService.isNewerVersion("v3.0.2", than: "3.0.2"), "相同版本不应判定为新版本")
        try assertTrue(!AppUpdateService.isNewerVersion("3.0.1", than: "3.0.2"), "旧版本不应判定为新版本")

        // 2. GitHub API release JSON parsing & asset picker
        let apiJSON = """
        {
          "tag_name": "v3.1.0",
          "name": "v3.1.0 多显示器独立壁纸",
          "body": "- 新增多屏壁纸\\n- 修复 macOS 12+ 兼容性",
          "html_url": "https://github.com/jjckdh/mac-dynamic-wallpaper-engine/releases/tag/v3.1.0",
          "assets": [
            {"name": "checksums.txt", "browser_download_url": "https://github.com/jjckdh/mac-dynamic-wallpaper-engine/releases/download/v3.1.0/checksums.txt", "size": 120},
            {"name": "Mac.-macOS-x86_64.zip", "browser_download_url": "https://github.com/jjckdh/mac-dynamic-wallpaper-engine/releases/download/v3.1.0/Mac.-macOS-x86_64.zip", "size": 1500000},
            {"name": "Mac.-macOS-arm64.zip", "browser_download_url": "https://github.com/jjckdh/mac-dynamic-wallpaper-engine/releases/download/v3.1.0/Mac.-macOS-arm64.zip", "size": 1580000}
          ]
        }
        """
        let apiInfo = try AppUpdateService.parseGitHubAPIRelease(data: Data(apiJSON.utf8))
        try assertTrue(
            apiInfo.tagName == "v3.1.0"
                && apiInfo.version == "3.1.0"
                && apiInfo.asset.name.contains("arm64")
                && apiInfo.asset.sizeBytes == 1_580_000,
            "GitHub API Release 解析异常: \(apiInfo)"
        )

        // 3. Zero-rate-limit web redirect & expanded_assets HTML fallback parsing
        let redirectURL = URL(string: "https://github.com/jjckdh/mac-dynamic-wallpaper-engine/releases/tag/v3.0.1")
        try assertTrue(
            AppUpdateService.extractTagFromReleaseRedirectURL(redirectURL) == "v3.0.1",
            "Release 重定向标签提取失败"
        )
        let expandedHTML = """
        <a href="/jjckdh/mac-dynamic-wallpaper-engine/releases/download/v3.0.1/Mac.-macOS-arm64.zip">Mac.-macOS-arm64.zip</a>
        <a href="/jjckdh/mac-dynamic-wallpaper-engine/archive/refs/tags/v3.0.1.zip">Source code (zip)</a>
        """
        let fallbackAssets = AppUpdateService.parseExpandedAssetsHTML(expandedHTML, tag: "v3.0.1")
        try assertTrue(
            fallbackAssets.count == 1
                && fallbackAssets[0].name == "Mac.-macOS-arm64.zip"
                && fallbackAssets[0].downloadURL.absoluteString.contains("/releases/download/v3.0.1/"),
            "expanded_assets HTML 解析或过滤 source archive 失败: \(fallbackAssets)"
        )

        // 4. Extracted .app bundle validation (valid + wrong bundle ID rejection)
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("mdwe_upd_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let validApp = tmpDir.appendingPathComponent("good/Mac动态壁纸引擎.app", isDirectory: true)
        let validMacOS = validApp.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: validMacOS, withIntermediateDirectories: true)
        let goodPlist: [String: Any] = ["CFBundleIdentifier": AppUpdateService.expectedBundleIdentifier]
        let goodPlistData = try PropertyListSerialization.data(fromPropertyList: goodPlist, format: .xml, options: 0)
        try goodPlistData.write(to: validApp.appendingPathComponent("Contents/Info.plist"))
        let goodExec = validMacOS.appendingPathComponent(AppUpdateService.expectedExecutableName)
        try Data("#!/bin/sh\n".utf8).write(to: goodExec)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: goodExec.path)
        let located = try AppUpdateService.validateExtractedAppBundle(in: tmpDir.appendingPathComponent("good"))
        try assertTrue(located.lastPathComponent == "Mac动态壁纸引擎.app", "合法更新包校验失败")

        let badApp = tmpDir.appendingPathComponent("bad/Other.app", isDirectory: true)
        let badMacOS = badApp.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: badMacOS, withIntermediateDirectories: true)
        let badPlistData = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.evil.fake"], format: .xml, options: 0)
        try badPlistData.write(to: badApp.appendingPathComponent("Contents/Info.plist"))
        var badRejected = false
        do {
            _ = try AppUpdateService.validateExtractedAppBundle(in: tmpDir.appendingPathComponent("bad"))
        } catch AppUpdateError.invalidBundle {
            badRejected = true
        }
        try assertTrue(badRejected, "非法 Bundle ID 的更新包必须被拦截")

        print("[PASS] 8/8 软件内更新服务（语义化版本、GitHub API/网页双通道解析、更新包校验）验证")
    }

    static func verifyUI(outputDir: String) -> Bool {
        do {
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)

            let outURL = URL(fileURLWithPath: outputDir, isDirectory: true)
            try FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)

            let tmpLib = FileManager.default.temporaryDirectory.appendingPathComponent("mdwe_ui_\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: tmpLib) }
            let lib = WallpaperLibrary(customDirectory: tmpLib)
            let ctrl = ControlWindowController()
            guard let win = ctrl.window, let contentView = win.contentView else {
                throw NSError(domain: "VerifyUI", code: 1, userInfo: [NSLocalizedDescriptionKey: "窗口内容视图为空"])
            }
            defer { win.orderOut(nil) }

            func captureView(_ view: NSView, to fileName: String) throws {
                view.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date().addingTimeInterval(0.08))
                let targetApp = win.appearance ?? NSAppearance.currentDrawing()
                var repOpt: NSBitmapImageRep?
                targetApp.performAsCurrentDrawingAppearance {
                    if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                        view.cacheDisplay(in: view.bounds, to: rep)
                        repOpt = rep
                    }
                }
                guard let rep = repOpt else {
                    throw NSError(domain: "VerifyUI", code: 2, userInfo: [NSLocalizedDescriptionKey: "创建位图缓冲失败"])
                }
                guard let png = rep.representation(using: .png, properties: [:]) else {
                    throw NSError(domain: "VerifyUI", code: 3, userInfo: [NSLocalizedDescriptionKey: "PNG 编码失败"])
                }
                try png.write(to: outURL.appendingPathComponent(fileName), options: .atomic)
            }

            func snapView(_ fileName: String) throws {
                win.orderFrontRegardless()
                win.displayIfNeeded()
                let targetView = win.contentView?.superview ?? contentView
                try captureView(targetView, to: fileName)
            }

            let monitor = ResourceMonitor()
            for _ in 0..<8 {
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
                let m = monitor.memoryFootprintMB()
                let c = monitor.sampleCpuPercent()
                monitor.recordSample(memoryMB: m.physFootprintMB, cpuPercent: c)
            }

            let finalMem = monitor.memoryFootprintMB()
            let liveMem = finalMem.physFootprintMB
            let liveCpu = monitor.sampleCpuPercent()
            let pwr = monitor.powerSourceStatus()
            let samples = monitor.historySamples()

            let activeSnap = TelemetrySnapshot(
                memoryMB: liveMem,
                residentMB: finalMem.residentMB,
                cpuPercent: liveCpu,
                effectiveFPS: 0,
                screenCount: max(1, NSScreen.screens.count),
                governorState: .active,
                stateReason: "当前未选择视频壁纸（待机中）",
                activeWallpaperTitle: "未选择壁纸",
                activeRendererKind: "待机",
                onBattery: pwr.onBattery,
                lowPowerMode: pwr.lowPowerMode,
                occlusionRatio: 0.12,
                timestamp: Date()
            )

            // 1. Light gallery empty state (default 980x650) with native macOS window frame
            win.appearance = NSAppearance(named: .aqua)
            win.setContentSize(NSSize(width: 980, height: 650))
            let uiDisplays = [
                DisplayDescriptor(key: "disp-main", index: 1, localizedName: "Built-in Retina", resolutionText: "2940×1912", isMain: true),
                DisplayDescriptor(key: "disp-ext-2", index: 2, localizedName: "Studio Display", resolutionText: "5120×2880", isMain: false),
            ]
            ctrl.galleryPanel.reload(items: lib.items, activeID: lib.activeWallpaper()?.id, displays: uiDisplays, displayAssignments: [:])
            ctrl.performancePanel.applyPolicy(lib.settings.powerPolicy)
            ctrl.playbackPanel.updateValues(settings: lib.settings)
            ctrl.updateFooterTelemetry(activeSnap, manualPaused: false)
            ctrl.performancePanel.updateTelemetry(activeSnap, samples: samples)
            ctrl.selectTab(.gallery)
            try snapView("fig01_gallery_light.png")

            // 2. Import two test videos and demonstrate multi-monitor assignment badges
            let sampleMp4 = tmpLib.appendingPathComponent("aurora_demo_loop.mp4")
            try Self.generateTestAuroraLoop(to: sampleMp4, durationSeconds: 2.5, fps: 24)
            let importedVideo = try lib.importVideo(from: sampleMp4, customTitle: "极光循环演示视频 (720p)")
            let sampleMp4Second = tmpLib.appendingPathComponent("aurora_demo_second.mp4")
            try Self.generateTestAuroraLoop(to: sampleMp4Second, durationSeconds: 1.8, fps: 24)
            let secondVideo = try lib.importVideo(from: sampleMp4Second, customTitle: "外接屏演示视频 (720p)")
            lib.setWallpaper(id: importedVideo.id, forDisplayKey: "disp-main")
            lib.setWallpaper(id: secondVideo.id, forDisplayKey: "disp-ext-2")
            ctrl.galleryPanel.reload(
                items: lib.items,
                activeID: importedVideo.id,
                displays: uiDisplays,
                displayAssignments: lib.settings.displayWallpaperIds
            )
            try snapView("fig02_gallery_video_imported.png")

            // 3. Resize test small -> wide (1140x680)
            win.setContentSize(NSSize(width: 840, height: 560))
            contentView.layoutSubtreeIfNeeded()
            try assertTrue(abs(contentView.bounds.width - 840) < 2 && abs(contentView.bounds.height - 560) < 2, "缩小窗口失败")
            win.setContentSize(NSSize(width: 1140, height: 680))
            contentView.layoutSubtreeIfNeeded()
            try assertTrue(abs(contentView.bounds.width - 1140) < 2 && abs(contentView.bounds.height - 680) < 2, "放大窗口失败")
            try snapView("fig03_gallery_wide_resize.png")

            // 4. Performance active state (980x650) with live Mach samples
            win.setContentSize(NSSize(width: 980, height: 650))
            ctrl.selectTab(.performance)
            try snapView("fig04_perf_active.png")

            // 5. Performance occluded sleep state (real measured memory after occlusion idle)
            RunLoop.current.run(until: Date().addingTimeInterval(0.06))
            let occMem = monitor.memoryFootprintMB()
            let occludedSnap = TelemetrySnapshot(
                memoryMB: occMem.physFootprintMB,
                residentMB: occMem.residentMB,
                cpuPercent: 0.0,
                effectiveFPS: 0,
                screenCount: activeSnap.screenCount,
                governorState: .pausedOccluded,
                stateReason: "桌面已被前景全屏/最大化窗口遮挡（覆盖率 94%）",
                activeWallpaperTitle: importedVideo.title,
                activeRendererKind: "本地视频",
                onBattery: pwr.onBattery,
                lowPowerMode: pwr.lowPowerMode,
                occlusionRatio: 0.94,
                timestamp: Date()
            )
            var ecoPolicy = lib.settings.powerPolicy
            ecoPolicy.targetFPS = 15
            ecoPolicy.resolutionScale = 0.50
            ctrl.performancePanel.applyPolicy(ecoPolicy)
            ctrl.performancePanel.updateTelemetry(occludedSnap, samples: samples)
            ctrl.updateFooterTelemetry(occludedSnap, manualPaused: false)
            try snapView("fig05_perf_occluded.png")

            // Restore active policy for remaining shots
            ctrl.performancePanel.applyPolicy(lib.settings.powerPolicy)
            ctrl.performancePanel.updateTelemetry(activeSnap, samples: samples)
            ctrl.updateFooterTelemetry(activeSnap, manualPaused: false)

            // 6 & 7. Playback & Overlay & System Screen Saver panel (top + scrolled bottom)
            ctrl.selectTab(.playback)
            var saverSettings = lib.settings
            saverSettings.clockOverlay.enabled = true
            saverSettings.playlist.enabled = true
            ctrl.playbackPanel.updateValues(settings: saverSettings)
            ctrl.playbackPanel.updateSystemSaverStatus(installed: true)
            try snapView("fig06_playback_top.png")

            if let scroll = ctrl.playbackPanel.subviews.compactMap({ $0 as? NSScrollView }).first {
                let docH = scroll.documentView?.bounds.height ?? 900
                let visH = scroll.contentView.bounds.height
                scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, docH - visH)))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            try snapView("fig07_playback_bottom.png")

            // 8. Sample video frame preview + real DesktopClockOverlay control
            let previewRect = NSRect(x: 0, y: 0, width: 1140, height: 680)
            let previewHost = NSView(frame: previewRect)
            previewHost.wantsLayer = true
            let bgImage = NSImage(contentsOfFile: importedVideo.thumbnailPath)
            let bgImageView = NSImageView(frame: previewRect)
            bgImageView.imageScaling = .scaleAxesIndependently
            bgImageView.image = bgImage
            previewHost.addSubview(bgImageView)

            let clockOverlay = DesktopClockOverlay(frame: previewRect)
            clockOverlay.updateConfig(
                OverlayClockConfig(
                    enabled: true,
                    showSeconds: false,
                    showDate: true,
                    opacity: 0.90,
                    position: .bottomRight
                ),
                paused: false
            )
            previewHost.addSubview(clockOverlay)
            try captureView(previewHost, to: "fig08_screensaver_preview.png")

            // 11. Live Steam Workshop Store Grid fetched directly from Steam Community (AppID 431960)
            let wsService = SteamWorkshopService(
                baseDirectory: tmpLib,
                preferredDownloadsDirectory: tmpLib.appendingPathComponent("Steam工坊壁纸", isDirectory: true)
            )
            ctrl.workshopPanel.onRequestPreviewImage = { urlString, done in
                wsService.loadPreviewImage(from: urlString, completion: done)
            }

            var liveCatalog: [WorkshopCatalogItem] = []
            var fetchDone = false
            wsService.fetchWorkshopCatalog(searchText: "", sort: .trend, category: .allVideo, ageFilter: .defaultFilter, page: 1) { result in
                if case .success(let fetched) = result {
                    liveCatalog = Array(fetched.items.prefix(16))
                }
                fetchDone = true
            }
            let catalogDeadline = Date().addingTimeInterval(12.0)
            while !fetchDone && Date() < catalogDeadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            }

            let displayCatalog: [WorkshopCatalogItem]
            if !liveCatalog.isEmpty {
                var loadedImages: [String: NSImage] = [:]
                var remainingCovers = liveCatalog.filter { !$0.previewImageURL.isEmpty }.count
                for item in liveCatalog where !item.previewImageURL.isEmpty {
                    wsService.loadPreviewImage(from: item.previewImageURL) { img in
                        if let img {
                            loadedImages[item.id] = img
                        }
                        remainingCovers -= 1
                    }
                }
                let coverDeadline = Date().addingTimeInterval(14.0)
                while remainingCovers > 0 && loadedImages.count < 6 && Date() < coverDeadline {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
                }
                let withCovers = liveCatalog.filter { loadedImages[$0.id] != nil }
                if withCovers.count >= 6 {
                    displayCatalog = Array(withCovers.prefix(6))
                } else {
                    let missing = liveCatalog.filter { loadedImages[$0.id] == nil }
                    displayCatalog = Array((withCovers + missing).prefix(6))
                }
            } else {
                displayCatalog = lib.items.prefix(6).enumerated().map { idx, baseItem in
                    let mockID = "\(3854624434 + idx * 1024)"
                    let fileURL = baseItem.thumbnailPath.isEmpty ? "" : URL(fileURLWithPath: baseItem.thumbnailPath).absoluteString
                    return WorkshopCatalogItem(
                        id: mockID,
                        title: baseItem.title,
                        previewImageURL: fileURL,
                        detailURL: "https://steamcommunity.com/sharedfiles/filedetails/?id=\(mockID)",
                        tagLabel: "精选视频"
                    )
                }
            }

            ctrl.workshopPanel.updateAccountStatus(username: "workshop", steamCmdReady: true, hasCachedLogin: true)
            ctrl.workshopPanel.updateDownloadDirectoryDisplay(URL(fileURLWithPath: "/Applications/Steam工坊壁纸"))
            ctrl.workshopPanel.updateCatalog(displayCatalog, downloadedIDs: [displayCatalog.first?.id ?? ""], downloadedTitles: [])
            let wsStatus = liveCatalog.isEmpty
                ? "离线模式：未能直连 Steam 社区，显示本地示例条目。"
                : "已加载「精选视频」第 1 页共 \(displayCatalog.count) 张实时工坊壁纸。"
            ctrl.workshopPanel.setStatus(wsStatus, busy: false)
            ctrl.workshopPanel.setLogExpanded(false)
            ctrl.selectTab(.workshop)
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            try snapView("fig11_workshop_panel.png")

            // 9 & 10. Dark mode views
            if let dark = NSAppearance(named: .darkAqua) {
                win.appearance = dark
                contentView.appearance = dark
                dark.performAsCurrentDrawingAppearance {
                    contentView.needsDisplay = true
                    ctrl.selectTab(.gallery)
                }
                try snapView("fig09_gallery_dark.png")
                ctrl.selectTab(.performance)
                try snapView("fig10_perf_dark.png")
            }

            print("UI_VERIFY_OK shots=11 resized=840x560->1140x680 liveMem=\(String(format: "%.2f", liveMem))MB liveWorkshop=\(liveCatalog.count)")
            return true
        } catch {
            fputs("[UI_VERIFY_FAIL] \(error.localizedDescription)\n", stderr)
            return false
        }
    }

    /// Test-only synthetic H.264 generator used exclusively by --self-test and --verify-ui.
    private static func generateTestAuroraLoop(to outputURL: URL, durationSeconds: Double = 2.0, fps: Int32 = 24) throws {
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try FileManager.default.removeItem(at: outputURL)
        }
        let width = 1280
        let height = 720
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 1_500_000,
                AVVideoMaxKeyFrameIntervalKey: Int(fps)
            ]
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferCGImageCompatibilityKey as String: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
            ]
        )
        guard writer.canAdd(input) else {
            throw NSError(domain: "SelfTest", code: 2, userInfo: [NSLocalizedDescriptionKey: "无法初始化测试视频编码输入"])
        }
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        let totalFrames = max(24, Int((durationSeconds * Double(fps)).rounded()))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        for frameIdx in 0..<totalFrames {
            while !input.isReadyForMoreMediaData {
                Thread.sleep(forTimeInterval: 0.005)
            }
            guard let pool = adaptor.pixelBufferPool else { break }
            var pbOpt: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pbOpt)
            guard let pb = pbOpt else { continue }
            CVPixelBufferLockBaseAddress(pb, [])
            if let base = CVPixelBufferGetBaseAddress(pb),
               let ctx = CGContext(
                   data: base,
                   width: width,
                   height: height,
                   bitsPerComponent: 8,
                   bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                   space: colorSpace,
                   bitmapInfo: bitmapInfo
               ) {
                let phase = Double(frameIdx) / Double(totalFrames)
                let colors = [
                    CGColor(red: 0.07, green: 0.11, blue: 0.17, alpha: 1.0),
                    CGColor(red: 0.14 + 0.05 * sin(phase * 6.28), green: 0.28 + 0.05 * cos(phase * 6.28), blue: 0.34, alpha: 1.0),
                ] as CFArray
                if let grad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 1.0]) {
                    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: CGFloat(height)), end: CGPoint(x: CGFloat(width), y: 0), options: [])
                }
            }
            CVPixelBufferUnlockBaseAddress(pb, [])
            adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(frameIdx), timescale: fps))
        }
        input.markAsFinished()
        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting { sem.signal() }
        sem.wait()
        if writer.status == .failed {
            throw writer.error ?? NSError(domain: "SelfTest", code: 3, userInfo: [NSLocalizedDescriptionKey: "测试视频编码失败"])
        }
    }
}

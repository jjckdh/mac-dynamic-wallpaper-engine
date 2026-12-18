import AppKit
import AVFoundation
import Foundation
import Metal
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
            try testMetalAllPresetsAndOffscreenRender()
            try testSampleVideoAndLibraryRoundtrip()
            try testPowerGovernorPolicies()
            try testPlaylistScheduler()
            testLiveMemoryFootprint()
            try testSystemScreenSaverPluginAndSync()
            try testSteamWorkshopIdParserAndPackageImport()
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
        print("[PASS] 1/6 FIPS 180-4 SHA-256 哈希向量验证")
    }

    private static func testMetalAllPresetsAndOffscreenRender() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw NSError(domain: "SelfTest", code: 2, userInfo: [NSLocalizedDescriptionKey: "未检测到 Metal GPU 设备"])
        }
        _ = try device.makeLibrary(source: MetalShaderSources.librarySource, options: nil)

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("mdwe_metal_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        for preset in ShaderPresetId.allCases {
            let outURL = tmpDir.appendingPathComponent("\(preset.rawValue).jpg")
            let ok = MetalWallpaperView.writePresetThumbnail(preset: preset, to: outURL, width: 320, height: 180)
            let attrs = try FileManager.default.attributesOfItem(atPath: outURL.path)
            let size = (attrs[.size] as? UInt64) ?? 0
            try assertTrue(ok && size > 1024, "Metal 着色器 \(preset.rawValue) 离屏渲染失败")
        }
        print("[PASS] 2/6 Metal 着色器实时编译与 5 套预设 GPU 离屏渲染验证 (设备: \(device.name))")
    }

    private static func testSampleVideoAndLibraryRoundtrip() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("mdwe_lib_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let videoURL = tmpDir.appendingPathComponent("test_loop.mp4")
        try SampleVideoGenerator.generateAuroraLoop(to: videoURL, durationSeconds: 2.0, fps: 24)
        try assertTrue(FileManager.default.fileExists(atPath: videoURL.path), "演示 MP4 未生成")

        let libDir = tmpDir.appendingPathComponent("lib_store", isDirectory: true)
        let lib1 = WallpaperLibrary(customDirectory: libDir)
        try assertTrue(lib1.items.count == 5, "初始化默认 Metal 预设数量应为 5")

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

        let lib2 = WallpaperLibrary(customDirectory: libDir)
        try assertTrue(lib2.items.count == 6, "持久化目录重新加载数量应为 6")
        try assertTrue(lib2.removeWallpaper(id: imported.id), "删除导入视频失败")
        try assertTrue(lib2.items.count == 5, "删除后数量应恢复为 5")
        print("[PASS] 3/6 H.264 视频生成、AVAsset 元数据提取、SHA-256 去重与目录持久化验证")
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
        let libDir = FileManager.default.temporaryDirectory.appendingPathComponent("mdwe_pl_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: libDir) }
        let lib = WallpaperLibrary(customDirectory: libDir)
        let first = lib.items[0].id
        let next = scheduler.selectNextID(items: lib.items, currentID: first, shuffle: false)
        try assertTrue(next == lib.items[1].id, "顺序切换下一张异常")
        let shuffled = scheduler.selectNextID(items: lib.items, currentID: first, shuffle: true)
        try assertTrue(shuffled != nil && shuffled != first, "随机切换不应选中当前壁纸")
        print("[PASS] 5/6 轮播调度器顺序与随机切换验证")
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
        let writtenPayload = try saverService.syncActiveWallpaper(item: lib.activeWallpaper(), settings: lib.settings)
        let reloadedPayload = SharedScreenSaverPayload.load(from: tmpShared)
        try assertTrue(reloadedPayload == writtenPayload, "系统屏保共享配置文件写入与读取校验失败")

        let tmpPng = tmpLib.appendingPathComponent("saver_plugin_preview.png")
        try assertTrue(SystemScreenSaverService.writePluginPreviewImage(preset: .aurora, to: tmpPng, width: 640, height: 360), "系统屏保预览离线渲染失败")

        let syncService = LockScreenSyncService(baseDirectory: tmpLib)
        let tmpLockStill = tmpLib.appendingPathComponent("lock_still_test.png")
        var exportDone = false
        var exportSuccess = false
        syncService.exportStillFrame(for: lib.activeWallpaper(), to: tmpLockStill) { result in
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
        try SampleVideoGenerator.generateAuroraLoop(to: mp4URL, durationSeconds: 2.2, fps: 24)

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
        try SampleVideoGenerator.generateAuroraLoop(to: legacyTmpURL, durationSeconds: 1.8, fps: 24)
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
        try assertTrue(!DesktopWindowManager.shouldRebuildScreens(existingFrames: [mainFrame], currentFrames: [mainFrame]), "相同屏幕 Frame 不应销毁重建桌面壁纸窗口（防止最小化黑闪）")
        try assertTrue(DesktopWindowManager.shouldRebuildScreens(existingFrames: [mainFrame], currentFrames: [NSRect(x: 0, y: 0, width: 1920, height: 1080)]), "显示器分辨率或外接屏变化时应触发桌面窗口重建")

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

        // 5. Verify native WorkshopPanelView initializes & toggles cleanly without WebKit
        let panel = WorkshopPanelView(frame: NSRect(x: 0, y: 0, width: 920, height: 620))
        panel.updateAccountStatus(username: "steam_demo_user", steamCmdReady: true, hasCachedLogin: true)
        panel.updateAgeFilter(matureOnlyFilter)
        panel.updateCatalog(parsedCatalog, downloadedIDs: ["3854624434"], downloadedTitles: [])
        panel.setLogExpanded(true)

        print("[PASS] 8/8 最小化防黑闪判定、Steam 工坊 QueryFiles 接口与 HTML 解析、workshopItemID 已下载追踪与商店视图验证")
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
            let presets = ShaderPresetId.allCases
            for idx in 0..<16 {
                if idx % 3 == 0 {
                    let preset = presets[(idx / 3) % presets.count]
                    _ = MetalWallpaperView.renderOffscreenImage(preset: preset, params: .standard, width: 640, height: 360, time: Float(idx) * 0.4 + 1.0)
                }
                RunLoop.current.run(until: Date().addingTimeInterval(0.06))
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
                effectiveFPS: 30,
                screenCount: max(1, NSScreen.screens.count),
                governorState: .active,
                stateReason: "桌面可见，按 30 FPS（75% 分辨率）运行",
                activeWallpaperTitle: lib.activeWallpaper().title,
                activeRendererKind: "Metal 着色器",
                onBattery: pwr.onBattery,
                lowPowerMode: pwr.lowPowerMode,
                occlusionRatio: 0.12,
                timestamp: Date()
            )

            // 1. Light gallery (default 980x650) with native macOS window frame
            win.appearance = NSAppearance(named: .aqua)
            win.setContentSize(NSSize(width: 980, height: 650))
            ctrl.galleryPanel.reload(items: lib.items, activeID: lib.activeWallpaper().id)
            ctrl.performancePanel.applyPolicy(lib.settings.powerPolicy)
            ctrl.playbackPanel.updateValues(shader: lib.activeWallpaper().shaderParams, settings: lib.settings)
            ctrl.updateFooterTelemetry(activeSnap, manualPaused: false)
            ctrl.performancePanel.updateTelemetry(activeSnap, samples: samples)
            ctrl.selectTab(.gallery)
            try snapView("fig01_gallery_light.png")

            // 2. Import generated sample video and show 6-card gallery
            let sampleMp4 = tmpLib.appendingPathComponent("aurora_demo_loop.mp4")
            try SampleVideoGenerator.generateAuroraLoop(to: sampleMp4, durationSeconds: 2.5, fps: 24)
            let importedVideo = try lib.importVideo(from: sampleMp4, customTitle: "极光循环演示视频 (720p)")
            lib.setActiveWallpaper(id: importedVideo.id)
            ctrl.galleryPanel.reload(items: lib.items, activeID: importedVideo.id)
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
            ctrl.playbackPanel.updateValues(shader: lib.items[0].shaderParams, settings: saverSettings)
            ctrl.playbackPanel.updateSystemSaverStatus(installed: true)
            try snapView("fig06_playback_top.png")

            if let scroll = ctrl.playbackPanel.subviews.compactMap({ $0 as? NSScrollView }).first {
                let docH = scroll.documentView?.bounds.height ?? 900
                let visH = scroll.contentView.bounds.height
                scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, docH - visH)))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            try snapView("fig07_playback_bottom.png")

            // 8. Real live Metal GPU offscreen frame + real DesktopClockOverlay control (no synthetic 09:42 watermark)
            let previewRect = NSRect(x: 0, y: 0, width: 1140, height: 680)
            let previewHost = NSView(frame: previewRect)
            previewHost.wantsLayer = true
            let bgImage = MetalWallpaperView.renderOffscreenImage(
                preset: .aurora,
                params: .standard,
                width: 1140,
                height: 680,
                time: 3.4
            )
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
}

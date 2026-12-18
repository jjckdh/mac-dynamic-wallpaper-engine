import AppKit
import Foundation

enum SteamWorkshopError: LocalizedError {
    case steamCmdNotFound
    case emptyUsername
    case emptyItemIDs
    case downloadCancelled
    case steamCmdExecutionFailed(Int32, String)
    case noDownloadedDirectoriesFound
    case authenticationRequired(String)

    var errorDescription: String? {
        switch self {
        case .steamCmdNotFound:
            return "未检测到官方 SteamCMD，请先点击“一键安装官方 SteamCMD”或手动指定路径。"
        case .emptyUsername:
            return "请填写已拥有正版壁纸引擎的 Steam 账号用户名。"
        case .emptyItemIDs:
            return "请输入至少一个 Steam 创意工坊链接（?id=...）或纯数字物品 ID。"
        case .downloadCancelled:
            return "已手动停止当前 SteamCMD 下载任务。"
        case .steamCmdExecutionFailed(let code, let detail):
            return "SteamCMD 退出异常（退出码 \(code)）：\(detail)"
        case .noDownloadedDirectoriesFound:
            return "SteamCMD 运行结束，但未在 431960 缓存目录中发现对应物品文件（请检查账号权限或手机令牌确认是否完成）。"
        case .authenticationRequired(let detail):
            return "Steam 登录凭证未就绪或已失效（\(detail)），请重新验证一次账号（成功后后续下载将自动免密复用本地凭证）。"
        }
    }
}

final class SteamWorkshopService {
    static let workshopAppID = "431960"
    static let workshopBrowseURL = URL(string: "https://steamcommunity.com/app/431960/workshop/")!
    static let workshopVideoBrowseURL = URL(string: "https://steamcommunity.com/app/431960/workshop/?browsesort=trend&section=readytouseitems&requiredtags%5B%5D=Video")!
    static let workshopMySubscriptionsURL = URL(string: "https://steamcommunity.com/my/myworkshopfiles/?appid=431960&browsefilter=mysubscriptions")!
    static let officialSteamCmdTarballURL = URL(string: "https://steamcdn-a.akamaihd.net/client/installer/steamcmd_osx.tar.gz")!
    #if arch(arm64)
    static let officialDepotDownloaderZipURL = URL(string: "https://github.com/SteamRE/DepotDownloader/releases/latest/download/DepotDownloader-macos-arm64.zip")!
    #else
    static let officialDepotDownloaderZipURL = URL(string: "https://github.com/SteamRE/DepotDownloader/releases/latest/download/DepotDownloader-macos-x64.zip")!
    #endif

    let baseDirectory: URL
    let steamCmdDirectory: URL
    let depotDownloaderDirectory: URL
    let depotDownloaderHomeDirectory: URL
    let workshopCacheDirectory: URL
    let configURL: URL
    let unifiedSessionURL: URL

    var settings: WorkshopSettings = .defaultSettings
    private(set) var unifiedSession: SteamUnifiedSession?

    private let stateQueue = DispatchQueue(label: "cn.ncu.mdwe.steamcmd.state")
    private var activeProcess: Process?
    private var cancelRequested = false
    private var activeQRProcess: Process?
    private var qrCancelRequested = false
    private var qrSessionGeneration = 0
    private let injectedDownloadsDirectory: URL?
    private let previewCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 48
        return cache
    }()

    init(baseDirectory: URL, preferredDownloadsDirectory: URL? = nil) {
        self.baseDirectory = baseDirectory
        self.steamCmdDirectory = baseDirectory.appendingPathComponent("steamcmd", isDirectory: true)
        self.depotDownloaderDirectory = baseDirectory.appendingPathComponent("depotdownloader", isDirectory: true)
        self.depotDownloaderHomeDirectory = baseDirectory.appendingPathComponent("depotdownloader_home", isDirectory: true)
        self.workshopCacheDirectory = baseDirectory.appendingPathComponent("workshop_cache", isDirectory: true)
        self.configURL = baseDirectory.appendingPathComponent("workshop_config.json")
        self.unifiedSessionURL = baseDirectory.appendingPathComponent("steam_auth_session.json")
        self.injectedDownloadsDirectory = preferredDownloadsDirectory
        ensureDirectories()
        loadSettings()
        loadUnifiedSession()
    }

    func resolvedDownloadsDirectory() -> URL {
        let fm = FileManager.default
        if let injected = injectedDownloadsDirectory {
            try? fm.createDirectory(at: injected, withIntermediateDirectories: true)
            return injected
        }

        if let custom = settings.customDownloadDirectory?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            let customURL = URL(fileURLWithPath: custom, isDirectory: true)
            if (try? fm.createDirectory(at: customURL, withIntermediateDirectories: true)) != nil,
               fm.isWritableFile(atPath: customURL.path) {
                return customURL
            }
        }

        let appParent = Bundle.main.bundleURL.deletingLastPathComponent()
        if !appParent.path.contains("/AppTranslocation/")
            && !appParent.path.hasPrefix("/private/var/folders/")
            && !appParent.path.hasPrefix("/var/folders/")
            && fm.isWritableFile(atPath: appParent.path) {
            let siblingDir = appParent.appendingPathComponent("Steam工坊壁纸", isDirectory: true)
            if (try? fm.createDirectory(at: siblingDir, withIntermediateDirectories: true)) != nil,
               fm.isWritableFile(atPath: siblingDir.path) {
                return siblingDir
            }
        }

        let moviesFallback = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Movies/Mac动态壁纸引擎-工坊壁纸", isDirectory: true)
        try? fm.createDirectory(at: moviesFallback, withIntermediateDirectories: true)
        return moviesFallback
    }

    func openDownloadsDirectoryInFinder() {
        let dir = resolvedDownloadsDirectory()
        NSWorkspace.shared.open(dir)
    }

    func cleanupCachedWorkshopFolder(itemID: String) {
        let cleanID = itemID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else { return }
        let cachedItemDir = workshopCacheDirectory
            .appendingPathComponent("steamapps/workshop/content/\(Self.workshopAppID)", isDirectory: true)
            .appendingPathComponent(cleanID, isDirectory: true)
        if FileManager.default.fileExists(atPath: cachedItemDir.path) {
            try? FileManager.default.removeItem(at: cachedItemDir)
        }
    }

    private func ensureDirectories() {
        let fm = FileManager.default
        try? fm.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        try? fm.createDirectory(at: steamCmdDirectory, withIntermediateDirectories: true)
        try? fm.createDirectory(at: depotDownloaderDirectory, withIntermediateDirectories: true)
        try? fm.createDirectory(at: depotDownloaderHomeDirectory, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: depotDownloaderHomeDirectory.path)
        try? fm.createDirectory(at: workshopCacheDirectory, withIntermediateDirectories: true)
    }

    func loadSettings() {
        if let data = try? Data(contentsOf: configURL),
           let decoded = try? JSONDecoder().decode(WorkshopSettings.self, from: data) {
            settings = decoded
        }
    }

    func saveSettings() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(settings) {
            try? data.write(to: configURL, options: .atomic)
        }
    }

    func loadUnifiedSession() {
        if let data = try? Data(contentsOf: unifiedSessionURL),
           let decoded = try? JSONDecoder().decode(SteamUnifiedSession.self, from: data),
           decoded.isValid {
            unifiedSession = decoded
        } else {
            unifiedSession = nil
        }
    }

    func saveUnifiedSession(_ session: SteamUnifiedSession) {
        guard session.isValid else { return }
        unifiedSession = session
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(session) {
            try? data.write(to: unifiedSessionURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: unifiedSessionURL.path)
        }
    }

    func logoutUnifiedAccount() {
        unifiedSession = nil
        try? FileManager.default.removeItem(at: unifiedSessionURL)
        try? FileManager.default.removeItem(at: baseDirectory.appendingPathComponent("workshop_web_session.json"))
        try? FileManager.default.removeItem(at: depotDownloaderHomeDirectory)
        for accountConfigURL in SteamAccountStoreParser.findAllAccountConfigFiles(extraRoots: [depotDownloaderHomeDirectory]) {
            try? FileManager.default.removeItem(at: accountConfigURL)
        }
        ensureDirectories()
        settings.steamUsername = ""
        settings.lastLoginVerifiedAt = nil
        saveSettings()
    }

    func hasUnifiedLogin() -> Bool {
        unifiedSession?.isValid == true
    }

    func resolveDepotDownloaderExecutable() -> URL? {
        let fm = FileManager.default
        let candidates = [
            depotDownloaderDirectory.appendingPathComponent("DepotDownloader"),
            URL(fileURLWithPath: "/opt/homebrew/bin/DepotDownloader"),
            URL(fileURLWithPath: "/usr/local/bin/DepotDownloader"),
        ]
        for candidate in candidates where fm.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        return nil
    }

    private func depotDownloaderEnvironment() -> [String: String] {
        ProcessInfo.processInfo.environment
    }

    func installDepotDownloader(
        logHandler: @escaping (String) -> Void,
        completion: @escaping (Result<URL, Error>) -> Void
    ) {
        ensureDirectories()
        DispatchQueue.main.async {
            logHandler("[安装] 正在从 GitHub (SteamRE/DepotDownloader) 下载 macOS 原生组件...")
        }

        let task = URLSession.shared.downloadTask(with: Self.officialDepotDownloaderZipURL) { [weak self] tmpURL, _, error in
            guard let self else { return }
            if let error {
                DispatchQueue.main.async {
                    logHandler("[错误] 下载 DepotDownloader 失败：\(error.localizedDescription)")
                    completion(.failure(error))
                }
                return
            }
            guard let tmpURL else {
                let err = NSError(domain: "SteamWorkshopService", code: 20, userInfo: [NSLocalizedDescriptionKey: "下载临时文件为空"])
                DispatchQueue.main.async { completion(.failure(err)) }
                return
            }

            let zipCopy = self.baseDirectory.appendingPathComponent("depotdownloader_\(UUID().uuidString).zip")
            let fm = FileManager.default
            do {
                try fm.copyItem(at: tmpURL, to: zipCopy)
                defer { try? fm.removeItem(at: zipCopy) }

                if fm.fileExists(atPath: self.depotDownloaderDirectory.path) {
                    try? fm.removeItem(at: self.depotDownloaderDirectory)
                }
                try fm.createDirectory(at: self.depotDownloaderDirectory, withIntermediateDirectories: true)

                let ditto = Process()
                ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                ditto.arguments = ["-xk", zipCopy.path, self.depotDownloaderDirectory.path]
                try ditto.run()
                ditto.waitUntilExit()

                guard ditto.terminationStatus == 0 else {
                    throw NSError(
                        domain: "SteamWorkshopService",
                        code: 21,
                        userInfo: [NSLocalizedDescriptionKey: "解压 DepotDownloader 失败（退出码 \(ditto.terminationStatus)）"]
                    )
                }

                let binURL = self.depotDownloaderDirectory.appendingPathComponent("DepotDownloader")
                guard fm.fileExists(atPath: binURL.path) else {
                    throw NSError(
                        domain: "SteamWorkshopService",
                        code: 22,
                        userInfo: [NSLocalizedDescriptionKey: "解压后未找到 DepotDownloader 可执行文件"]
                    )
                }
                try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binURL.path)

                let xattr = Process()
                xattr.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
                xattr.arguments = ["-dr", "com.apple.quarantine", self.depotDownloaderDirectory.path]
                try? xattr.run()
                xattr.waitUntilExit()

                DispatchQueue.main.async {
                    logHandler("[完成] DepotDownloader 已就绪：\(binURL.path)")
                    completion(.success(binURL))
                }
            } catch {
                try? fm.removeItem(at: zipCopy)
                DispatchQueue.main.async {
                    logHandler("[错误] 安装 DepotDownloader 失败：\(error.localizedDescription)")
                    completion(.failure(error))
                }
            }
        }
        task.resume()
    }

    func cancelActiveQRLogin() {
        stateQueue.sync {
            qrCancelRequested = true
            qrSessionGeneration += 1
            activeQRProcess?.terminate()
        }
    }

    func startQRLogin(
        onStatus: @escaping (String) -> Void,
        onQRImage: @escaping (NSImage) -> Void,
        logHandler: @escaping (String) -> Void,
        completion: @escaping (Result<SteamUnifiedSession, Error>) -> Void
    ) {
        let generation: Int = stateQueue.sync {
            qrCancelRequested = false
            qrSessionGeneration += 1
            return qrSessionGeneration
        }

        func isCurrentGeneration() -> Bool {
            stateQueue.sync { self.qrSessionGeneration == generation }
        }

        func runQRProcess(execURL: URL) {
            guard isCurrentGeneration() else { return }
            ensureDirectories()
            for file in SteamAccountStoreParser.findAllAccountConfigFiles(extraRoots: [self.depotDownloaderHomeDirectory]) {
                let data = try? Data(contentsOf: file)
                let valid = data.map { !$0.isEmpty && !SteamAccountStoreParser.parseLoginTokens(fromAccountConfigData: $0).isEmpty } ?? false
                if !valid {
                    try? FileManager.default.removeItem(at: file)
                }
            }
            DispatchQueue.main.async {
                guard isCurrentGeneration() else { return }
                onStatus("正在向 Steam 请求登录二维码...")
                logHandler("[扫码] 正在启动统一扫码认证流程...")
            }

            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self, isCurrentGeneration() else { return }
                let proc = Process()
                proc.executableURL = execURL
                proc.arguments = ["-app", Self.workshopAppID, "-os", "windows", "-manifest-only", "-qr", "-remember-password"]
                proc.currentDirectoryURL = self.depotDownloaderHomeDirectory
                proc.environment = self.depotDownloaderEnvironment()
                proc.standardInput = FileHandle.nullDevice

                let outPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = outPipe

                self.stateQueue.sync {
                    if self.qrSessionGeneration == generation {
                        self.qrCancelRequested = false
                        self.activeQRProcess = proc
                    }
                }

                let parseQueue = DispatchQueue(label: "cn.ncu.mdwe.qrparse")
                let processStartTime = Date()
                var lineBuffer = ""
                var collectingQR = false
                var qrLines: [String] = []
                var qrDebounceWork: DispatchWorkItem?
                var detectedAccountName: String?
                var loginConfirmed = false
                var terminateScheduled = false

                func scheduleFinishAfterAccountConfigFlush() {
                    guard !terminateScheduled else { return }
                    terminateScheduled = true
                    DispatchQueue.global(qos: .userInitiated).async { [weak proc] in
                        let deadline = Date().addingTimeInterval(12.0)
                        var confirmedValid = false
                        while Date() < deadline {
                            guard isCurrentGeneration() else { return }
                            if proc?.isRunning != true {
                                break
                            }
                            let files = SteamAccountStoreParser.findAllAccountConfigFiles(extraRoots: [self.depotDownloaderHomeDirectory])
                            let hasValid = files.contains { url in
                                let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                                guard mtime >= processStartTime.addingTimeInterval(-1.0),
                                      let data = try? Data(contentsOf: url),
                                      data.count >= 64 else {
                                    return false
                                }
                                let tokens = SteamAccountStoreParser.parseLoginTokens(fromAccountConfigData: data)
                                return tokens.values.contains { (SteamAccountStoreParser.decodeJWTPayload($0)?.steamID ?? 0) > 0 }
                            }
                            if hasValid {
                                confirmedValid = true
                                break
                            }
                            Thread.sleep(forTimeInterval: 0.4)
                        }
                        if confirmedValid {
                            Thread.sleep(forTimeInterval: 0.5)
                        }
                        if isCurrentGeneration(), proc?.isRunning == true {
                            proc?.terminate()
                        }
                    }
                }

                func flushQRIfReady() {
                    guard isCurrentGeneration(), !qrLines.isEmpty else { return }
                    let snapshot = qrLines
                    qrLines = []
                    collectingQR = false
                    if let img = SteamAccountStoreParser.renderQRImage(fromUnicodeHalfBlockLines: snapshot) {
                        DispatchQueue.main.async {
                            guard isCurrentGeneration() else { return }
                            onQRImage(img)
                        }
                    }
                }

                func processLine(_ rawLine: String) {
                    guard isCurrentGeneration() else { return }
                    let clean = SteamAccountStoreParser.stripANSIEscapes(rawLine).replacingOccurrences(of: "\r", with: "")
                    let trimmed = clean.trimmingCharacters(in: .whitespacesAndNewlines)

                    if clean.contains("Use the Steam Mobile App to sign in") || clean.contains("The QR code has changed") {
                        qrDebounceWork?.cancel()
                        collectingQR = true
                        qrLines = []
                        DispatchQueue.main.async {
                            guard isCurrentGeneration() else { return }
                            onStatus("请打开手机 Steam App 扫一扫确认登录")
                        }
                        return
                    }

                    if collectingQR {
                        if SteamAccountStoreParser.isQRHalfBlockLine(clean) {
                            qrLines.append(clean)
                            qrDebounceWork?.cancel()
                            let work = DispatchWorkItem {
                                flushQRIfReady()
                            }
                            qrDebounceWork = work
                            parseQueue.asyncAfter(deadline: .now() + 0.25, execute: work)
                            return
                        } else if !trimmed.isEmpty {
                            qrDebounceWork?.cancel()
                            flushQRIfReady()
                        } else if qrLines.count >= 15 {
                            qrDebounceWork?.cancel()
                            flushQRIfReady()
                            return
                        }
                    }

                    if !trimmed.isEmpty {
                        DispatchQueue.main.async {
                            guard isCurrentGeneration() else { return }
                            logHandler("[扫码] \(trimmed)")
                        }
                    }

                    if let range = trimmed.range(of: "Success! Next time you can login with -username ") {
                        let rest = String(trimmed[range.upperBound...])
                        if let parsedUser = rest.split(separator: " ").first.map(String.init), !parsedUser.isEmpty {
                            detectedAccountName = parsedUser
                        }
                        loginConfirmed = true
                        DispatchQueue.main.async {
                            guard isCurrentGeneration() else { return }
                            onStatus("已确认，正在同步登录态...")
                        }
                        scheduleFinishAfterAccountConfigFlush()
                    } else if trimmed.hasPrefix("Logging '") {
                        let afterPrefix = trimmed.dropFirst("Logging '".count)
                        if let endQuote = afterPrefix.firstIndex(of: "'") {
                            let acct = String(afterPrefix[..<endQuote])
                            if !acct.isEmpty && detectedAccountName == nil {
                                detectedAccountName = acct
                            }
                        }
                        loginConfirmed = true
                        DispatchQueue.main.async {
                            guard isCurrentGeneration() else { return }
                            onStatus("已确认，正在同步登录态...")
                        }
                        scheduleFinishAfterAccountConfigFlush()
                    } else if trimmed.contains("Got session token") {
                        loginConfirmed = true
                        DispatchQueue.main.async {
                            guard isCurrentGeneration() else { return }
                            onStatus("已确认，正在同步登录态...")
                        }
                        scheduleFinishAfterAccountConfigFlush()
                    }
                }

                outPipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
                    parseQueue.async {
                        lineBuffer.append(chunk)
                        while let nl = lineBuffer.firstIndex(of: "\n") {
                            let line = String(lineBuffer[..<nl])
                            lineBuffer.removeSubrange(...nl)
                            processLine(line)
                        }
                    }
                }

                do {
                    try proc.run()
                    proc.waitUntilExit()
                } catch {
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    self.stateQueue.sync {
                        if self.activeQRProcess === proc {
                            self.activeQRProcess = nil
                        }
                    }
                    guard isCurrentGeneration() else { return }
                    DispatchQueue.main.async { completion(.failure(error)) }
                    return
                }

                outPipe.fileHandleForReading.readabilityHandler = nil
                parseQueue.sync {
                    if !lineBuffer.isEmpty {
                        processLine(lineBuffer)
                        lineBuffer = ""
                    }
                    qrDebounceWork?.cancel()
                    flushQRIfReady()
                }

                let wasCancelled = self.stateQueue.sync { () -> Bool in
                    if self.activeQRProcess === proc {
                        self.activeQRProcess = nil
                    }
                    return self.qrCancelRequested || self.qrSessionGeneration != generation
                }

                guard isCurrentGeneration() else { return }

                if wasCancelled && !loginConfirmed {
                    DispatchQueue.main.async {
                        completion(.failure(SteamWorkshopError.downloadCancelled))
                    }
                    return
                }

                let configFiles = SteamAccountStoreParser.findAllAccountConfigFiles(extraRoots: [self.depotDownloaderHomeDirectory])
                var tokenPair: (account: String, token: String)?
                for file in configFiles {
                    if let data = try? Data(contentsOf: file) {
                        let tokens = SteamAccountStoreParser.parseLoginTokens(fromAccountConfigData: data)
                        if let acct = detectedAccountName,
                           let match = tokens.first(where: { $0.key.caseInsensitiveCompare(acct) == .orderedSame }) {
                            tokenPair = (match.key, match.value)
                            break
                        } else if let first = tokens.first {
                            tokenPair = (first.key, first.value)
                            break
                        }
                    }
                }

                guard let picked = tokenPair,
                      let jwtInfo = SteamAccountStoreParser.decodeJWTPayload(picked.token) else {
                    let err = NSError(
                        domain: "SteamWorkshopService",
                        code: 23,
                        userInfo: [NSLocalizedDescriptionKey: "未能在本地读取到 Steam 登录凭证，请刷新二维码重试"]
                    )
                    DispatchQueue.main.async { completion(.failure(err)) }
                    return
                }

                DispatchQueue.main.async {
                    guard isCurrentGeneration() else { return }
                    onStatus("正在同步创意工坊网页访问令牌...")
                }

                SteamCMWebTokenClient.generateWebAccessToken(
                    steamID: jwtInfo.steamID,
                    refreshToken: picked.token,
                    timeout: 10.0
                ) { [weak self] tokenResult in
                    guard let self, isCurrentGeneration() else { return }
                    let finalRefresh: String
                    let finalAccess: String
                    let accessExp: Date?
                    var transientWarning: String? = nil

                    switch tokenResult {
                    case .success(let pair):
                        finalAccess = pair.accessToken
                        finalRefresh = (pair.renewedRefreshToken?.isEmpty == false) ? pair.renewedRefreshToken! : picked.token
                        accessExp = SteamAccountStoreParser.decodeJWTPayload(finalAccess)?.exp ?? Date().addingTimeInterval(20 * 3600)
                    case .failure(let err):
                        let nsErr = err as NSError
                        let explicitInvalidToken = (nsErr.domain == "SteamCMWebTokenClient") && [5, 63, 84, 85].contains(nsErr.code)
                        if explicitInvalidToken {
                            DispatchQueue.main.async {
                                logHandler("[警告] 同步网页令牌失败：\(err.localizedDescription)")
                                completion(.failure(err))
                            }
                            return
                        }
                        finalRefresh = picked.token
                        finalAccess = ""
                        accessExp = nil
                        transientWarning = err.localizedDescription
                    }

                    let session = SteamUnifiedSession(
                        accountName: picked.account,
                        steamID: jwtInfo.steamID,
                        refreshToken: finalRefresh,
                        accessToken: finalAccess,
                        accessTokenExpiresAt: accessExp,
                        savedAt: Date()
                    )
                    self.saveUnifiedSession(session)
                    self.settings.steamUsername = picked.account
                    self.settings.lastLoginVerifiedAt = Date()
                    self.saveSettings()

                    DispatchQueue.main.async {
                        if let warn = transientWarning {
                            logHandler("[提示] 扫码登录已成功，刷新列表时将自动重试同步分级会话（原因：\(warn)）")
                        } else {
                            logHandler("[完成] 已通过二维码统一登录 Steam 账号「\(picked.account)」（工坊浏览与下载已同步就绪）。")
                        }
                        completion(.success(session))
                    }
                }
            }
        }

        if let existing = resolveDepotDownloaderExecutable() {
            runQRProcess(execURL: existing)
        } else {
            DispatchQueue.main.async {
                onStatus("首次使用正在下载 Steam 扫码组件...")
            }
            installDepotDownloader(logHandler: logHandler) { result in
                switch result {
                case .success(let execURL):
                    runQRProcess(execURL: execURL)
                case .failure(let error):
                    completion(.failure(error))
                }
            }
        }
    }

    func ensureFreshWebAccessToken(forceRefresh: Bool = false, completion: @escaping (SteamUnifiedSession?) -> Void) {
        guard let current = unifiedSession, current.isValid else {
            completion(nil)
            return
        }
        if !forceRefresh && !current.needsAccessTokenRefresh {
            completion(current)
            return
        }
        SteamCMWebTokenClient.generateWebAccessToken(
            steamID: current.steamID,
            refreshToken: current.refreshToken
        ) { [weak self] result in
            guard let self else {
                completion(nil)
                return
            }
            switch result {
            case .success(let pair):
                var updated = current
                updated.accessToken = pair.accessToken
                if let renewed = pair.renewedRefreshToken, !renewed.isEmpty {
                    updated.refreshToken = renewed
                }
                updated.accessTokenExpiresAt = SteamAccountStoreParser.decodeJWTPayload(pair.accessToken)?.exp
                    ?? Date().addingTimeInterval(20 * 3600)
                updated.savedAt = Date()
                self.saveUnifiedSession(updated)
                completion(updated)
            case .failure:
                if !forceRefresh && !current.accessToken.isEmpty {
                    completion(current)
                } else {
                    completion(nil)
                }
            }
        }
    }

    func resolveSteamCmdExecutable() -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let custom = settings.customSteamCmdPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            candidates.append(URL(fileURLWithPath: custom))
        }
        candidates.append(steamCmdDirectory.appendingPathComponent("steamcmd.sh"))
        candidates.append(URL(fileURLWithPath: "/opt/homebrew/bin/steamcmd"))
        candidates.append(URL(fileURLWithPath: "/usr/local/bin/steamcmd"))
        candidates.append(
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("steamcmd", isDirectory: true)
                .appendingPathComponent("steamcmd.sh")
        )

        for candidate in candidates where fm.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        return nil
    }

    func defaultLocalWorkshopDirectory() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Steam/steamapps/workshop/content/\(Self.workshopAppID)", isDirectory: true)
    }

    func openWorkshopInBrowser() {
        NSWorkspace.shared.open(Self.workshopBrowseURL)
    }

    static func isAuthenticationErrorOutput(_ output: String) -> Bool {
        let lower = output.lowercased()
        let isDownloadingPhase = lower.contains("downloading item")
        if !isDownloadingPhase {
            let authKeywords = [
                "cached credentials not found",
                "invalid password",
                "two-factor",
                "steam guard",
                "account logon denied",
                "failed login",
                "login failure",
                "rate limit exceeded",
                "invalid login auth code",
                "expired",
                "authentication failed",
                "unable to login"
            ]
            if authKeywords.contains(where: { lower.contains($0) }) {
                return true
            }
        }
        if lower.contains("error (timeout)")
            && !lower.contains("waiting for user info")
            && !isDownloadingPhase {
            return true
        }
        return false
    }

    func hasCachedSteamCredentials(for username: String? = nil) -> Bool {
        if let session = unifiedSession, session.isValid {
            if let explicit = username?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
                if session.accountName.caseInsensitiveCompare(explicit) == .orderedSame {
                    return true
                }
            } else {
                return true
            }
        }
        let targetUser = (username ?? settings.steamUsername)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetUser.isEmpty else { return false }

        let userTokenKey = "\"\(targetUser.lowercased())\""
        let configCandidates = [
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/Steam/config/config.vdf"),
            steamCmdDirectory.appendingPathComponent("config/config.vdf")
        ]
        for candidate in configCandidates {
            guard FileManager.default.fileExists(atPath: candidate.path),
                  let content = try? String(contentsOf: candidate, encoding: .utf8) else {
                continue
            }
            if content.contains("\"ConnectCache\"") && content.lowercased().contains(userTokenKey) {
                return true
            }
        }
        return settings.lastLoginVerifiedAt != nil
    }

    static func extractWorkshopIDs(from rawInput: String) -> [String] {
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;，；"))
        let tokens = rawInput.components(separatedBy: separators)
        let urlRegex = try? NSRegularExpression(pattern: "[?&]id=(\\d{4,15})", options: [.caseInsensitive])

        var seen: Set<String> = []
        var ordered: [String] = []

        func appendUnique(_ id: String) {
            if seen.insert(id).inserted {
                ordered.append(id)
            }
        }

        for rawToken in tokens {
            let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else { continue }

            if let regex = urlRegex {
                let nsRange = NSRange(token.startIndex..<token.endIndex, in: token)
                let matches = regex.matches(in: token, options: [], range: nsRange)
                if !matches.isEmpty {
                    for match in matches where match.numberOfRanges >= 2 {
                        if let range = Range(match.range(at: 1), in: token) {
                            appendUnique(String(token[range]))
                        }
                    }
                    continue
                }
            }

            if token.count >= 4, token.allSatisfy({ $0.isASCII && $0.isNumber }) {
                appendUnique(token)
            }
        }
        return ordered
    }

    static func buildSteamCmdArguments(
        installDir: URL,
        username: String,
        password: String?,
        guardCode: String?,
        itemIDs: [String]
    ) -> [String] {
        var args: [String] = [
            "+@sSteamCmdForcePlatformType", "windows",
            "+force_install_dir", installDir.path,
            "+login", username.trimmingCharacters(in: .whitespacesAndNewlines)
        ]
        if let pw = password?.trimmingCharacters(in: .whitespacesAndNewlines), !pw.isEmpty {
            args.append(pw)
        }
        if let code = guardCode?.trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty {
            args.append(code)
        }
        for id in itemIDs {
            args.append("+workshop_download_item")
            args.append(Self.workshopAppID)
            args.append(id)
        }
        args.append("+quit")
        return args
    }

    static func buildLoginVerifyArguments(
        username: String,
        password: String?,
        guardCode: String?
    ) -> [String] {
        var args: [String] = [
            "+@sSteamCmdForcePlatformType", "windows",
            "+login", username.trimmingCharacters(in: .whitespacesAndNewlines)
        ]
        if let pw = password?.trimmingCharacters(in: .whitespacesAndNewlines), !pw.isEmpty {
            args.append(pw)
        }
        if let code = guardCode?.trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty {
            args.append(code)
        }
        args.append("+quit")
        return args
    }

    func verifyAndCacheLogin(
        username: String,
        password: String?,
        guardCode: String?,
        logHandler: @escaping (String) -> Void,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanUser.isEmpty else {
            DispatchQueue.main.async { completion(.failure(SteamWorkshopError.emptyUsername)) }
            return
        }

        let cleanPW = password?.trimmingCharacters(in: .whitespacesAndNewlines)

        func runLoginCheck(execURL: URL) {
            ensureDirectories()
            settings.steamUsername = cleanUser
            saveSettings()

            let args = Self.buildLoginVerifyArguments(username: cleanUser, password: cleanPW, guardCode: guardCode)
            let secretCode = guardCode?.trimmingCharacters(in: .whitespacesAndNewlines)

            func sanitize(_ raw: String) -> String {
                var masked = raw
                if let pw = cleanPW, !pw.isEmpty {
                    masked = masked.replacingOccurrences(of: pw, with: "***")
                }
                if let code = secretCode, !code.isEmpty {
                    masked = masked.replacingOccurrences(of: code, with: "***")
                }
                return masked
            }

            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else { return }
                let proc = Process()
                proc.executableURL = execURL
                proc.arguments = args
                proc.currentDirectoryURL = execURL.deletingLastPathComponent()
                proc.standardInput = FileHandle.nullDevice

                let outPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = outPipe

                self.stateQueue.sync {
                    self.cancelRequested = false
                    self.activeProcess = proc
                }

                DispatchQueue.main.async {
                    logHandler("[登录] 正在通过官方 SteamCMD 验证账号（\(cleanUser)）...")
                    logHandler("[提示] 如账号开启了手机令牌，请在 Steam 手机 App 中点击确认登录...")
                }

                var collectedTail = ""
                outPipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
                    let safe = sanitize(chunk)
                    let lines = safe.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                    if !lines.isEmpty {
                        collectedTail = (collectedTail + "\n" + lines.joined(separator: "\n")).suffix(2000).description
                        DispatchQueue.main.async {
                            for line in lines {
                                logHandler(line)
                            }
                        }
                    }
                }

                do {
                    try proc.run()
                    proc.waitUntilExit()
                } catch {
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    self.stateQueue.sync { self.activeProcess = nil }
                    DispatchQueue.main.async { completion(.failure(error)) }
                    return
                }

                outPipe.fileHandleForReading.readabilityHandler = nil
                let wasCancelled = self.stateQueue.sync { () -> Bool in
                    self.activeProcess = nil
                    return self.cancelRequested
                }

                if wasCancelled {
                    DispatchQueue.main.async { completion(.failure(SteamWorkshopError.downloadCancelled)) }
                } else if proc.terminationStatus == 0 && !Self.isAuthenticationErrorOutput(collectedTail) {
                    self.settings.lastLoginVerifiedAt = Date()
                    self.saveSettings()
                    DispatchQueue.main.async {
                        logHandler("[完成] Steam 账号（\(cleanUser)）已验证并缓存登录态。")
                        completion(.success(()))
                    }
                } else {
                    let tailHint = collectedTail.components(separatedBy: .newlines).last ?? "登录验证未通过，请检查账号/密码/令牌"
                    if Self.isAuthenticationErrorOutput(collectedTail) || proc.terminationStatus != 0 {
                        self.settings.lastLoginVerifiedAt = nil
                        self.saveSettings()
                    }
                    DispatchQueue.main.async {
                        completion(.failure(SteamWorkshopError.authenticationRequired(tailHint)))
                    }
                }
            }
        }

        if let existing = resolveSteamCmdExecutable() {
            runLoginCheck(execURL: existing)
        } else {
            installOfficialSteamCMD(logHandler: logHandler) { result in
                switch result {
                case .success(let execURL):
                    runLoginCheck(execURL: execURL)
                case .failure(let error):
                    completion(.failure(error))
                }
            }
        }
    }

    func ensureReadyAndDownload(
        itemIDs: [String],
        username: String?,
        password: String?,
        guardCode: String?,
        logHandler: @escaping (String) -> Void,
        completion: @escaping (Result<[URL], Error>) -> Void
    ) {
        if let session = unifiedSession, session.isValid, (password?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false) {
            if let execURL = resolveDepotDownloaderExecutable() {
                downloadWorkshopItemsWithDepotDownloader(
                    execURL: execURL,
                    itemIDs: itemIDs,
                    accountName: session.accountName,
                    logHandler: logHandler,
                    completion: completion
                )
                return
            }
            installDepotDownloader(logHandler: logHandler) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let execURL):
                    self.downloadWorkshopItemsWithDepotDownloader(
                        execURL: execURL,
                        itemIDs: itemIDs,
                        accountName: session.accountName,
                        logHandler: logHandler,
                        completion: completion
                    )
                case .failure(let error):
                    completion(.failure(error))
                }
            }
            return
        }

        let effectiveUser = (username?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? username!.trimmingCharacters(in: .whitespacesAndNewlines)
            : settings.steamUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !effectiveUser.isEmpty else {
            DispatchQueue.main.async { completion(.failure(SteamWorkshopError.emptyUsername)) }
            return
        }

        let cleanPW = password?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectivePW = (cleanPW?.isEmpty == false) ? cleanPW : nil

        if resolveSteamCmdExecutable() != nil {
            downloadWorkshopItems(
                itemIDs: itemIDs,
                username: effectiveUser,
                password: effectivePW,
                guardCode: guardCode,
                logHandler: logHandler,
                completion: completion
            )
            return
        }

        installOfficialSteamCMD(logHandler: logHandler) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                self.downloadWorkshopItems(
                    itemIDs: itemIDs,
                    username: effectiveUser,
                    password: effectivePW,
                    guardCode: guardCode,
                    logHandler: logHandler,
                    completion: completion
                )
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    func downloadWorkshopItemsWithDepotDownloader(
        execURL: URL,
        itemIDs: [String],
        accountName: String,
        logHandler: @escaping (String) -> Void,
        completion: @escaping (Result<[URL], Error>) -> Void
    ) {
        let cleanUser = accountName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanUser.isEmpty else {
            DispatchQueue.main.async { completion(.failure(SteamWorkshopError.emptyUsername)) }
            return
        }
        guard !itemIDs.isEmpty else {
            DispatchQueue.main.async { completion(.failure(SteamWorkshopError.emptyItemIDs)) }
            return
        }

        ensureDirectories()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let fm = FileManager.default
            let cacheContentRoot = self.workshopCacheDirectory
                .appendingPathComponent("steamapps/workshop/content/\(Self.workshopAppID)", isDirectory: true)
            try? fm.createDirectory(at: cacheContentRoot, withIntermediateDirectories: true)

            DispatchQueue.main.async {
                logHandler("[启动] 使用扫码登录态（账号: \(cleanUser)）下载工坊物品：\(itemIDs.joined(separator: ", "))")
            }

            var foundDirs: [URL] = []
            var collectedTail = ""
            var lastExitCode: Int32 = 0

            for id in itemIDs {
                let cacheItemDir = cacheContentRoot.appendingPathComponent(id, isDirectory: true)
                try? fm.createDirectory(at: cacheItemDir, withIntermediateDirectories: true)

                let proc = Process()
                proc.executableURL = execURL
                proc.arguments = [
                    "-app", Self.workshopAppID,
                    "-pubfile", id,
                    "-os", "windows",
                    "-username", cleanUser,
                    "-remember-password",
                    "-dir", cacheItemDir.path
                ]
                proc.currentDirectoryURL = self.depotDownloaderHomeDirectory
                proc.environment = self.depotDownloaderEnvironment()
                proc.standardInput = FileHandle.nullDevice

                let outPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = outPipe

                self.stateQueue.sync {
                    self.cancelRequested = false
                    self.activeProcess = proc
                }

                outPipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
                    let lines = chunk.components(separatedBy: .newlines)
                        .map { SteamAccountStoreParser.stripANSIEscapes($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    if !lines.isEmpty {
                        collectedTail = (collectedTail + "\n" + lines.joined(separator: "\n")).suffix(2000).description
                        DispatchQueue.main.async {
                            for line in lines {
                                logHandler(line)
                            }
                        }
                    }
                }

                do {
                    try proc.run()
                    proc.waitUntilExit()
                } catch {
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    self.stateQueue.sync { self.activeProcess = nil }
                    DispatchQueue.main.async { completion(.failure(error)) }
                    return
                }

                outPipe.fileHandleForReading.readabilityHandler = nil
                lastExitCode = proc.terminationStatus
                let wasCancelled = self.stateQueue.sync { () -> Bool in
                    self.activeProcess = nil
                    return self.cancelRequested
                }

                if wasCancelled {
                    DispatchQueue.main.async { completion(.failure(SteamWorkshopError.downloadCancelled)) }
                    return
                }

                if fm.fileExists(atPath: cacheItemDir.appendingPathComponent("project.json").path) {
                    foundDirs.append(cacheItemDir)
                } else if let contents = try? fm.contentsOfDirectory(atPath: cacheItemDir.path), !contents.isEmpty {
                    foundDirs.append(cacheItemDir)
                }
            }

            if !foundDirs.isEmpty {
                self.settings.lastLoginVerifiedAt = Date()
                self.saveSettings()
                DispatchQueue.main.async { completion(.success(foundDirs)) }
            } else if Self.isAuthenticationErrorOutput(collectedTail) {
                let tailHint = collectedTail.components(separatedBy: .newlines).last ?? "登录凭证失效，请重新扫码登录"
                DispatchQueue.main.async { completion(.failure(SteamWorkshopError.authenticationRequired(tailHint))) }
            } else if lastExitCode != 0 {
                let tailHint = collectedTail.components(separatedBy: .newlines).last ?? "请检查日志信息"
                DispatchQueue.main.async { completion(.failure(SteamWorkshopError.steamCmdExecutionFailed(lastExitCode, tailHint))) }
            } else {
                DispatchQueue.main.async { completion(.failure(SteamWorkshopError.noDownloadedDirectoriesFound)) }
            }
        }
    }

    func installOfficialSteamCMD(
        logHandler: @escaping (String) -> Void,
        completion: @escaping (Result<URL, Error>) -> Void
    ) {
        ensureDirectories()
        DispatchQueue.main.async {
            logHandler("[安装] 正在从 Valve 官方 CDN 下载 macOS 版 SteamCMD...")
        }

        let task = URLSession.shared.downloadTask(with: Self.officialSteamCmdTarballURL) { [weak self] tmpURL, _, error in
            guard let self else { return }
            if let error {
                DispatchQueue.main.async {
                    logHandler("[错误] 下载 SteamCMD 失败：\(error.localizedDescription)")
                    completion(.failure(error))
                }
                return
            }
            guard let tmpURL else {
                let err = NSError(domain: "SteamWorkshopService", code: 1, userInfo: [NSLocalizedDescriptionKey: "下载临时文件为空"])
                DispatchQueue.main.async {
                    completion(.failure(err))
                }
                return
            }

            let archiveCopy = self.baseDirectory.appendingPathComponent("steamcmd_osx_\(UUID().uuidString).tar.gz")
            do {
                try FileManager.default.copyItem(at: tmpURL, to: archiveCopy)
                defer { try? FileManager.default.removeItem(at: archiveCopy) }

                DispatchQueue.main.async {
                    logHandler("[安装] 下载完成，正在解压至 \(self.steamCmdDirectory.lastPathComponent)/ ...")
                }

                let tar = Process()
                tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
                tar.arguments = ["-xzf", archiveCopy.path, "-C", self.steamCmdDirectory.path]
                try tar.run()
                tar.waitUntilExit()

                guard tar.terminationStatus == 0 else {
                    throw NSError(
                        domain: "SteamWorkshopService",
                        code: 2,
                        userInfo: [NSLocalizedDescriptionKey: "tar 解压失败（退出码 \(tar.terminationStatus)）"]
                    )
                }

                let shURL = self.steamCmdDirectory.appendingPathComponent("steamcmd.sh")
                guard FileManager.default.fileExists(atPath: shURL.path) else {
                    throw NSError(
                        domain: "SteamWorkshopService",
                        code: 3,
                        userInfo: [NSLocalizedDescriptionKey: "解压后未找到 steamcmd.sh"]
                    )
                }
                try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shURL.path)

                let binURL = self.steamCmdDirectory.appendingPathComponent("steamcmd")
                if FileManager.default.fileExists(atPath: binURL.path) {
                    try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binURL.path)
                }

                DispatchQueue.main.async {
                    logHandler("[完成] 官方 SteamCMD 已就绪：\(shURL.path)")
                    completion(.success(shURL))
                }
            } catch {
                try? FileManager.default.removeItem(at: archiveCopy)
                DispatchQueue.main.async {
                    logHandler("[错误] 安装 SteamCMD 失败：\(error.localizedDescription)")
                    completion(.failure(error))
                }
            }
        }
        task.resume()
    }

    func cancelActiveDownload() {
        stateQueue.sync {
            cancelRequested = true
            activeProcess?.terminate()
        }
    }

    func downloadWorkshopItems(
        itemIDs: [String],
        username: String,
        password: String?,
        guardCode: String?,
        logHandler: @escaping (String) -> Void,
        completion: @escaping (Result<[URL], Error>) -> Void
    ) {
        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanUser.isEmpty else {
            DispatchQueue.main.async { completion(.failure(SteamWorkshopError.emptyUsername)) }
            return
        }
        guard !itemIDs.isEmpty else {
            DispatchQueue.main.async { completion(.failure(SteamWorkshopError.emptyItemIDs)) }
            return
        }
        guard let execURL = resolveSteamCmdExecutable() else {
            DispatchQueue.main.async { completion(.failure(SteamWorkshopError.steamCmdNotFound)) }
            return
        }

        ensureDirectories()
        settings.steamUsername = cleanUser
        saveSettings()

        let args = Self.buildSteamCmdArguments(
            installDir: workshopCacheDirectory,
            username: cleanUser,
            password: password,
            guardCode: guardCode,
            itemIDs: itemIDs
        )

        let secretPW = password?.trimmingCharacters(in: .whitespacesAndNewlines)
        let secretCode = guardCode?.trimmingCharacters(in: .whitespacesAndNewlines)

        func sanitize(_ raw: String) -> String {
            var masked = raw
            if let pw = secretPW, !pw.isEmpty {
                masked = masked.replacingOccurrences(of: pw, with: "***")
            }
            if let code = secretCode, !code.isEmpty {
                masked = masked.replacingOccurrences(of: code, with: "***")
            }
            return masked
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }

            let proc = Process()
            proc.executableURL = execURL
            proc.arguments = args
            proc.currentDirectoryURL = execURL.deletingLastPathComponent()
            proc.standardInput = FileHandle.nullDevice

            let outPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = outPipe

            self.stateQueue.sync {
                self.cancelRequested = false
                self.activeProcess = proc
            }

            DispatchQueue.main.async {
                if let pw = secretPW, !pw.isEmpty {
                    logHandler("[启动] 正在登录 Steam（账号: \(cleanUser)）并下载工坊物品：\(itemIDs.joined(separator: ", "))")
                    logHandler("[提示] 如开启手机令牌请在 Steam App 点击允许，成功后后续下载将自动免密复用本地凭证。")
                } else {
                    logHandler("[启动] 使用本地缓存的 Steam 登录态（账号: \(cleanUser)）直接下载工坊物品：\(itemIDs.joined(separator: ", "))")
                }
            }

            var collectedTail = ""
            outPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
                let safe = sanitize(chunk)
                let lines = safe.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                if !lines.isEmpty {
                    collectedTail = (collectedTail + "\n" + lines.joined(separator: "\n")).suffix(2000).description
                    DispatchQueue.main.async {
                        for line in lines {
                            logHandler(line)
                        }
                    }
                }
            }

            do {
                try proc.run()
                proc.waitUntilExit()
            } catch {
                outPipe.fileHandleForReading.readabilityHandler = nil
                self.stateQueue.sync { self.activeProcess = nil }
                DispatchQueue.main.async {
                    completion(.failure(error))
                }
                return
            }

            outPipe.fileHandleForReading.readabilityHandler = nil
            let wasCancelled = self.stateQueue.sync { () -> Bool in
                self.activeProcess = nil
                return self.cancelRequested
            }

            if wasCancelled {
                DispatchQueue.main.async {
                    completion(.failure(SteamWorkshopError.downloadCancelled))
                }
                return
            }

            var foundDirs: [URL] = []
            let fm = FileManager.default
            let cacheContentRoot = self.workshopCacheDirectory.appendingPathComponent("steamapps/workshop/content/\(Self.workshopAppID)", isDirectory: true)
            let steamDefaultRoot = self.defaultLocalWorkshopDirectory()

            for id in itemIDs {
                let cacheItemDir = cacheContentRoot.appendingPathComponent(id, isDirectory: true)
                let defaultItemDir = steamDefaultRoot.appendingPathComponent(id, isDirectory: true)
                if fm.fileExists(atPath: cacheItemDir.path) {
                    foundDirs.append(cacheItemDir)
                } else if fm.fileExists(atPath: defaultItemDir.path) {
                    foundDirs.append(defaultItemDir)
                }
            }

            if !foundDirs.isEmpty {
                self.settings.lastLoginVerifiedAt = Date()
                self.saveSettings()
                DispatchQueue.main.async {
                    completion(.success(foundDirs))
                }
            } else if Self.isAuthenticationErrorOutput(collectedTail) {
                self.settings.lastLoginVerifiedAt = nil
                self.saveSettings()
                let tailHint = collectedTail.components(separatedBy: .newlines).last ?? "登录凭证失效或验证超时"
                DispatchQueue.main.async {
                    completion(.failure(SteamWorkshopError.authenticationRequired(tailHint)))
                }
            } else if proc.terminationStatus != 0 {
                let tailHint = collectedTail.components(separatedBy: .newlines).last ?? "请检查日志信息"
                DispatchQueue.main.async {
                    completion(.failure(SteamWorkshopError.steamCmdExecutionFailed(proc.terminationStatus, tailHint)))
                }
            } else {
                DispatchQueue.main.async {
                    completion(.failure(SteamWorkshopError.noDownloadedDirectoriesFound))
                }
            }
        }
    }

    func scanAndImportWorkshopFolders(urls: [URL], into library: WallpaperLibrary) -> WorkshopScanReport {
        let fm = FileManager.default
        var candidatePackageDirs: [URL] = []
        var seenDirs: Set<String> = []

        func appendIfPackage(_ dirURL: URL) {
            let clean = dirURL.standardizedFileURL
            let manifestURL = clean.appendingPathComponent("project.json")
            if fm.fileExists(atPath: manifestURL.path), seenDirs.insert(clean.path).inserted {
                candidatePackageDirs.append(clean)
            }
        }

        for root in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else {
                continue
            }
            if fm.fileExists(atPath: root.appendingPathComponent("project.json").path) {
                appendIfPackage(root)
                continue
            }

            if let level1 = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) {
                for sub1 in level1 {
                    let isSub1Dir = (try? sub1.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                    guard isSub1Dir else { continue }
                    if fm.fileExists(atPath: sub1.appendingPathComponent("project.json").path) {
                        appendIfPackage(sub1)
                    } else if let level2 = try? fm.contentsOfDirectory(
                        at: sub1,
                        includingPropertiesForKeys: [.isDirectoryKey],
                        options: [.skipsHiddenFiles]
                    ) {
                        for sub2 in level2 {
                            let isSub2Dir = (try? sub2.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                            if isSub2Dir {
                                appendIfPackage(sub2)
                            }
                        }
                    }
                }
            }
        }

        var importedItems: [WallpaperItem] = []
        var skippedDuplicates = 0
        var skippedUnsupportedTypes = 0
        var failedCount = 0

        let targetDir = resolvedDownloadsDirectory()
        let cacheRootStd = workshopCacheDirectory.standardizedFileURL.resolvingSymlinksInPath().path
        let cacheRootPrefix = cacheRootStd.hasSuffix("/") ? cacheRootStd : (cacheRootStd + "/")

        func removeIfInsideWorkshopCache(_ pkgURL: URL) {
            if pkgURL.path.hasPrefix(cacheRootPrefix) {
                try? fm.removeItem(at: pkgURL)
            }
        }

        let decoder = JSONDecoder()
        for pkgDir in candidatePackageDirs {
            let manifestURL = pkgDir.appendingPathComponent("project.json")
            guard let data = try? Data(contentsOf: manifestURL),
                  let manifest = try? decoder.decode(WorkshopProjectManifest.self, from: data) else {
                failedCount += 1
                continue
            }

            let typeLower = (manifest.type ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let relFile = (manifest.file ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let fileExt = URL(fileURLWithPath: relFile).pathExtension.lowercased()

            let isSupportedType = typeLower.isEmpty || typeLower == "video"
            let isSupportedExt = ["mp4", "mov", "m4v"].contains(fileExt)
            guard isSupportedType && isSupportedExt else {
                skippedUnsupportedTypes += 1
                continue
            }

            let resolvedPkg = pkgDir.standardizedFileURL.resolvingSymlinksInPath()
            let resolvedVideo = pkgDir.appendingPathComponent(relFile).standardizedFileURL.resolvingSymlinksInPath()
            let pkgPrefix = resolvedPkg.path.hasSuffix("/") ? resolvedPkg.path : (resolvedPkg.path + "/")
            guard resolvedVideo.path.hasPrefix(pkgPrefix),
                  fm.fileExists(atPath: resolvedVideo.path) else {
                failedCount += 1
                continue
            }

            let folderName = pkgDir.lastPathComponent
            let folderID: String? = (folderName.count >= 4 && folderName.allSatisfy { $0.isASCII && $0.isNumber }) ? folderName : nil

            do {
                let item = try library.importVideo(
                    from: resolvedVideo,
                    customTitle: manifest.title,
                    workshopItemID: folderID,
                    destinationDirectory: targetDir
                )
                importedItems.append(item)
                removeIfInsideWorkshopCache(resolvedPkg)
            } catch let libErr as WallpaperLibraryError {
                if case .duplicateVideo = libErr {
                    skippedDuplicates += 1
                    removeIfInsideWorkshopCache(resolvedPkg)
                } else {
                    failedCount += 1
                }
            } catch {
                failedCount += 1
            }
        }

        var summary = "工坊扫描完成：新导入 \(importedItems.count) 项视频壁纸，跳过重复 \(skippedDuplicates) 项，跳过 Scene/Web/WebM 等非原生视频 \(skippedUnsupportedTypes) 项"
        if failedCount > 0 {
            summary += "，读取异常 \(failedCount) 项"
        }
        summary += "。"

        return WorkshopScanReport(
            importedItems: importedItems,
            skippedDuplicates: skippedDuplicates,
            skippedUnsupportedTypes: skippedUnsupportedTypes,
            failedCount: failedCount,
            summaryText: summary
        )
    }

    static func buildBrowsePageURL(
        searchText: String,
        sort: WorkshopSortOption,
        category: WorkshopCategoryTag,
        ageFilter: WorkshopAgeRatingFilter = .defaultFilter,
        page: Int
    ) -> URL? {
        var comps = URLComponents(string: "https://steamcommunity.com/workshop/browse/")
        var items: [URLQueryItem] = [
            URLQueryItem(name: "appid", value: workshopAppID),
            URLQueryItem(name: "browsesort", value: sort.rawValue),
            URLQueryItem(name: "actualsort", value: sort.rawValue),
            URLQueryItem(name: "section", value: "readytouseitems"),
            URLQueryItem(name: "p", value: "\(max(1, page))"),
        ]
        for tag in category.requiredTags {
            items.append(URLQueryItem(name: "requiredtags[]", value: tag))
        }
        let normalizedAge = ageFilter.normalized
        let selectedAges = normalizedAge.selectedSteamTags
        let excludedAges = normalizedAge.excludedSteamTags
        if selectedAges.count == 1 {
            items.append(URLQueryItem(name: "requiredtags[]", value: selectedAges[0]))
            for ex in excludedAges {
                items.append(URLQueryItem(name: "excludedtags[]", value: ex))
            }
        } else if selectedAges.count == 2 {
            for ex in excludedAges {
                items.append(URLQueryItem(name: "excludedtags[]", value: ex))
            }
        }
        let cleanSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanSearch.isEmpty {
            items.append(URLQueryItem(name: "searchtext", value: cleanSearch))
        }
        comps?.queryItems = items
        return comps?.url
    }

    static func buildBrowseCookieHeader(session: SteamUnifiedSession?, ageFilter: WorkshopAgeRatingFilter) -> String? {
        var pairs: [String] = []
        let validSession: SteamUnifiedSession? = (session?.isValid == true) ? session : nil
        if let s = validSession, let loginCookie = s.steamLoginSecureCookie {
            pairs.append("steamLoginSecure=\(loginCookie)")
            let sid = String(format: "%012llx%012llx", s.steamID, UInt64(s.savedAt.timeIntervalSince1970))
            pairs.append("sessionid=\(sid)")
        }
        if validSession != nil || ageFilter.includesQuestionableOrMature {
            pairs.append("birthtime=568022401")
            pairs.append("lastagecheckage=1-0-1988")
            pairs.append("wants_mature_content=1")
            pairs.append("mature_content=1")
        }
        return pairs.isEmpty ? nil : pairs.joined(separator: "; ")
    }

    static func detectExpiredWebSession(html: String, sentWebSession: Bool) -> Bool {
        guard sentWebSession else { return false }
        if html.contains("account_pulldown") {
            return false
        }
        if let idRegex = try? NSRegularExpression(pattern: "g_steamID\\s*=\\s*\"\\d+\"", options: []),
           idRegex.firstMatch(in: html, options: [], range: NSRange(location: 0, length: (html as NSString).length)) != nil {
            return false
        }
        return html.contains("steamcommunity.com/login/home")
    }

    static func parseBrowseHTML(_ html: String, tagLabel: String = "Video") -> [WorkshopCatalogItem] {
        let titlePattern = "<a\\b[^>]*?href=\"https://steamcommunity\\.com/sharedfiles/filedetails/\\?id=(\\d+)[^\"]*\"[^>]*>\\s*<div\\b[^>]*class=\"[^\"]*workshopItemTitle[^\"]*\"[^>]*>(.*?)</div>"
        let linkImgPattern = "<a\\b[^>]*?href=\"(https://steamcommunity\\.com/sharedfiles/filedetails/\\?id=(\\d+)[^\"]*)\"[^>]*>(?:(?!</a\\b).){0,800}?<img\\b([^>]*)>"
        let srcPattern = "src=\"([^\"]+)\""
        let altPattern = "alt=\"([^\"]*)\""

        guard let linkRegex = try? NSRegularExpression(pattern: linkImgPattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
              let srcRegex = try? NSRegularExpression(pattern: srcPattern, options: [.caseInsensitive]),
              let altRegex = try? NSRegularExpression(pattern: altPattern, options: [.caseInsensitive]) else {
            return []
        }

        let nsHTML = html as NSString
        let fullRange = NSRange(location: 0, length: nsHTML.length)

        var classicTitles: [String: String] = [:]
        if let titleRegex = try? NSRegularExpression(pattern: titlePattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            let stripTagsRegex = try? NSRegularExpression(pattern: "<[^>]+>", options: [])
            for match in titleRegex.matches(in: html, options: [], range: fullRange) where match.numberOfRanges >= 3 {
                let itemID = nsHTML.substring(with: match.range(at: 1))
                var rawInner = nsHTML.substring(with: match.range(at: 2))
                if let stripTagsRegex {
                    rawInner = stripTagsRegex.stringByReplacingMatches(
                        in: rawInner,
                        options: [],
                        range: NSRange(location: 0, length: (rawInner as NSString).length),
                        withTemplate: ""
                    )
                }
                let cleaned = decodeHTMLEntities(rawInner).trimmingCharacters(in: .whitespacesAndNewlines)
                if !itemID.isEmpty, !cleaned.isEmpty, classicTitles[itemID] == nil {
                    classicTitles[itemID] = cleaned
                }
            }
        }

        let matches = linkRegex.matches(in: html, options: [], range: fullRange)

        var seenIDs: Set<String> = []
        var parsed: [WorkshopCatalogItem] = []

        for match in matches where match.numberOfRanges >= 4 {
            let detailURL = decodeHTMLEntities(nsHTML.substring(with: match.range(at: 1)))
            let itemID = nsHTML.substring(with: match.range(at: 2))
            guard !itemID.isEmpty else { continue }

            let imgAttrs = nsHTML.substring(with: match.range(at: 3))
            let attrRange = NSRange(location: 0, length: (imgAttrs as NSString).length)

            var previewURL = ""
            if let srcMatch = srcRegex.firstMatch(in: imgAttrs, options: [], range: attrRange), srcMatch.numberOfRanges >= 2 {
                previewURL = decodeHTMLEntities((imgAttrs as NSString).substring(with: srcMatch.range(at: 1)))
            }
            let lowerPreview = previewURL.lowercased()
            if lowerPreview.contains("not-yet.png") || lowerPreview.contains("/stars") {
                continue
            }

            guard seenIDs.insert(itemID).inserted else { continue }

            var rawTitle = ""
            if let altMatch = altRegex.firstMatch(in: imgAttrs, options: [], range: attrRange), altMatch.numberOfRanges >= 2 {
                rawTitle = decodeHTMLEntities((imgAttrs as NSString).substring(with: altMatch.range(at: 1)))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let title: String
            if !rawTitle.isEmpty {
                title = rawTitle
            } else if let classicTitle = classicTitles[itemID], !classicTitle.isEmpty {
                title = classicTitle
            } else {
                title = "工坊视频壁纸 #\(itemID)"
            }

            parsed.append(WorkshopCatalogItem(
                id: itemID,
                title: title,
                previewImageURL: previewURL,
                detailURL: detailURL,
                tagLabel: tagLabel
            ))
        }
        return parsed
    }

    private static func decodeHTMLEntities(_ text: String) -> String {
        var result = text
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ")

        if let numRegex = try? NSRegularExpression(pattern: "&#(x?[0-9a-fA-F]+);", options: []) {
            let matches = numRegex.matches(in: result, options: [], range: NSRange(location: 0, length: (result as NSString).length)).reversed()
            for m in matches where m.numberOfRanges >= 2 {
                guard let fullRange = Range(m.range(at: 0), in: result),
                      let codeRange = Range(m.range(at: 1), in: result) else { continue }
                let codeStr = String(result[codeRange])
                let scalarVal: UInt32?
                if codeStr.lowercased().hasPrefix("x") {
                    scalarVal = UInt32(codeStr.dropFirst(), radix: 16)
                } else {
                    scalarVal = UInt32(codeStr, radix: 10)
                }
                if let val = scalarVal, let scalar = UnicodeScalar(val) {
                    result.replaceSubrange(fullRange, with: String(Character(scalar)))
                }
            }
        }
        return result
    }

    func fetchWorkshopCatalog(
        searchText: String,
        sort: WorkshopSortOption,
        category: WorkshopCategoryTag,
        ageFilter: WorkshopAgeRatingFilter = .defaultFilter,
        page: Int,
        completion: @escaping (Result<WorkshopCatalogFetchResult, Error>) -> Void
    ) {
        guard let url = Self.buildBrowsePageURL(
            searchText: searchText,
            sort: sort,
            category: category,
            ageFilter: ageFilter,
            page: page
        ) else {
            DispatchQueue.main.async {
                completion(.failure(NSError(domain: "SteamWorkshopService", code: 10, userInfo: [NSLocalizedDescriptionKey: "无法生成工坊查询地址"])))
            }
            return
        }

        func performRequest(with session: SteamUnifiedSession?, allowRefreshRetry: Bool) {
            let sentSession = (session?.steamLoginSecureCookie != nil)
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15.0)
            req.httpShouldHandleCookies = false
            req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
            req.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
            if let cookieHeader = Self.buildBrowseCookieHeader(session: session, ageFilter: ageFilter) {
                req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
            }

            URLSession.shared.dataTask(with: req) { [weak self] data, _, error in
                if let error {
                    DispatchQueue.main.async { completion(.failure(error)) }
                    return
                }
                guard let data, let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii) else {
                    DispatchQueue.main.async {
                        completion(.failure(NSError(domain: "SteamWorkshopService", code: 11, userInfo: [NSLocalizedDescriptionKey: "工坊网页返回内容为空"])))
                    }
                    return
                }
                let items = Self.parseBrowseHTML(html, tagLabel: category.displayLabel)
                let expired = Self.detectExpiredWebSession(html: html, sentWebSession: sentSession)
                if expired && allowRefreshRetry, let self {
                    self.ensureFreshWebAccessToken(forceRefresh: true) { refreshedSession in
                        if let refreshedSession {
                            performRequest(with: refreshedSession, allowRefreshRetry: false)
                        } else {
                            DispatchQueue.main.async {
                                completion(.success(WorkshopCatalogFetchResult(items: items, webSessionExpired: true)))
                            }
                        }
                    }
                    return
                }
                DispatchQueue.main.async {
                    completion(.success(WorkshopCatalogFetchResult(items: items, webSessionExpired: expired)))
                }
            }.resume()
        }

        ensureFreshWebAccessToken(forceRefresh: false) { activeSession in
            performRequest(with: activeSession, allowRefreshRetry: true)
        }
    }

    func loadPreviewImage(from urlString: String, completion: @escaping (NSImage?) -> Void) {
        let key = urlString as NSString
        if let cached = previewCache.object(forKey: key) {
            DispatchQueue.main.async { completion(cached) }
            return
        }
        guard let url = URL(string: urlString) else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        if url.isFileURL {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let img = NSImage(contentsOf: url)
                if let img {
                    self?.previewCache.setObject(img, forKey: key)
                }
                DispatchQueue.main.async { completion(img) }
            }
            return
        }

        var req = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 15.0)
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            guard let data, let img = NSImage(data: data) else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            self?.previewCache.setObject(img, forKey: key)
            DispatchQueue.main.async { completion(img) }
        }.resume()
    }
}

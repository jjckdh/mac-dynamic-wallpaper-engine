import AppKit
import Darwin
import Foundation
import ImageIO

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
    private var activeQRClient: SteamWebQRLoginClient?
    private var qrSessionGeneration = 0
    private let injectedDownloadsDirectory: URL?
    private let previewCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 18
        cache.totalCostLimit = 6 * 1024 * 1024
        return cache
    }()
    private let mediaSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpMaximumConnectionsPerHost = 4
        cfg.timeoutIntervalForRequest = 15.0
        return URLSession(configuration: cfg)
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

        let moviesDir = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Movies/Mac动态壁纸引擎-工坊壁纸", isDirectory: true)
        try? fm.createDirectory(at: moviesDir, withIntermediateDirectories: true)
        return moviesDir
    }

    func customDownloadDirectoryIssue() -> String? {
        if injectedDownloadsDirectory != nil {
            return nil
        }
        guard let custom = settings.customDownloadDirectory?.trimmingCharacters(in: .whitespacesAndNewlines),
              !custom.isEmpty else {
            return nil
        }
        let fm = FileManager.default
        let customURL = URL(fileURLWithPath: custom, isDirectory: true)
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: customURL.path, isDirectory: &isDir) {
            if !isDir.boolValue {
                return "自定义壁纸保存路径不是文件夹：\(custom)"
            }
            if fm.isWritableFile(atPath: customURL.path) && fm.isReadableFile(atPath: customURL.path) {
                return nil
            }
            if Darwin.access(customURL.path, R_OK | W_OK) != 0 && (errno == EACCES || errno == EPERM) {
                return "当前无权读写自定义壁纸保存目录（可能因系统更新或隐私权限变更导致）：\(custom)"
            }
            return "自定义壁纸保存目录当前不可读写：\(custom)"
        }

        if customURL.path.hasPrefix("/Volumes/") {
            let comps = customURL.pathComponents
            if comps.count >= 3 {
                let volumeRoot = "/\(comps[1])/\(comps[2])"
                if !fm.fileExists(atPath: volumeRoot) {
                    return "自定义壁纸保存目录所在的外接硬盘未挂载：\(custom)"
                }
            }
        }

        let parentPath = customURL.deletingLastPathComponent().path
        if !parentPath.isEmpty && Darwin.access(parentPath, W_OK | X_OK) != 0 && (errno == EACCES || errno == EPERM) {
            return "无权访问自定义壁纸保存目录（需要重新授权）：\(custom)"
        }
        if (try? fm.createDirectory(at: customURL, withIntermediateDirectories: true)) != nil,
           fm.isWritableFile(atPath: customURL.path) {
            return nil
        }
        return "自定义壁纸保存目录不存在或无法创建：\(custom)"
    }

    func legacySearchDirectories() -> [URL] {
        let fm = FileManager.default
        var candidates: [URL] = [resolvedDownloadsDirectory()]
        if let custom = settings.customDownloadDirectory?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            candidates.append(URL(fileURLWithPath: custom, isDirectory: true))
        }
        let appParent = Bundle.main.bundleURL.deletingLastPathComponent()
        if !appParent.path.contains("/AppTranslocation/") {
            candidates.append(appParent.appendingPathComponent("Steam工坊壁纸", isDirectory: true))
        }
        candidates.append(URL(fileURLWithPath: "/Applications/Steam工坊壁纸", isDirectory: true))
        candidates.append(fm.homeDirectoryForCurrentUser.appendingPathComponent("Downloads/Steam工坊壁纸", isDirectory: true))
        candidates.append(fm.homeDirectoryForCurrentUser.appendingPathComponent("Movies/Mac动态壁纸引擎-工坊壁纸", isDirectory: true))
        var seen = Set<String>()
        return candidates.filter { url in
            let key = url.standardizedFileURL.path
            return seen.insert(key).inserted
        }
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
        let client: SteamWebQRLoginClient? = stateQueue.sync {
            qrSessionGeneration += 1
            let current = activeQRClient
            activeQRClient = nil
            return current
        }
        client?.cancel()
    }

    func startQRLogin(
        onStatus: @escaping (String) -> Void,
        onQRImage: @escaping (NSImage) -> Void,
        logHandler: @escaping (String) -> Void,
        completion: @escaping (Result<SteamUnifiedSession, Error>) -> Void
    ) {
        let generation: Int = stateQueue.sync {
            qrSessionGeneration += 1
            return qrSessionGeneration
        }
        let client = SteamWebQRLoginClient()
        let previousClient: SteamWebQRLoginClient? = stateQueue.sync {
            let previous = activeQRClient
            activeQRClient = client
            return previous
        }
        previousClient?.cancel()

        DispatchQueue.main.async { [weak self] in
            guard let self,
                  self.stateQueue.sync(execute: { self.qrSessionGeneration == generation }) else { return }
            onStatus("正在向 Steam 请求登录二维码...")
            logHandler("[扫码] 正在通过 Steam 官方登录接口获取二维码...")
        }

        client.start(
            onStatusMessage: { [weak self] message in
                guard let self,
                      self.stateQueue.sync(execute: { self.qrSessionGeneration == generation }) else { return }
                onStatus(message)
            },
            onChallengeURL: { [weak self] url in
                guard let self,
                      self.stateQueue.sync(execute: { self.qrSessionGeneration == generation }) else { return }
                guard let image = SteamQRCodeImageRenderer.renderImage(for: url) else {
                    let error = NSError(
                        domain: "SteamWorkshopService",
                        code: 24,
                        userInfo: [NSLocalizedDescriptionKey: "无法生成 Steam 登录二维码，请点击“刷新二维码”重试"]
                    )
                    self.stateQueue.sync {
                        if self.activeQRClient === client {
                            self.activeQRClient = nil
                        }
                    }
                    client.cancel()
                    logHandler("[扫码] 登录二维码图像生成失败。")
                    completion(.failure(error))
                    return
                }
                onStatus("请打开手机 Steam App 扫一扫确认登录")
                onQRImage(image)
                logHandler("[扫码] 已显示登录二维码，等待手机 Steam App 扫码确认...")
            },
            onRemoteInteraction: { [weak self] in
                guard let self,
                      self.stateQueue.sync(execute: { self.qrSessionGeneration == generation }) else { return }
                onStatus("已扫码，请在手机 Steam App 中确认登录")
            },
            completion: { [weak self] result in
                guard let self,
                      self.stateQueue.sync(execute: { self.qrSessionGeneration == generation }) else { return }
                self.stateQueue.sync {
                    if self.activeQRClient === client {
                        self.activeQRClient = nil
                    }
                }
                switch result {
                case .failure(let error):
                    completion(.failure(error))
                case .success(let auth):
                    self.completeWebQRLogin(
                        auth,
                        generation: generation,
                        onStatus: onStatus,
                        logHandler: logHandler,
                        completion: completion
                    )
                }
            }
        )
    }

    private func completeWebQRLogin(
        _ auth: SteamWebQRAuthResult,
        generation: Int,
        onStatus: @escaping (String) -> Void,
        logHandler: @escaping (String) -> Void,
        completion: @escaping (Result<SteamUnifiedSession, Error>) -> Void
    ) {
        let tokenInfo = SteamAccountStoreParser.decodeJWTPayload(auth.accessToken)
            ?? SteamAccountStoreParser.decodeJWTPayload(auth.refreshToken)
        guard let tokenInfo else {
            let err = NSError(
                domain: "SteamWorkshopService",
                code: 23,
                userInfo: [NSLocalizedDescriptionKey: "未能解析 Steam 返回的登录凭证，请刷新二维码重试"]
            )
            completion(.failure(err))
            return
        }

        func saveAndFinish(accessToken: String, expiresAt: Date?, warning: String?) {
            let session = SteamUnifiedSession(
                accountName: auth.accountName,
                steamID: tokenInfo.steamID,
                refreshToken: auth.refreshToken,
                accessToken: accessToken,
                accessTokenExpiresAt: expiresAt,
                savedAt: Date()
            )
            self.saveUnifiedSession(session)
            self.settings.steamUsername = auth.accountName
            self.settings.lastLoginVerifiedAt = Date()
            self.saveSettings()

            // DepotDownloader still powers workshop downloads. Seed its own
            // account store with this refresh token so `-username ... -remember-password`
            // keeps working without another QR scan.
            let executablePaths = self.depotDownloaderExecutablePathCandidates()
            let writtenConfigs = DepotDownloaderAccountStore.persistLoginToken(
                accountName: auth.accountName,
                refreshToken: auth.refreshToken,
                executablePaths: executablePaths,
                expectedSteamID: tokenInfo.steamID,
                overwriteExistingToken: true
            )
            if !writtenConfigs.isEmpty {
                logHandler("[扫码] 已同步 DepotDownloader 本地下载登录凭据。")
            } else {
                logHandler("[提示] 未能预置 DepotDownloader 本地登录凭据，下载时将使用当前登录态重试。")
            }

            if let warning {
                logHandler("[提示] 扫码登录已成功，获取网页访问令牌时遇到问题（\(warning)），将自动重试。")
            } else {
                logHandler("[完成] 已通过二维码统一登录 Steam 账号「\(auth.accountName)」（工坊浏览与下载已同步就绪）。")
            }
            completion(.success(session))
        }

        if !auth.accessToken.isEmpty {
            onStatus("已确认，正在保存登录态...")
            let accessExp = SteamAccountStoreParser.decodeJWTPayload(auth.accessToken)?.exp
                ?? Date().addingTimeInterval(20 * 3600)
            saveAndFinish(accessToken: auth.accessToken, expiresAt: accessExp, warning: nil)
            return
        }

        onStatus("已确认，正在同步创意工坊网页访问令牌...")
        SteamCMWebTokenClient.generateWebAccessToken(
            steamID: tokenInfo.steamID,
            refreshToken: auth.refreshToken,
            cellID: resolvedPreferredCellID(),
            timeout: 6.0
        ) { [weak self] tokenResult in
            guard let self,
                  self.stateQueue.sync(execute: { self.qrSessionGeneration == generation }) else { return }
            var finalAccess = ""
            var expiresAt: Date?
            var warning: String?

            switch tokenResult {
            case .success(let pair):
                finalAccess = pair.accessToken
                expiresAt = SteamAccountStoreParser.decodeJWTPayload(pair.accessToken)?.exp
                    ?? Date().addingTimeInterval(20 * 3600)
            case .failure(let err):
                let nsErr = err as NSError
                let explicitInvalidToken = (nsErr.domain == "SteamCMWebTokenClient")
                    && [5, 63, 84, 85].contains(nsErr.code)
                if explicitInvalidToken {
                    DispatchQueue.main.async {
                        logHandler("[警告] 同步网页令牌失败：\(err.localizedDescription)")
                        completion(.failure(err))
                    }
                    return
                }
                warning = err.localizedDescription
                expiresAt = nil
            }

            DispatchQueue.main.async {
                saveAndFinish(accessToken: finalAccess, expiresAt: expiresAt, warning: warning)
            }
        }
    }

    private func depotDownloaderExecutablePathCandidates() -> [String] {
        [
            depotDownloaderDirectory.appendingPathComponent("DepotDownloader").path,
            "/opt/homebrew/bin/DepotDownloader",
            "/usr/local/bin/DepotDownloader"
        ]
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
            refreshToken: current.refreshToken,
            cellID: resolvedPreferredCellID(),
            timeout: 6.0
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

    /// Extracts Windows Terminal / ConEmu OSC 9;4;1;<percent> progress sequences.
    static func extractOSCProgress(from rawChunk: String) -> Double? {
        guard let regex = try? NSRegularExpression(
            pattern: "\u{001B}\\]9;4;1;([0-9]+(?:\\.[0-9]+)?)(?:\u{0007}|\u{001B}\\\\)",
            options: []
        ) else {
            return nil
        }
        let nsRange = NSRange(location: 0, length: (rawChunk as NSString).length)
        let matches = regex.matches(in: rawChunk, options: [], range: nsRange)
        guard let last = matches.last, last.numberOfRanges >= 2,
              let range = Range(last.range(at: 1), in: rawChunk),
              let value = Double(rawChunk[range]),
              value.isFinite, (0...100).contains(value) else {
            return nil
        }
        return value
    }

    /// Parses DepotDownloader (` 42.50% ...` / OSC 9;4) and SteamCMD (`progress: 42.50 (...)`) progress output.
    static func parseDepotDownloaderProgress(from line: String) -> Double? {
        if let osc = extractOSCProgress(from: line) {
            return osc
        }
        let cleaned = SteamAccountStoreParser.stripANSIEscapes(line)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }

        if let percentIndex = cleaned.firstIndex(of: "%") {
            let rawNum = cleaned[..<percentIndex]
                .trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: ",", with: ".")
            if !rawNum.isEmpty,
               rawNum.allSatisfy({ ($0.isASCII && $0.isNumber) || $0 == "." }),
               let value = Double(rawNum),
               value.isFinite,
               (0...100).contains(value) {
                let remainder = cleaned[cleaned.index(after: percentIndex)...]
                    .trimmingCharacters(in: .whitespaces)
                if !remainder.isEmpty {
                    return value
                }
            }
        }

        if let regex = try? NSRegularExpression(
            pattern: "progress:\\s*([0-9]+(?:[\\.,][0-9]+)?)\\s*(?:%|\\()",
            options: [.caseInsensitive]
        ) {
            let nsRange = NSRange(location: 0, length: (cleaned as NSString).length)
            if let match = regex.firstMatch(in: cleaned, options: [], range: nsRange),
               match.numberOfRanges >= 2,
               let range = Range(match.range(at: 1), in: cleaned) {
                let normalized = cleaned[range].replacingOccurrences(of: ",", with: ".")
                if let value = Double(normalized), value.isFinite, (0...100).contains(value) {
                    return value
                }
            }
        }
        return nil
    }

    static func parseSuggestedCellID(from line: String) -> Int? {
        let cleaned = SteamAccountStoreParser.stripANSIEscapes(line)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let regex = try? NSRegularExpression(
            pattern: "Using Steam3 suggested CellID:\\s*(\\d+)",
            options: [.caseInsensitive]
        ) else {
            return nil
        }
        let nsRange = NSRange(location: 0, length: (cleaned as NSString).length)
        guard let match = regex.firstMatch(in: cleaned, options: [], range: nsRange),
              match.numberOfRanges >= 2,
              let range = Range(match.range(at: 1), in: cleaned),
              let cid = Int(cleaned[range]),
              (1...1000).contains(cid) else {
            return nil
        }
        return cid
    }

    static func parseLocalSteamConfigCellID(from vdfContent: String) -> Int? {
        guard let regex = try? NSRegularExpression(
            pattern: "\"CellID\"\\s+\"(\\d+)\"",
            options: [.caseInsensitive]
        ) else {
            return nil
        }
        let nsRange = NSRange(location: 0, length: (vdfContent as NSString).length)
        guard let match = regex.firstMatch(in: vdfContent, options: [], range: nsRange),
              match.numberOfRanges >= 2,
              let range = Range(match.range(at: 1), in: vdfContent),
              let cid = Int(vdfContent[range]),
              (1...1000).contains(cid) else {
            return nil
        }
        return cid
    }

    func resolvedPreferredCellID() -> Int? {
        if let saved = settings.preferredCellID, (1...1000).contains(saved) {
            return saved
        }
        let vdfCandidates = [
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/Steam/config/config.vdf"),
            steamCmdDirectory.appendingPathComponent("config/config.vdf"),
        ]
        for candidate in vdfCandidates {
            guard FileManager.default.fileExists(atPath: candidate.path),
                  let content = try? String(contentsOf: candidate, encoding: .utf8),
                  let cid = Self.parseLocalSteamConfigCellID(from: content) else {
                continue
            }
            return cid
        }
        return nil
    }

    static func buildDepotDownloaderArguments(
        itemID: String,
        username: String,
        targetDirectory: URL,
        cellID: Int?,
        maxDownloads: Int = 4
    ) -> [String] {
        var args = [
            "-app", Self.workshopAppID,
            "-pubfile", itemID,
            "-username", username.trimmingCharacters(in: .whitespacesAndNewlines),
            "-remember-password",
            "-validate",
            "-max-downloads", "\(maxDownloads)"
        ]
        if let cid = cellID, (1...1000).contains(cid) {
            args.append(contentsOf: ["-cellid", "\(cid)"])
        }
        args.append(contentsOf: ["-dir", targetDirectory.path])
        return args
    }

    /// Estimates active download progress by comparing allocated physical blocks (`st_blocks * 512`)
    /// against pre-allocated logical size (`st_size`) via uncached `Darwin.lstat`.
    static func estimateDirectoryDownloadProgress(in itemDir: URL, allowCompletedEstimate: Bool) -> Double? {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: itemDir,
            includingPropertiesForKeys: nil,
            options: []
        ) else {
            return nil
        }

        var logicalBytes: UInt64 = 0
        var allocatedBytes: UInt64 = 0
        var hasSparseFile = false

        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            if name == ".DepotDownloader" {
                enumerator.skipDescendants()
                continue
            }
            if name.hasPrefix(".") {
                continue
            }
            var st = stat()
            guard Darwin.lstat(url.path, &st) == 0 else { continue }
            guard (st.st_mode & S_IFMT) == S_IFREG else { continue }

            let fileLogical = UInt64(max(0, st.st_size))
            let fileBlocksBytes = UInt64(max(0, st.st_blocks)) &* 512
            let fileAllocated = min(fileLogical, fileBlocksBytes)
            if fileLogical > 0 && fileAllocated < fileLogical {
                hasSparseFile = true
            }
            logicalBytes += fileLogical
            allocatedBytes += fileAllocated
        }

        guard logicalBytes > 0 else { return nil }
        guard hasSparseFile || (allowCompletedEstimate && logicalBytes >= 512 * 1024) else {
            return nil
        }
        let ratio = (Double(allocatedBytes) / Double(logicalBytes)) * 100.0
        return max(0, min(99.0, ratio))
    }

    /// Checks whether a local workshop package directory contains a complete native video wallpaper
    /// (without partial/sparse preallocated files).
    static func isCompleteVideoWorkshopPackage(at pkgDir: URL) -> Bool {
        let fm = FileManager.default
        let manifestURL = pkgDir.appendingPathComponent("project.json")
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(WorkshopProjectManifest.self, from: data) else {
            return false
        }
        let typeLower = (manifest.type ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let relFile = (manifest.file ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let ext = URL(fileURLWithPath: relFile).pathExtension.lowercased()
        guard (typeLower.isEmpty || typeLower == "video"),
              ["mp4", "mov", "m4v"].contains(ext) else {
            return false
        }

        let resolvedPkg = pkgDir.standardizedFileURL.resolvingSymlinksInPath()
        let resolvedVideo = pkgDir.appendingPathComponent(relFile).standardizedFileURL.resolvingSymlinksInPath()
        let pkgPrefix = resolvedPkg.path.hasSuffix("/") ? resolvedPkg.path : (resolvedPkg.path + "/")
        guard resolvedVideo.path.hasPrefix(pkgPrefix), fm.fileExists(atPath: resolvedVideo.path) else {
            return false
        }

        var st = stat()
        guard Darwin.lstat(resolvedVideo.path, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG else {
            return false
        }
        let logicalBytes = UInt64(max(0, st.st_size))
        let allocatedBytes = UInt64(max(0, st.st_blocks)) &* 512
        guard logicalBytes > 0, allocatedBytes >= min(logicalBytes, 65_536) else {
            return false
        }
        if logicalBytes > 1_048_576 && allocatedBytes &* 2 < logicalBytes {
            return false
        }
        return true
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

    private func syncAndEnsureAccountStore(execURL: URL) {
        guard var session = self.unifiedSession, session.isValid else { return }
        let currentExp = SteamAccountStoreParser.decodeJWTPayload(session.refreshToken)?.exp ?? .distantPast
        var bestRefresh = session.refreshToken
        var bestExp = currentExp

        for configURL in SteamAccountStoreParser.findAllAccountConfigFiles() {
            guard let data = try? Data(contentsOf: configURL) else { continue }
            let tokens = SteamAccountStoreParser.parseLoginTokens(fromAccountConfigData: data)
            for (key, token) in tokens where key.caseInsensitiveCompare(session.accountName) == .orderedSame {
                if let jwt = SteamAccountStoreParser.decodeJWTPayload(token),
                   jwt.steamID == session.steamID,
                   let tokenExp = jwt.exp,
                   tokenExp > bestExp {
                    bestRefresh = token
                    bestExp = tokenExp
                }
            }
        }

        if bestRefresh != session.refreshToken {
            session.refreshToken = bestRefresh
            session.savedAt = Date()
            self.saveUnifiedSession(session)
        }

        _ = DepotDownloaderAccountStore.persistLoginToken(
            accountName: session.accountName,
            refreshToken: bestRefresh,
            executablePaths: [execURL.path] + self.depotDownloaderExecutablePathCandidates(),
            expectedSteamID: session.steamID,
            overwriteExistingToken: false
        )
    }

    func ensureReadyAndDownload(
        itemIDs: [String],
        username: String?,
        password: String?,
        guardCode: String?,
        progressHandler: ((WorkshopDownloadProgressEvent) -> Void)? = nil,
        logHandler: @escaping (String) -> Void,
        completion: @escaping (Result<[URL], Error>) -> Void
    ) {
        let localRoot = defaultLocalWorkshopDirectory()
        var cachedDirs: [URL] = []
        var remainingIDs: [String] = []
        for id in itemIDs {
            let localItemDir = localRoot.appendingPathComponent(id, isDirectory: true)
            if Self.isCompleteVideoWorkshopPackage(at: localItemDir) {
                cachedDirs.append(localItemDir)
                DispatchQueue.main.async {
                    logHandler("[缓存] 检测到本机 Steam 已下载工坊物品 \(id)，直接复用本地缓存...")
                }
            } else {
                remainingIDs.append(id)
            }
        }

        if remainingIDs.isEmpty {
            DispatchQueue.main.async {
                progressHandler?(.percentage(100, statusText: "已复用本机 Steam 缓存，正在导入..."))
                completion(.success(cachedDirs))
            }
            return
        }

        let mergedCompletion: (Result<[URL], Error>) -> Void = { result in
            switch result {
            case .success(let downloadedDirs):
                completion(.success(cachedDirs + downloadedDirs))
            case .failure(let error):
                completion(.failure(error))
            }
        }

        if let session = unifiedSession, session.isValid, (password?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false) {
            if let execURL = resolveDepotDownloaderExecutable() {
                downloadWorkshopItemsWithDepotDownloader(
                    execURL: execURL,
                    itemIDs: remainingIDs,
                    accountName: session.accountName,
                    progressHandler: progressHandler,
                    logHandler: logHandler,
                    completion: mergedCompletion
                )
                return
            }
            installDepotDownloader(logHandler: logHandler) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let execURL):
                    self.downloadWorkshopItemsWithDepotDownloader(
                        execURL: execURL,
                        itemIDs: remainingIDs,
                        accountName: session.accountName,
                        progressHandler: progressHandler,
                        logHandler: logHandler,
                        completion: mergedCompletion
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
                itemIDs: remainingIDs,
                username: effectiveUser,
                password: effectivePW,
                guardCode: guardCode,
                progressHandler: progressHandler,
                logHandler: logHandler,
                completion: mergedCompletion
            )
            return
        }

        installOfficialSteamCMD(logHandler: logHandler) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                self.downloadWorkshopItems(
                    itemIDs: remainingIDs,
                    username: effectiveUser,
                    password: effectivePW,
                    guardCode: guardCode,
                    progressHandler: progressHandler,
                    logHandler: logHandler,
                    completion: mergedCompletion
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
        progressHandler: ((WorkshopDownloadProgressEvent) -> Void)? = nil,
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

            self.syncAndEnsureAccountStore(execURL: execURL)

            DispatchQueue.main.async {
                logHandler("[启动] 使用扫码登录态（账号: \(cleanUser)）下载工坊物品：\(itemIDs.joined(separator: ", "))")
                progressHandler?(.stage(statusText: "正在连接 Steam 服务器...", badgeText: "连接中"))
            }

            var foundDirs: [URL] = []
            var collectedTail = ""
            var lastExitCode: Int32 = 0
            let maxAttempts = 3
            let totalItems = max(1, itemIDs.count)

            let progressLock = NSLock()
            var highestReportedPercent: Double = 0

            func emitOverallPercent(_ overallPercent: Double, statusText: String?) {
                progressLock.lock()
                let clamped = max(0, min(100, overallPercent))
                let shouldEmit = clamped > highestReportedPercent + 0.05 || clamped >= 100
                if shouldEmit {
                    highestReportedPercent = max(highestReportedPercent, clamped)
                }
                let latest = highestReportedPercent
                progressLock.unlock()
                guard shouldEmit else { return }
                DispatchQueue.main.async {
                    progressHandler?(.percentage(latest, statusText: statusText))
                }
            }

            for (itemIndex, id) in itemIDs.enumerated() {
                let cacheItemDir = cacheContentRoot.appendingPathComponent(id, isDirectory: true)
                try? fm.createDirectory(at: cacheItemDir, withIntermediateDirectories: true)

                for attempt in 1...maxAttempts {
                    if attempt > 1 {
                        self.syncAndEnsureAccountStore(execURL: execURL)
                        DispatchQueue.main.async {
                            logHandler("[重试] 下载未完成，正在进行第 \(attempt)/\(maxAttempts) 次尝试（已下载的分块会先校验再复用）...")
                            progressHandler?(.stage(statusText: "正在重连 Steam 服务器（第 \(attempt)/\(maxAttempts) 次）...", badgeText: "重连中"))
                        }
                    }
                    collectedTail = ""

                    let attemptCellID = (attempt < maxAttempts) ? self.resolvedPreferredCellID() : nil
                    let proc = Process()
                    proc.executableURL = execURL
                    proc.arguments = Self.buildDepotDownloaderArguments(
                        itemID: id,
                        username: cleanUser,
                        targetDirectory: cacheItemDir,
                        cellID: attemptCellID,
                        maxDownloads: 4
                    )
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

                    let stateLock = NSLock()
                    var sawDownloadingPhase = false
                    var sawItemPercent = false

                    let diskTimer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
                    diskTimer.schedule(deadline: .now() + 0.35, repeating: 0.35)
                    diskTimer.setEventHandler {
                        stateLock.lock()
                        let inDownloadPhase = sawDownloadingPhase
                        stateLock.unlock()
                        if let itemPct = Self.estimateDirectoryDownloadProgress(
                            in: cacheItemDir,
                            allowCompletedEstimate: inDownloadPhase
                        ) {
                            stateLock.lock()
                            sawItemPercent = true
                            stateLock.unlock()
                            let overall = (Double(itemIndex) + itemPct / 100.0) / Double(totalItems) * 100.0
                            emitOverallPercent(overall, statusText: "正在下载壁纸数据（物品 \(id)）...")
                        }
                    }
                    diskTimer.resume()

                    outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                        let data = handle.availableData
                        guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }

                        if let oscPct = Self.extractOSCProgress(from: chunk) {
                            stateLock.lock()
                            sawItemPercent = true
                            sawDownloadingPhase = true
                            stateLock.unlock()
                            let overall = (Double(itemIndex) + oscPct / 100.0) / Double(totalItems) * 100.0
                            emitOverallPercent(overall, statusText: "正在下载壁纸数据（物品 \(id)）...")
                        }

                        let rawLines = chunk.components(separatedBy: .newlines)
                        let lines = rawLines
                            .map { SteamAccountStoreParser.stripANSIEscapes($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty }
                        guard !lines.isEmpty else { return }

                        collectedTail = (collectedTail + "\n" + lines.joined(separator: "\n")).suffix(2000).description
                        let sawChunkTimeout = lines.contains {
                            $0.contains("Connection timeout downloading chunk")
                                || $0.contains("Connection timeout downloading depot manifest")
                        }

                        for line in lines {
                            if let suggestedCID = Self.parseSuggestedCellID(from: line) {
                                DispatchQueue.main.async {
                                    guard let self else { return }
                                    if self.settings.preferredCellID != suggestedCID {
                                        self.settings.preferredCellID = suggestedCID
                                        self.saveSettings()
                                    }
                                }
                            }
                            if let pct = Self.parseDepotDownloaderProgress(from: line) {
                                stateLock.lock()
                                sawItemPercent = true
                                sawDownloadingPhase = true
                                stateLock.unlock()
                                let overall = (Double(itemIndex) + pct / 100.0) / Double(totalItems) * 100.0
                                emitOverallPercent(overall, statusText: "正在下载壁纸数据（物品 \(id)）...")
                                continue
                            }

                            let lower = line.lowercased()
                            if lower.contains("connecting to steam3") || lower.contains("retrying steam3") {
                                DispatchQueue.main.async {
                                    progressHandler?(.stage(statusText: "正在连接 Steam 节点...", badgeText: "连接中"))
                                }
                            } else if lower.contains("logging in") || lower.contains("waiting for user info") {
                                DispatchQueue.main.async {
                                    progressHandler?(.stage(statusText: "正在验证 Steam 登录凭证...", badgeText: "验证中"))
                                }
                            } else if lower.contains("using steam3 suggested cellid")
                                || lower.contains("got appinfo")
                                || lower.contains("got depot key")
                                || lower.contains("downloading depot") {
                                DispatchQueue.main.async {
                                    progressHandler?(.stage(statusText: "账号验证通过，正在获取壁纸清单...", badgeText: "准备中"))
                                }
                            } else if lower.contains("pre-allocating") || lower.contains("downloading item") {
                                stateLock.lock()
                                sawDownloadingPhase = true
                                let alreadyPercent = sawItemPercent
                                stateLock.unlock()
                                if !alreadyPercent {
                                    DispatchQueue.main.async {
                                        progressHandler?(.stage(statusText: "已连接 Steam CDN，正在下载壁纸数据...", badgeText: "0%"))
                                    }
                                }
                            }
                        }

                        DispatchQueue.main.async {
                            for line in lines {
                                logHandler(line)
                            }
                            if sawChunkTimeout {
                                logHandler("[网络] Steam 内容服务器响应超时，DepotDownloader 正在自动重试该分块...")
                            }
                        }
                    }

                    do {
                        try proc.run()
                        proc.waitUntilExit()
                    } catch {
                        diskTimer.cancel()
                        outPipe.fileHandleForReading.readabilityHandler = nil
                        self.stateQueue.sync { self.activeProcess = nil }
                        DispatchQueue.main.async { completion(.failure(error)) }
                        return
                    }

                    diskTimer.cancel()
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

                    let dirEntries = (try? fm.contentsOfDirectory(atPath: cacheItemDir.path)) ?? []
                    let hasProject = dirEntries.contains("project.json")
                    let hasFiles = dirEntries.contains { $0 != ".DepotDownloader" && $0 != ".DS_Store" }
                    if lastExitCode == 0 && (hasProject || hasFiles) {
                        let doneOverall = (Double(itemIndex + 1) / Double(totalItems)) * 100.0
                        emitOverallPercent(doneOverall, statusText: "物品 \(id) 下载完成")
                        foundDirs.append(cacheItemDir)
                        break
                    }

                    let isAuthFailure = Self.isAuthenticationErrorOutput(collectedTail)
                        && !collectedTail.contains("Enter account password")
                    if attempt < maxAttempts && !isAuthFailure {
                        continue
                    }
                    break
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
        progressHandler: ((WorkshopDownloadProgressEvent) -> Void)? = nil,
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
                    let parsedPct = lines.compactMap { Self.parseDepotDownloaderProgress(from: $0) }.last
                    DispatchQueue.main.async {
                        for line in lines {
                            logHandler(line)
                        }
                        if let pct = parsedPct {
                            progressHandler?(.percentage(pct, statusText: nil))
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

    /// Builds the Steam Web API QueryFiles request used for the workshop grid.
    /// Unlike the HTML browsing page (steamcommunity.com), this stays on the same
    /// api.steampowered.com host that proved stable for QR login.
    static func buildWorkshopQueryFilesURL(
        searchText: String,
        sort: WorkshopSortOption,
        category: WorkshopCategoryTag,
        ageFilter: WorkshopAgeRatingFilter = .defaultFilter,
        page: Int,
        accessToken: String,
        perPage: Int = 30
    ) -> URL? {
        let token = accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return nil }

        var items: [URLQueryItem] = [
            URLQueryItem(name: "access_token", value: token),
            URLQueryItem(name: "appid", value: workshopAppID),
            URLQueryItem(name: "query_type", value: "\(sort.queryFilesType)"),
            URLQueryItem(name: "page", value: "\(max(1, page))"),
            URLQueryItem(name: "numperpage", value: "\(max(1, min(perPage, 100)))"),
            URLQueryItem(name: "return_short_description", value: "true"),
            URLQueryItem(name: "match_all_tags", value: "true"),
            URLQueryItem(name: "cache_max_age_seconds", value: "60")
        ]
        if let days = sort.queryFilesDays {
            items.append(URLQueryItem(name: "days", value: "\(days)"))
        }

        var tagIndex = 0
        func appendTag(_ name: String, _ value: String) {
            items.append(URLQueryItem(name: "\(name)[\(tagIndex)]", value: value))
            tagIndex += 1
        }
        for tag in category.requiredTags {
            appendTag("requiredtags", tag)
        }

        let normalizedAge = ageFilter.normalized
        let selectedAges = normalizedAge.selectedSteamTags
        let excludedAges = normalizedAge.excludedSteamTags
        var excludedIndex = 0
        func appendExcluded(_ value: String) {
            items.append(URLQueryItem(name: "excludedtags[\(excludedIndex)]", value: value))
            excludedIndex += 1
        }
        if selectedAges.count == 1 {
            appendTag("requiredtags", selectedAges[0])
            for ex in excludedAges {
                appendExcluded(ex)
            }
        } else if selectedAges.count == 2 {
            for ex in excludedAges {
                appendExcluded(ex)
            }
        }

        let cleanSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanSearch.isEmpty {
            items.append(URLQueryItem(name: "search_text", value: cleanSearch))
        }

        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.steampowered.com"
        components.path = "/IPublishedFileService/QueryFiles/v1/"
        components.queryItems = items
        return components.url
    }

    static func parseQueryFilesResponse(_ data: Data, tagLabel: String) throws -> [WorkshopCatalogItem] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let preview = String(data: data.prefix(160), encoding: .utf8) ?? ""
            throw NSError(
                domain: "SteamWorkshopService",
                code: 31,
                userInfo: [NSLocalizedDescriptionKey: "Steam 工坊接口返回了无法解析的数据：\(preview)"]
            )
        }

        if let eresult = (root["eresult"] as? NSNumber)?.intValue, eresult != 1 {
            let message = (root["message"] as? String) ?? ""
            let suffix = message.isEmpty ? "" : "：\(message)"
            throw NSError(
                domain: "SteamWorkshopService",
                code: 32,
                userInfo: [NSLocalizedDescriptionKey: "Steam 工坊接口返回错误（EResult \(eresult)）\(suffix)"]
            )
        }
        guard let response = root["response"] as? [String: Any] else {
            throw NSError(
                domain: "SteamWorkshopService",
                code: 33,
                userInfo: [NSLocalizedDescriptionKey: "Steam 工坊接口响应缺少 response 字段"]
            )
        }
        let details = response["publishedfiledetails"] as? [[String: Any]] ?? []
        var seen: Set<String> = []
        var parsed: [WorkshopCatalogItem] = []
        for detail in details {
            if let result = (detail["result"] as? NSNumber)?.intValue, result != 1 {
                continue
            }
            if let banned = detail["banned"] as? Bool, banned {
                continue
            }
            let id: String
            if let text = detail["publishedfileid"] as? String {
                id = text
            } else if let number = detail["publishedfileid"] as? NSNumber {
                id = number.stringValue
            } else {
                continue
            }
            guard !id.isEmpty, seen.insert(id).inserted else { continue }

            let rawTitle = (detail["title"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = rawTitle.isEmpty ? "工坊视频壁纸 #\(id)" : decodeHTMLEntities(rawTitle)
            let previewURL = (detail["preview_url"] as? String) ?? ""
            parsed.append(WorkshopCatalogItem(
                id: id,
                title: title,
                previewImageURL: previewURL,
                detailURL: "https://steamcommunity.com/sharedfiles/filedetails/?id=\(id)",
                tagLabel: tagLabel
            ))
        }
        return parsed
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
        ensureFreshWebAccessToken(forceRefresh: false) { [weak self] activeSession in
            guard let self else { return }
            if let activeSession, !activeSession.accessToken.isEmpty {
                self.fetchWorkshopCatalogViaQueryAPI(
                    accessToken: activeSession.accessToken,
                    searchText: searchText,
                    sort: sort,
                    category: category,
                    ageFilter: ageFilter,
                    page: page,
                    allowRefreshRetry: true,
                    completion: completion
                )
            } else {
                // No usable session: fall back to the public HTML page (the old path).
                self.fetchWorkshopCatalogViaCommunityHTML(
                    session: activeSession,
                    searchText: searchText,
                    sort: sort,
                    category: category,
                    ageFilter: ageFilter,
                    page: page,
                    completion: completion
                )
            }
        }
    }

    private func fetchWorkshopCatalogViaQueryAPI(
        accessToken: String,
        searchText: String,
        sort: WorkshopSortOption,
        category: WorkshopCategoryTag,
        ageFilter: WorkshopAgeRatingFilter,
        page: Int,
        allowRefreshRetry: Bool,
        completion: @escaping (Result<WorkshopCatalogFetchResult, Error>) -> Void
    ) {
        guard let url = Self.buildWorkshopQueryFilesURL(
            searchText: searchText,
            sort: sort,
            category: category,
            ageFilter: ageFilter,
            page: page,
            accessToken: accessToken
        ) else {
            DispatchQueue.main.async {
                completion(.failure(NSError(domain: "SteamWorkshopService", code: 10, userInfo: [NSLocalizedDescriptionKey: "无法生成工坊查询地址"])))
            }
            return
        }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15.0)
        req.httpShouldHandleCookies = false
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("MacDynamicWallpaperEngine/1.0", forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            if let error {
                DispatchQueue.main.async { completion(.failure(error)) }
                return
            }
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            if statusCode == 401 || statusCode == 403 {
                if allowRefreshRetry, let self {
                    self.ensureFreshWebAccessToken(forceRefresh: true) { refreshed in
                        if let refreshed, !refreshed.accessToken.isEmpty {
                            self.fetchWorkshopCatalogViaQueryAPI(
                                accessToken: refreshed.accessToken,
                                searchText: searchText,
                                sort: sort,
                                category: category,
                                ageFilter: ageFilter,
                                page: page,
                                allowRefreshRetry: false,
                                completion: completion
                            )
                        } else {
                            DispatchQueue.main.async {
                                completion(.success(WorkshopCatalogFetchResult(items: [], webSessionExpired: true)))
                            }
                        }
                    }
                } else {
                    DispatchQueue.main.async {
                        completion(.success(WorkshopCatalogFetchResult(items: [], webSessionExpired: true)))
                    }
                }
                return
            }
            guard (200..<300).contains(statusCode) else {
                DispatchQueue.main.async {
                    completion(.failure(NSError(
                        domain: "SteamWorkshopService",
                        code: 34,
                        userInfo: [NSLocalizedDescriptionKey: "Steam 工坊接口返回 HTTP \(statusCode)"]
                    )))
                }
                return
            }
            do {
                let items = try Self.parseQueryFilesResponse(data ?? Data(), tagLabel: category.displayLabel)
                DispatchQueue.main.async {
                    completion(.success(WorkshopCatalogFetchResult(items: items, webSessionExpired: false)))
                }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }.resume()
    }

    private func fetchWorkshopCatalogViaCommunityHTML(
        session: SteamUnifiedSession?,
        searchText: String,
        sort: WorkshopSortOption,
        category: WorkshopCategoryTag,
        ageFilter: WorkshopAgeRatingFilter,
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

        performRequest(with: session, allowRefreshRetry: true)
    }

    func clearPreviewCache() {
        previewCache.removeAllObjects()
        URLCache.shared.removeAllCachedResponses()
        mediaSession.flush {}
        malloc_zone_pressure_relief(nil, 0)
    }

    static func modalPreviewURL(from rawURL: String) -> String {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              var components = URLComponents(string: trimmed) else {
            return trimmed
        }
        let host = (components.host ?? "").lowercased()
        if host.contains("steamusercontent.com") || host.contains("steamstatic.com") {
            let filterNames: Set<String> = ["imw", "imh", "ima", "impolicy", "imcolor", "letterbox"]
            var items = (components.queryItems ?? []).filter { !filterNames.contains($0.name.lowercased()) }
            items.append(contentsOf: [
                URLQueryItem(name: "imw", value: "640"),
                URLQueryItem(name: "imh", value: "360"),
                URLQueryItem(name: "ima", value: "fit"),
                URLQueryItem(name: "impolicy", value: "Letterbox"),
                URLQueryItem(name: "imcolor", value: "#000000"),
                URLQueryItem(name: "letterbox", value: "false"),
            ])
            components.queryItems = items
            return components.url?.absoluteString ?? trimmed
        }
        return trimmed
    }

    static func gridThumbnailPreviewURL(from rawURL: String) -> String {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              var components = URLComponents(string: trimmed) else {
            return trimmed
        }
        let host = (components.host ?? "").lowercased()
        if host.contains("steamusercontent.com") || host.contains("steamstatic.com") {
            let filterNames: Set<String> = ["imw", "imh", "ima", "impolicy", "imcolor", "letterbox"]
            var items = (components.queryItems ?? []).filter { !filterNames.contains($0.name.lowercased()) }
            items.append(contentsOf: [
                URLQueryItem(name: "imw", value: "360"),
                URLQueryItem(name: "imh", value: "202"),
                URLQueryItem(name: "ima", value: "fit"),
                URLQueryItem(name: "impolicy", value: "Letterbox"),
                URLQueryItem(name: "imcolor", value: "#000000"),
                URLQueryItem(name: "letterbox", value: "false"),
            ])
            components.queryItems = items
            return components.url?.absoluteString ?? trimmed
        }
        return trimmed
    }

    private static func makeDownsampledImage(from data: Data, maxPixelSize: Int) -> NSImage? {
        autoreleasepool {
            guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
                return nil
            }
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else {
                return nil
            }
            return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        }
    }

    func loadPreviewImage(from urlString: String, completion: @escaping (NSImage?) -> Void) {
        let key = urlString as NSString
        if let cached = previewCache.object(forKey: key) {
            DispatchQueue.main.async { completion(cached) }
            return
        }
        let thumbURLString = Self.gridThumbnailPreviewURL(from: urlString)
        guard let url = URL(string: thumbURLString) else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        if url.isFileURL {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                      let img = Self.makeDownsampledImage(from: data, maxPixelSize: 448) else {
                    DispatchQueue.main.async { completion(nil) }
                    return
                }
                let cost = img.cgImage(forProposedRect: nil, context: nil, hints: nil).map { $0.bytesPerRow * $0.height } ?? (360 * 202 * 4)
                self?.previewCache.setObject(img, forKey: key, cost: cost)
                DispatchQueue.main.async { completion(img) }
            }
            return
        }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15.0)
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        mediaSession.dataTask(with: req) { [weak self] data, _, _ in
            guard let data, let img = Self.makeDownsampledImage(from: data, maxPixelSize: 448) else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            let cost = img.cgImage(forProposedRect: nil, context: nil, hints: nil).map { $0.bytesPerRow * $0.height } ?? (360 * 202 * 4)
            self?.previewCache.setObject(img, forKey: key, cost: cost)
            DispatchQueue.main.async { completion(img) }
        }.resume()
    }

    static func fullResolutionPreviewURL(from rawURL: String) -> String {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              var components = URLComponents(string: trimmed) else {
            return trimmed
        }
        let host = (components.host ?? "").lowercased()
        if host.contains("steamusercontent.com") || host.contains("steamstatic.com") {
            let filterNames: Set<String> = ["imw", "imh", "ima", "impolicy", "imcolor", "letterbox"]
            let remaining = (components.queryItems ?? []).filter { !filterNames.contains($0.name.lowercased()) }
            components.queryItems = remaining.isEmpty ? nil : remaining
            return components.url?.absoluteString ?? trimmed
        }
        return trimmed
    }

    static func stripSteamBBCode(_ raw: String) -> String {
        var text = decodeHTMLEntities(raw)
        if let imgRegex = try? NSRegularExpression(pattern: "\\[img\\].*?\\[/img\\]", options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            text = imgRegex.stringByReplacingMatches(in: text, options: [], range: NSRange(location: 0, length: (text as NSString).length), withTemplate: "")
        }
        if let tagRegex = try? NSRegularExpression(pattern: "\\[/?[a-z0-9]+(?:=[^\\]]*)?\\]", options: [.caseInsensitive]) {
            text = tagRegex.stringByReplacingMatches(in: text, options: [], range: NSRange(location: 0, length: (text as NSString).length), withTemplate: "")
        }
        text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if let newlineRegex = try? NSRegularExpression(pattern: "\n{3,}", options: []) {
            text = newlineRegex.stringByReplacingMatches(in: text, options: [], range: NSRange(location: 0, length: (text as NSString).length), withTemplate: "\n\n")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func parsePublishedFileDetailsResponse(_ data: Data) throws -> WorkshopItemDetail {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let response = root["response"] as? [String: Any],
              let details = response["publishedfiledetails"] as? [[String: Any]],
              let first = details.first else {
            throw NSError(
                domain: "SteamWorkshopService",
                code: 40,
                userInfo: [NSLocalizedDescriptionKey: "无法解析 Steam 创意工坊详情响应"]
            )
        }
        if let result = (first["result"] as? NSNumber)?.intValue, result != 1 {
            throw NSError(
                domain: "SteamWorkshopService",
                code: 41,
                userInfo: [NSLocalizedDescriptionKey: "Steam 创意工坊条目暂不可访问（EResult \(result)）"]
            )
        }

        let id: String
        if let str = first["publishedfileid"] as? String {
            id = str
        } else if let num = first["publishedfileid"] as? NSNumber {
            id = num.stringValue
        } else {
            throw NSError(
                domain: "SteamWorkshopService",
                code: 42,
                userInfo: [NSLocalizedDescriptionKey: "详情响应缺少 publishedfileid"]
            )
        }

        let title = decodeHTMLEntities((first["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
        let previewURL = (first["preview_url"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        let fileSize: UInt64
        if let szStr = first["file_size"] as? String, let parsed = UInt64(szStr) {
            fileSize = parsed
        } else if let szNum = first["file_size"] as? NSNumber {
            fileSize = szNum.uint64Value
        } else {
            fileSize = 0
        }

        let subscriptions = (first["subscriptions"] as? NSNumber)?.intValue ?? 0
        let favorited = (first["favorited"] as? NSNumber)?.intValue ?? 0
        let views = (first["views"] as? NSNumber)?.intValue ?? 0

        var tags: [String] = []
        if let tagObjects = first["tags"] as? [[String: Any]] {
            for t in tagObjects {
                if let name = t["tag"] as? String, !name.isEmpty {
                    tags.append(name)
                }
            }
        }

        let rawDesc = first["description"] as? String ?? ""
        return WorkshopItemDetail(
            id: id,
            title: title,
            previewURL: fullResolutionPreviewURL(from: previewURL),
            fileSizeBytes: fileSize,
            subscriptions: subscriptions,
            favorited: favorited,
            views: views,
            tags: tags,
            descriptionText: stripSteamBBCode(rawDesc)
        )
    }

    @discardableResult
    func fetchWorkshopItemDetail(
        itemID: String,
        completion: @escaping (Result<WorkshopItemDetail, Error>) -> Void
    ) -> URLSessionDataTask? {
        let cleanID = itemID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty,
              let url = URL(string: "https://api.steampowered.com/ISteamRemoteStorage/GetPublishedFileDetails/v1/") else {
            DispatchQueue.main.async {
                completion(.failure(NSError(domain: "SteamWorkshopService", code: 43, userInfo: [NSLocalizedDescriptionKey: "无效的工坊物品 ID"])))
            }
            return nil
        }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10.0)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("MacDynamicWallpaperEngine/1.0", forHTTPHeaderField: "User-Agent")
        let body = "itemcount=1&publishedfileids[0]=\(cleanID)"
        req.httpBody = body.data(using: .utf8)

        let task = mediaSession.dataTask(with: req) { data, _, error in
            if let error {
                DispatchQueue.main.async { completion(.failure(error)) }
                return
            }
            do {
                let detail = try Self.parsePublishedFileDetailsResponse(data ?? Data())
                DispatchQueue.main.async { completion(.success(detail)) }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
        task.resume()
        return task
    }

    @discardableResult
    func fetchRawPreviewData(
        from urlString: String,
        completion: @escaping (Result<(data: Data, isAnimatedGIF: Bool), Error>) -> Void
    ) -> URLSessionDataTask? {
        let previewURLString = Self.modalPreviewURL(from: urlString)
        guard let url = URL(string: previewURLString) else {
            DispatchQueue.main.async {
                completion(.failure(NSError(domain: "SteamWorkshopService", code: 44, userInfo: [NSLocalizedDescriptionKey: "无效的预览图地址"])))
            }
            return nil
        }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15.0)
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        let task = mediaSession.dataTask(with: req) { data, _, error in
            if let error {
                DispatchQueue.main.async { completion(.failure(error)) }
                return
            }
            guard let data, !data.isEmpty else {
                DispatchQueue.main.async {
                    completion(.failure(NSError(domain: "SteamWorkshopService", code: 45, userInfo: [NSLocalizedDescriptionKey: "预览图内容为空"])))
                }
                return
            }

            let isGIFHeader: Bool
            if data.count >= 6 {
                let prefix = String(data: data.prefix(6), encoding: .ascii) ?? ""
                isGIFHeader = (prefix == "GIF87a" || prefix == "GIF89a")
            } else {
                isGIFHeader = false
            }

            var isAnimated = false
            if isGIFHeader, let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) {
                isAnimated = CGImageSourceGetCount(src) > 1
            }

            DispatchQueue.main.async {
                completion(.success((data: data, isAnimatedGIF: isAnimated)))
            }
        }
        task.resume()
        return task
    }
}

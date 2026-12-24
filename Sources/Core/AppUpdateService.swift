import AppKit
import Foundation

struct AppReleaseAsset: Equatable {
    let name: String
    let downloadURL: URL
    let sizeBytes: Int64

    var formattedSize: String {
        guard sizeBytes > 0 else { return "大小未知" }
        return ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }
}

struct AppReleaseInfo: Equatable {
    let tagName: String
    let version: String
    let title: String
    let releaseNotes: String
    let htmlURL: URL
    let asset: AppReleaseAsset
}

enum AppUpdateCheckResult {
    case updateAvailable(AppReleaseInfo)
    case upToDate(currentVersion: String, latestVersion: String)
}

enum AppUpdateError: LocalizedError {
    case networkFailure(String)
    case parseFailure(String)
    case noCompatibleAsset(String)
    case extractionFailed(String)
    case invalidBundle(String)
    case installFailed(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .networkFailure(let detail):
            return "网络请求失败：\(detail)"
        case .parseFailure(let detail):
            return "解析版本信息失败：\(detail)"
        case .noCompatibleAsset(let tag):
            return "最新 Release（\(tag)）中未找到可安装的 macOS .zip 更新包"
        case .extractionFailed(let detail):
            return "解压更新包失败：\(detail)"
        case .invalidBundle(let detail):
            return "更新包校验未通过：\(detail)"
        case .installFailed(let detail):
            return "启动自动更新替换失败：\(detail)"
        case .cancelled:
            return "已取消本次更新下载"
        }
    }
}

final class AppUpdateService: NSObject, URLSessionDownloadDelegate {
    static let repoOwner = "jjckdh"
    static let repoName = "mac-dynamic-wallpaper-engine"
    static let expectedBundleIdentifier = "cn.ncu.mac-dynamic-wallpaper-engine"
    static let expectedExecutableName = "MacDynamicWallpaperEngine"
    static let defaultAppName = "Mac动态壁纸引擎.app"
    static let saverBundleName = "MacDynamicWallpaper.saver"
    static let releasesPageURL = URL(string: "https://github.com/\(repoOwner)/\(repoName)/releases")!
    static let latestReleaseAPIURL = URL(string: "https://api.github.com/repos/\(repoOwner)/\(repoName)/releases/latest")!
    static let latestReleaseWebURL = URL(string: "https://github.com/\(repoOwner)/\(repoName)/releases/latest")!

    private let checkSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.timeoutIntervalForRequest = 12.0
        cfg.timeoutIntervalForResource = 20.0
        return URLSession(configuration: cfg)
    }()

    private var downloadSession: URLSession?
    private var activeDownloadTask: URLSessionDownloadTask?
    private var activeDownloadRelease: AppReleaseInfo?
    private var progressHandler: ((Double, Int64, Int64) -> Void)?
    private var stageHandler: ((String) -> Void)?
    private var installCompletion: ((Result<URL, Error>) -> Void)?
    private var downloadCancelled = false

    static func currentAppVersion() -> String {
        if let raw = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String {
            let trimmed = normalizedVersion(raw)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return "3.0.3"
    }

    static func normalizedVersion(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasPrefix("v") || s.hasPrefix("V") {
            s.removeFirst()
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isNewerVersion(_ remote: String, than current: String) -> Bool {
        let rParts = numericVersionParts(remote)
        let cParts = numericVersionParts(current)
        let maxLen = max(rParts.count, cParts.count)
        guard maxLen > 0 else { return false }
        for idx in 0..<maxLen {
            let rv = idx < rParts.count ? rParts[idx] : 0
            let cv = idx < cParts.count ? cParts[idx] : 0
            if rv != cv {
                return rv > cv
            }
        }
        return false
    }

    private static func numericVersionParts(_ raw: String) -> [Int] {
        let normalized = normalizedVersion(raw)
        let numericPrefix = normalized.split(separator: "-", maxSplits: 1).first.map(String.init) ?? normalized
        return numericPrefix.split(separator: ".").map { segment in
            let digits = segment.prefix { $0.isASCII && $0.isNumber }
            return Int(digits) ?? 0
        }
    }

    static func selectBestAsset(from assets: [AppReleaseAsset]) -> AppReleaseAsset? {
        let zipAssets = assets.filter { asset in
            asset.name.lowercased().hasSuffix(".zip")
                && asset.downloadURL.path.contains("/releases/download/")
        }
        guard !zipAssets.isEmpty else { return nil }

        #if arch(arm64)
        let preferredTokens = ["arm64", "universal", "apple-silicon", "macos"]
        #else
        let preferredTokens = ["x86_64", "x64", "intel", "universal", "macos"]
        #endif

        for token in preferredTokens {
            if let hit = zipAssets.first(where: { $0.name.lowercased().contains(token) }) {
                return hit
            }
        }
        return zipAssets.first
    }

    static func parseGitHubAPIRelease(data: Data) throws -> AppReleaseInfo {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = (root["tag_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !tag.isEmpty else {
            throw AppUpdateError.parseFailure("GitHub API 响应缺少 tag_name")
        }

        let name = ((root["name"] as? String) ?? tag).trimmingCharacters(in: .whitespacesAndNewlines)
        let body = ((root["body"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let htmlURLStr = (root["html_url"] as? String) ?? "https://github.com/\(repoOwner)/\(repoName)/releases/tag/\(tag)"
        let htmlURL = URL(string: htmlURLStr) ?? releasesPageURL

        var assets: [AppReleaseAsset] = []
        if let rawAssets = root["assets"] as? [[String: Any]] {
            for entry in rawAssets {
                guard let assetName = entry["name"] as? String,
                      let urlStr = entry["browser_download_url"] as? String,
                      let url = URL(string: urlStr) else {
                    continue
                }
                let size = (entry["size"] as? NSNumber)?.int64Value ?? 0
                assets.append(AppReleaseAsset(name: assetName, downloadURL: url, sizeBytes: size))
            }
        }

        guard let chosen = selectBestAsset(from: assets) else {
            throw AppUpdateError.noCompatibleAsset(tag)
        }

        return AppReleaseInfo(
            tagName: tag,
            version: normalizedVersion(tag),
            title: name.isEmpty ? tag : name,
            releaseNotes: body,
            htmlURL: htmlURL,
            asset: chosen
        )
    }

    static func extractTagFromReleaseRedirectURL(_ url: URL?) -> String? {
        guard let path = url?.path else { return nil }
        guard let range = path.range(of: "/releases/tag/") else { return nil }
        let rawTag = String(path[range.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let decoded = rawTag.removingPercentEncoding ?? rawTag
        return decoded.isEmpty ? nil : decoded
    }

    static func parseExpandedAssetsHTML(_ html: String, tag: String) -> [AppReleaseAsset] {
        let pattern = #"href="(/[^"]+/releases/download/[^"]+\.zip)""#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }
        let nsRange = NSRange(location: 0, length: (html as NSString).length)
        var seen = Set<String>()
        var assets: [AppReleaseAsset] = []

        for match in regex.matches(in: html, options: [], range: nsRange) {
            guard match.numberOfRanges >= 2,
                  let range = Range(match.range(at: 1), in: html) else {
                continue
            }
            let relPath = String(html[range])
            guard relPath.contains("/\(repoOwner)/\(repoName)/releases/download/") || relPath.contains("/releases/download/"),
                  !relPath.contains("/archive/refs/tags/"),
                  !seen.contains(relPath),
                  let url = URL(string: "https://github.com" + relPath) else {
                continue
            }
            seen.insert(relPath)
            let name = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
            assets.append(AppReleaseAsset(name: name, downloadURL: url, sizeBytes: 0))
        }
        return assets
    }

    static func parseReleaseNotesFromTagHTML(_ html: String) -> String {
        let patterns = [
            #"<div[^>]*class="[^"]*markdown-body[^"]*"[^>]*>(.*?)</div>"#,
            #"<meta[^>]*property="og:description"[^>]*content="([^"]*)""#,
        ]
        for (idx, pattern) in patterns.enumerated() {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
                continue
            }
            let nsRange = NSRange(location: 0, length: (html as NSString).length)
            if let match = regex.firstMatch(in: html, options: [], range: nsRange),
               match.numberOfRanges >= 2,
               let range = Range(match.range(at: 1), in: html) {
                var raw = String(html[range])
                if idx == 0 {
                    raw = raw.replacingOccurrences(of: "(?i)<br\\s*/?>", with: "\n", options: .regularExpression)
                    raw = raw.replacingOccurrences(of: "(?i)</(p|li|h[1-6]|tr)>", with: "\n", options: .regularExpression)
                    raw = raw.replacingOccurrences(of: "(?i)<li[^>]*>", with: "• ", options: .regularExpression)
                    raw = raw.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                }
                raw = decodeBasicHTMLEntities(raw)
                raw = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
                raw = raw.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed
                }
            }
        }
        return ""
    }

    private static func decodeBasicHTMLEntities(_ text: String) -> String {
        text.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }

    static func validateExtractedAppBundle(in extractedDir: URL) throws -> URL {
        let fm = FileManager.default
        var candidateApps: [URL] = []

        if let top = try? fm.contentsOfDirectory(at: extractedDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for entry in top {
                let isDir = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                guard isDir else { continue }
                if entry.pathExtension.lowercased() == "app" {
                    candidateApps.append(entry)
                } else if entry.lastPathComponent != "__MACOSX",
                          let nested = try? fm.contentsOfDirectory(at: entry, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
                    for sub in nested where sub.pathExtension.lowercased() == "app" {
                        candidateApps.append(sub)
                    }
                }
            }
        }

        guard let appURL = candidateApps.first(where: { $0.lastPathComponent == defaultAppName }) ?? candidateApps.first else {
            throw AppUpdateError.invalidBundle("压缩包中未找到 .app 应用包")
        }

        let infoPlistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let plistData = try? Data(contentsOf: infoPlistURL),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any],
              let bundleID = plist["CFBundleIdentifier"] as? String else {
            throw AppUpdateError.invalidBundle("无法读取新版本 Info.plist")
        }

        guard bundleID == expectedBundleIdentifier else {
            throw AppUpdateError.invalidBundle("应用 Bundle ID 不匹配（实际: \(bundleID)）")
        }

        let execURL = appURL.appendingPathComponent("Contents/MacOS/\(expectedExecutableName)")
        guard fm.fileExists(atPath: execURL.path), fm.isExecutableFile(atPath: execURL.path) else {
            throw AppUpdateError.invalidBundle("应用包缺少可执行文件 \(expectedExecutableName)")
        }

        return appURL
    }

    static func resolveTargetInstallURL() -> URL {
        let fm = FileManager.default
        let currentURL = Bundle.main.bundleURL
        let currentPath = currentURL.path
        if currentURL.pathExtension.lowercased() == "app"
            && !currentPath.contains("/AppTranslocation/")
            && fm.isWritableFile(atPath: currentURL.deletingLastPathComponent().path) {
            return currentURL
        }

        let systemApps = URL(fileURLWithPath: "/Applications", isDirectory: true)
        if fm.isWritableFile(atPath: systemApps.path) {
            return systemApps.appendingPathComponent(defaultAppName, isDirectory: true)
        }

        let userApps = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        try? fm.createDirectory(at: userApps, withIntermediateDirectories: true)
        return userApps.appendingPathComponent(defaultAppName, isDirectory: true)
    }

    func checkForUpdates(completion: @escaping (Result<AppUpdateCheckResult, Error>) -> Void) {
        let currentVer = Self.currentAppVersion()
        var req = URLRequest(url: Self.latestReleaseAPIURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10.0)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("MacDynamicWallpaperEngine/\(currentVer)", forHTTPHeaderField: "User-Agent")

        checkSession.dataTask(with: req) { [weak self] data, response, _ in
            guard let self else { return }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200, let data, let info = try? Self.parseGitHubAPIRelease(data: data) {
                let result: AppUpdateCheckResult = Self.isNewerVersion(info.version, than: currentVer)
                    ? .updateAvailable(info)
                    : .upToDate(currentVersion: currentVer, latestVersion: info.version)
                DispatchQueue.main.async { completion(.success(result)) }
                return
            }

            // Fallback to zero-rate-limit GitHub web redirect + expanded_assets HTML
            self.checkForUpdatesViaWebFallback(currentVersion: currentVer, completion: completion)
        }.resume()
    }

    private func checkForUpdatesViaWebFallback(
        currentVersion: String,
        completion: @escaping (Result<AppUpdateCheckResult, Error>) -> Void
    ) {
        var req = URLRequest(url: Self.latestReleaseWebURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12.0)
        req.setValue("MacDynamicWallpaperEngine/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        checkSession.dataTask(with: req) { [weak self] data, response, error in
            guard let self else { return }
            if let error {
                DispatchQueue.main.async { completion(.failure(AppUpdateError.networkFailure(error.localizedDescription))) }
                return
            }
            guard let tag = Self.extractTagFromReleaseRedirectURL(response?.url) else {
                DispatchQueue.main.async { completion(.failure(AppUpdateError.parseFailure("未能获取最新 Release 标签"))) }
                return
            }
            let notes: String
            if let data, let html = String(data: data, encoding: .utf8) {
                notes = Self.parseReleaseNotesFromTagHTML(html)
            } else {
                notes = ""
            }
            let releasePageURL = response?.url ?? URL(string: "https://github.com/\(Self.repoOwner)/\(Self.repoName)/releases/tag/\(tag)") ?? Self.releasesPageURL
            let encodedTag = tag.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? tag
            guard let assetsURL = URL(string: "https://github.com/\(Self.repoOwner)/\(Self.repoName)/releases/expanded_assets/\(encodedTag)") else {
                DispatchQueue.main.async { completion(.failure(AppUpdateError.parseFailure("无法构造 Release 资源地址"))) }
                return
            }

            var assetsReq = URLRequest(url: assetsURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12.0)
            assetsReq.setValue("MacDynamicWallpaperEngine/\(currentVersion)", forHTTPHeaderField: "User-Agent")
            self.checkSession.dataTask(with: assetsReq) { assetData, _, assetError in
                if let assetError {
                    DispatchQueue.main.async { completion(.failure(AppUpdateError.networkFailure(assetError.localizedDescription))) }
                    return
                }
                guard let assetData, let assetsHTML = String(data: assetData, encoding: .utf8) else {
                    DispatchQueue.main.async { completion(.failure(AppUpdateError.parseFailure("Release 资源列表为空"))) }
                    return
                }
                let parsedAssets = Self.parseExpandedAssetsHTML(assetsHTML, tag: tag)
                guard let chosen = Self.selectBestAsset(from: parsedAssets) else {
                    DispatchQueue.main.async { completion(.failure(AppUpdateError.noCompatibleAsset(tag))) }
                    return
                }
                let info = AppReleaseInfo(
                    tagName: tag,
                    version: Self.normalizedVersion(tag),
                    title: tag,
                    releaseNotes: notes,
                    htmlURL: releasePageURL,
                    asset: chosen
                )
                let result: AppUpdateCheckResult = Self.isNewerVersion(info.version, than: currentVersion)
                    ? .updateAvailable(info)
                    : .upToDate(currentVersion: currentVersion, latestVersion: info.version)
                DispatchQueue.main.async { completion(.success(result)) }
            }.resume()
        }.resume()
    }

    func downloadAndInstall(
        _ release: AppReleaseInfo,
        onProgress: @escaping (Double, Int64, Int64) -> Void,
        onStage: @escaping (String) -> Void,
        completion: @escaping (Result<URL, Error>) -> Void
    ) {
        cancelActiveDownload()
        downloadCancelled = false
        activeDownloadRelease = release
        progressHandler = onProgress
        stageHandler = onStage
        installCompletion = completion

        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.timeoutIntervalForRequest = 30.0
        cfg.timeoutIntervalForResource = 300.0
        let session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        downloadSession = session

        var req = URLRequest(url: release.asset.downloadURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30.0)
        req.setValue("MacDynamicWallpaperEngine/\(Self.currentAppVersion())", forHTTPHeaderField: "User-Agent")
        let task = session.downloadTask(with: req)
        activeDownloadTask = task
        DispatchQueue.main.async {
            onStage("正在连接 GitHub 下载 \(release.tagName)...")
        }
        task.resume()
    }

    func cancelActiveDownload() {
        downloadCancelled = true
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
        downloadSession?.invalidateAndCancel()
        downloadSession = nil
        activeDownloadRelease = nil
        progressHandler = nil
        stageHandler = nil
        installCompletion = nil
    }

    // MARK: - URLSessionDownloadDelegate

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard !downloadCancelled else { return }
        let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : (activeDownloadRelease?.asset.sizeBytes ?? 0)
        let fraction = expected > 0 ? max(0.0, min(1.0, Double(totalBytesWritten) / Double(expected))) : -1.0
        let handler = progressHandler
        DispatchQueue.main.async {
            handler?(fraction, totalBytesWritten, expected)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard !downloadCancelled else { return }
        let fm = FileManager.default
        let stagingDir = fm.temporaryDirectory.appendingPathComponent("mdwe_update_\(UUID().uuidString)", isDirectory: true)
        let zipURL = stagingDir.appendingPathComponent("update.zip")
        let extractedDir = stagingDir.appendingPathComponent("extracted", isDirectory: true)
        let stageCB = stageHandler
        let completionCB = installCompletion

        do {
            try fm.createDirectory(at: extractedDir, withIntermediateDirectories: true)
            try fm.copyItem(at: location, to: zipURL)
        } catch {
            finishInstall(.failure(AppUpdateError.extractionFailed(error.localizedDescription)), completion: completionCB)
            return
        }

        DispatchQueue.main.async {
            stageCB?("下载完成，正在解压并校验安装包...")
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self, !self.downloadCancelled else {
                try? fm.removeItem(at: stagingDir)
                return
            }
            do {
                let ditto = Process()
                ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                ditto.arguments = ["-xk", zipURL.path, extractedDir.path]
                try ditto.run()
                ditto.waitUntilExit()
                guard ditto.terminationStatus == 0 else {
                    throw AppUpdateError.extractionFailed("ditto 退出码 \(ditto.terminationStatus)")
                }

                let newAppURL = try Self.validateExtractedAppBundle(in: extractedDir)

                let xattr = Process()
                xattr.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
                xattr.arguments = ["-dr", "com.apple.quarantine", newAppURL.path]
                try? xattr.run()
                xattr.waitUntilExit()

                let targetURL = Self.resolveTargetInstallURL()
                let scriptURL = stagingDir.appendingPathComponent("apply_update.sh")
                let script = """
                #!/bin/sh
                OLD_PID="$1"
                NEW_APP="$2"
                TARGET_APP="$3"
                STAGING_DIR="$4"
                BACKUP_APP="${TARGET_APP}.mdwe_backup"

                i=0
                while kill -0 "$OLD_PID" 2>/dev/null && [ "$i" -lt 40 ]; do
                  sleep 0.25
                  i=$((i + 1))
                done

                mkdir -p "$(dirname "$TARGET_APP")"
                rm -rf "$BACKUP_APP"
                if [ -d "$TARGET_APP" ]; then
                  mv "$TARGET_APP" "$BACKUP_APP" || exit 1
                fi
                if mv "$NEW_APP" "$TARGET_APP"; then
                  rm -rf "$BACKUP_APP"
                else
                  if [ -d "$BACKUP_APP" ]; then
                    mv "$BACKUP_APP" "$TARGET_APP"
                  fi
                  exit 1
                fi

                /usr/bin/xattr -dr com.apple.quarantine "$TARGET_APP" 2>/dev/null || true

                INSTALLED_SAVER="$HOME/Library/Screen Savers/MacDynamicWallpaper.saver"
                NEW_SAVER="$TARGET_APP/Contents/Resources/MacDynamicWallpaper.saver"
                if [ -d "$INSTALLED_SAVER" ] && [ -d "$NEW_SAVER" ]; then
                  rm -rf "$INSTALLED_SAVER"
                  /usr/bin/ditto "$NEW_SAVER" "$INSTALLED_SAVER" 2>/dev/null || true
                  /usr/bin/xattr -dr com.apple.quarantine "$INSTALLED_SAVER" 2>/dev/null || true
                  touch "$INSTALLED_SAVER" "$HOME/Library/Screen Savers" 2>/dev/null || true
                  /usr/bin/killall WallpaperLegacyExtension 2>/dev/null || true
                fi

                /usr/bin/open "$TARGET_APP"
                rm -rf "$STAGING_DIR"
                """
                try script.write(to: scriptURL, atomically: true, encoding: .utf8)
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

                let updater = Process()
                updater.executableURL = URL(fileURLWithPath: "/bin/sh")
                updater.arguments = [
                    scriptURL.path,
                    "\(ProcessInfo.processInfo.processIdentifier)",
                    newAppURL.path,
                    targetURL.path,
                    stagingDir.path,
                ]
                updater.standardInput = FileHandle.nullDevice
                updater.standardOutput = FileHandle.nullDevice
                updater.standardError = FileHandle.nullDevice
                try updater.run()

                DispatchQueue.main.async {
                    stageCB?("校验通过，正在重启并替换为新版本...")
                }
                self.finishInstall(.success(targetURL), completion: completionCB)
            } catch {
                try? fm.removeItem(at: stagingDir)
                self.finishInstall(.failure(error), completion: completionCB)
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let nsErr = error as NSError
        if downloadCancelled || (nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled) {
            return
        }
        let completionCB = installCompletion
        finishInstall(.failure(AppUpdateError.networkFailure(error.localizedDescription)), completion: completionCB)
    }

    private func finishInstall(_ result: Result<URL, Error>, completion: ((Result<URL, Error>) -> Void)?) {
        downloadSession?.finishTasksAndInvalidate()
        downloadSession = nil
        activeDownloadTask = nil
        activeDownloadRelease = nil
        progressHandler = nil
        stageHandler = nil
        installCompletion = nil
        DispatchQueue.main.async {
            completion?(result)
        }
    }
}

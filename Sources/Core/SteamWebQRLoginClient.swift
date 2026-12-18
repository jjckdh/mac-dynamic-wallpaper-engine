import AppKit
import CoreImage
import Foundation

struct SteamWebQRBeginResponse: Equatable {
    var clientID: String
    var requestID: String
    var challengeURL: String
    var interval: TimeInterval
    var allowedConfirmationTypes: [Int]
}

struct SteamWebQRPollResponse: Equatable {
    var newClientID: String?
    var newChallengeURL: String?
    var refreshToken: String?
    var accessToken: String?
    var accountName: String?
    var newGuardData: String?
    var hadRemoteInteraction: Bool
}

struct SteamWebQRAuthResult: Equatable {
    var accountName: String
    var refreshToken: String
    var accessToken: String
}

enum SteamWebQRLoginError: LocalizedError {
    case invalidResponse(String)
    case steamAPI(Int, String)

    var errorDescription: String? {
        switch self {
        case .invalidResponse(let detail):
            return detail
        case .steamAPI(let code, let message):
            if message.isEmpty {
                return "Steam 登录服务返回错误（EResult \(code)）"
            }
            return "Steam 登录服务返回错误（EResult \(code)）：\(message)"
        }
    }
}

enum SteamWebQRPayloadParser {
    static func parseBegin(data: Data) throws -> SteamWebQRBeginResponse {
        let response = try responseObject(from: data)
        guard let clientID = stringValue(response["client_id"]), !clientID.isEmpty,
              let requestID = stringValue(response["request_id"]), !requestID.isEmpty,
              let challengeURL = stringValue(response["challenge_url"]), !challengeURL.isEmpty else {
            throw SteamWebQRLoginError.invalidResponse("Steam 登录服务未返回有效的登录二维码")
        }
        let interval = max(1.0, doubleValue(response["interval"]) ?? 5.0)
        let confirmations = (response["allowed_confirmations"] as? [[String: Any]] ?? [])
            .compactMap { intValue($0["confirmation_type"]) }
        return SteamWebQRBeginResponse(
            clientID: clientID,
            requestID: requestID,
            challengeURL: challengeURL,
            interval: interval,
            allowedConfirmationTypes: confirmations
        )
    }

    static func parsePoll(data: Data) throws -> SteamWebQRPollResponse {
        let response = try responseObject(from: data)
        return SteamWebQRPollResponse(
            newClientID: nonEmptyString(response["new_client_id"]),
            newChallengeURL: nonEmptyString(response["new_challenge_url"]),
            refreshToken: nonEmptyString(response["refresh_token"]),
            accessToken: nonEmptyString(response["access_token"]),
            accountName: nonEmptyString(response["account_name"]),
            newGuardData: nonEmptyString(response["new_guard_data"]),
            hadRemoteInteraction: boolValue(response["had_remote_interaction"])
        )
    }

    private static func responseObject(from data: Data) throws -> [String: Any] {
        guard !data.isEmpty else {
            throw SteamWebQRLoginError.invalidResponse("Steam 登录服务返回了空响应")
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let preview = String(data: data.prefix(160), encoding: .utf8) ?? ""
            throw SteamWebQRLoginError.invalidResponse("无法解析 Steam 登录服务返回的数据：\(preview)")
        }
        if let code = intValue(root["eresult"]), code != 1 {
            throw SteamWebQRLoginError.steamAPI(code, stringValue(root["message"]) ?? "")
        }
        guard let response = root["response"] as? [String: Any] else {
            throw SteamWebQRLoginError.invalidResponse("Steam 登录服务返回的数据缺少 response 字段")
        }
        return response
    }

    static func stringValue(_ value: Any?) -> String? {
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    static func nonEmptyString(_ value: Any?) -> String? {
        guard let text = stringValue(value), !text.isEmpty else { return nil }
        return text
    }

    static func intValue(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let text = value as? String { return Int(text) }
        return nil
    }

    static func doubleValue(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let text = value as? String { return Double(text) }
        return nil
    }

    static func boolValue(_ value: Any?) -> Bool {
        if let number = value as? NSNumber { return number.boolValue }
        if let text = value as? String { return text == "1" || text.lowercased() == "true" }
        return false
    }
}

/// Renders a QR code image with Apple's built-in Core Image generator.
enum SteamQRCodeImageRenderer {
    static func renderImage(for text: String, targetPixels: CGFloat = 480) -> NSImage? {
        guard !text.isEmpty, let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let extent = output.extent
        guard extent.width > 0, extent.height > 0 else { return nil }

        let scale = max(1, floor(targetPixels / max(extent.width, extent.height)))
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext(options: nil)
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
}

/// Drives Steam's official QR authentication Web API directly over HTTPS.
/// This avoids depending on a long-lived Steam CM connection (which can take a minute or more
/// to come up on some networks) just to obtain the login QR code.
final class SteamWebQRLoginClient {
    private static let beginURL = URL(
        string: "https://api.steampowered.com/IAuthenticationService/BeginAuthSessionViaQR/v1/"
    )!
    private static let pollURL = URL(
        string: "https://api.steampowered.com/IAuthenticationService/PollAuthSessionStatus/v1/"
    )!

    private let queue = DispatchQueue(label: "cn.ncu.mdwe.steamwebqr.state")
    private let urlSession: URLSession

    private var stopped = false
    private var clientID = ""
    private var requestID = ""
    private var pollInterval: TimeInterval = 5
    private var pollWorkItem: DispatchWorkItem?
    private var consecutivePollFailures = 0
    private var consecutiveBeginFailures = 0
    private var lastChallengeAt = Date()
    private var didNotifyRemoteInteraction = false

    private var statusHandler: ((String) -> Void)?
    private var challengeHandler: ((String) -> Void)?
    private var interactionHandler: (() -> Void)?
    private var completion: ((Result<SteamWebQRAuthResult, Error>) -> Void)?

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 25
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        urlSession = URLSession(configuration: configuration)
    }

    deinit {
        urlSession.invalidateAndCancel()
    }

    /// All callbacks are invoked on the main queue.
    func start(
        onStatusMessage: @escaping (String) -> Void,
        onChallengeURL: @escaping (String) -> Void,
        onRemoteInteraction: @escaping () -> Void,
        completion: @escaping (Result<SteamWebQRAuthResult, Error>) -> Void
    ) {
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            self.statusHandler = onStatusMessage
            self.challengeHandler = onChallengeURL
            self.interactionHandler = onRemoteInteraction
            self.completion = completion
            self.lastChallengeAt = Date()
            self.beginSession()
        }
    }

    func cancel() {
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            self.stopped = true
            self.pollWorkItem?.cancel()
            self.pollWorkItem = nil
            self.completion = nil
            self.statusHandler = nil
            self.challengeHandler = nil
            self.interactionHandler = nil
            self.urlSession.invalidateAndCancel()
        }
    }

    private func beginSession() {
        guard !stopped else { return }
        let input: [String: Any] = [
            "website_id": "Client",
            "device_details": [
                "device_friendly_name": "MacDynamicWallpaperEngine",
                "platform_type": 1,
                "os_type": 16
            ]
        ]
        postWebAPI(Self.beginURL, input: input) { [weak self] result in
            guard let self else { return }
            self.queue.async {
                guard !self.stopped else { return }
                switch result {
                case .failure(let error):
                    self.retryBeginAfterFailure(error)
                case .success(let data):
                    do {
                        let begin = try SteamWebQRPayloadParser.parseBegin(data: data)
                        self.clientID = begin.clientID
                        self.requestID = begin.requestID
                        self.pollInterval = max(2, min(begin.interval, 15))
                        self.consecutiveBeginFailures = 0
                        self.consecutivePollFailures = 0
                        self.didNotifyRemoteInteraction = false
                        self.lastChallengeAt = Date()
                        let handler = self.challengeHandler
                        DispatchQueue.main.async { handler?(begin.challengeURL) }
                        self.schedulePoll()
                    } catch {
                        self.finish(.failure(error))
                    }
                }
            }
        }
    }

    private func poll() {
        guard !stopped else { return }
        let input: [String: Any] = [
            "client_id": clientID,
            "request_id": requestID
        ]
        postWebAPI(Self.pollURL, input: input) { [weak self] result in
            guard let self else { return }
            self.queue.async {
                guard !self.stopped else { return }
                switch result {
                case .failure(let error):
                    self.handlePollFailure(error)
                case .success(let data):
                    do {
                        let poll = try SteamWebQRPayloadParser.parsePoll(data: data)
                        self.handlePoll(poll)
                    } catch {
                        self.handlePollFailure(error)
                    }
                }
            }
        }
    }

    private func schedulePoll(after delay: TimeInterval? = nil) {
        guard !stopped else { return }
        pollWorkItem?.cancel()
        let wait = max(0.05, delay ?? pollInterval)
        let item = DispatchWorkItem { [weak self] in
            self?.poll()
        }
        pollWorkItem = item
        queue.asyncAfter(deadline: .now() + wait, execute: item)
    }

    private func handlePoll(_ poll: SteamWebQRPollResponse) {
        consecutivePollFailures = 0

        if let newClientID = poll.newClientID, !newClientID.isEmpty {
            clientID = newClientID
        }
        if let newURL = poll.newChallengeURL, !newURL.isEmpty {
            lastChallengeAt = Date()
            didNotifyRemoteInteraction = false
            let handler = challengeHandler
            DispatchQueue.main.async { handler?(newURL) }
        }
        if poll.hadRemoteInteraction && !didNotifyRemoteInteraction {
            didNotifyRemoteInteraction = true
            let handler = interactionHandler
            DispatchQueue.main.async { handler?() }
        }

        if let refreshToken = poll.refreshToken, !refreshToken.isEmpty {
            guard let accountName = poll.accountName, !accountName.isEmpty else {
                finish(.failure(SteamWebQRLoginError.invalidResponse("Steam 登录成功但未返回账号名称")))
                return
            }
            finish(.success(SteamWebQRAuthResult(
                accountName: accountName,
                refreshToken: refreshToken,
                accessToken: poll.accessToken ?? ""
            )))
            return
        }

        // Steam normally rotates the challenge URL every ~20 seconds. If it stops rotating
        // (for example after the server-side session expires), create a fresh session.
        if Date().timeIntervalSince(lastChallengeAt) > 120 {
            lastChallengeAt = Date()
            beginSession()
            return
        }

        schedulePoll()
    }

    private func retryBeginAfterFailure(_ error: Error) {
        consecutiveBeginFailures += 1
        if consecutiveBeginFailures >= 3 {
            finish(.failure(error))
            return
        }
        let attempt = consecutiveBeginFailures
        let message = "连接 Steam 登录服务失败，正在自动重试（\(attempt)/2）..."
        let handler = statusHandler
        DispatchQueue.main.async { handler?(message) }
        let delay: TimeInterval = attempt == 1 ? 2.0 : 4.0
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, !self.stopped else { return }
            self.beginSession()
        }
    }

    private func handlePollFailure(_ error: Error) {
        consecutivePollFailures += 1
        if consecutivePollFailures >= 5 {
            finish(.failure(error))
            return
        }
        let backoff = min(pollInterval * pow(1.5, Double(consecutivePollFailures - 1)), 20)
        schedulePoll(after: backoff)
    }

    private func finish(_ result: Result<SteamWebQRAuthResult, Error>) {
        guard !stopped else { return }
        stopped = true
        pollWorkItem?.cancel()
        pollWorkItem = nil
        let completion = self.completion
        self.completion = nil
        statusHandler = nil
        challengeHandler = nil
        interactionHandler = nil
        urlSession.finishTasksAndInvalidate()
        DispatchQueue.main.async { completion?(result) }
    }

    private static func friendlyNetworkDetail(_ error: Error) -> String {
        guard let urlError = error as? URLError else { return error.localizedDescription }
        switch urlError.code {
        case .timedOut:
            return "请求超时"
        case .notConnectedToInternet:
            return "当前没有网络连接"
        case .cannotConnectToHost:
            return "无法连接到服务器"
        case .networkConnectionLost:
            return "网络连接中断"
        case .dnsLookupFailed, .cannotFindHost:
            return "域名解析失败"
        case .secureConnectionFailed:
            return "安全连接失败"
        default:
            return urlError.localizedDescription
        }
    }

    private func postWebAPI(
        _ url: URL,
        input: [String: Any],
        completion: @escaping (Result<Data, Error>) -> Void
    ) {
        guard let jsonData = try? JSONSerialization.data(withJSONObject: input),
              let jsonText = String(data: jsonData, encoding: .utf8) else {
            completion(.failure(SteamWebQRLoginError.invalidResponse("无法构造 Steam 登录请求")))
            return
        }

        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encoded = jsonText.addingPercentEncoding(withAllowedCharacters: allowed) ?? jsonText

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("MacDynamicWallpaperEngine/1.0", forHTTPHeaderField: "User-Agent")
        request.httpBody = Data("input_json=\(encoded)".utf8)

        urlSession.dataTask(with: request) { data, response, error in
            if let error {
                let detail = Self.friendlyNetworkDetail(error)
                completion(.failure(NSError(
                    domain: "SteamWebQRLoginClient",
                    code: 1001,
                    userInfo: [NSLocalizedDescriptionKey: "无法连接 Steam 登录服务（\(detail)）。请检查网络或代理后点击“刷新二维码”重试。"]
                )))
                return
            }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                completion(.failure(SteamWebQRLoginError.invalidResponse("Steam 登录服务返回 HTTP \(http.statusCode)")))
                return
            }
            completion(.success(data ?? Data()))
        }.resume()
    }
}

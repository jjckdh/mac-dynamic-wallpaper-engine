import AppKit
import Compression
import CoreGraphics
import Foundation

enum SteamProtobufCodec {
    struct Field {
        let field: Int
        let wireType: Int
        let varint: UInt64
        let fixed64: UInt64
        let bytes: Data
    }

    static func appendVarint(_ value: UInt64, to data: inout Data) {
        var v = value
        while true {
            let byte = UInt8(v & 0x7F)
            v >>= 7
            if v == 0 {
                data.append(byte)
                break
            } else {
                data.append(byte | 0x80)
            }
        }
    }

    static func appendTag(field: Int, wireType: Int, to data: inout Data) {
        appendVarint(UInt64((field << 3) | (wireType & 0x7)), to: &data)
    }

    static func appendUInt32(field: Int, value: UInt32, to data: inout Data) {
        appendTag(field: field, wireType: 0, to: &data)
        appendVarint(UInt64(value), to: &data)
    }

    static func appendInt32(field: Int, value: Int32, to data: inout Data) {
        appendTag(field: field, wireType: 0, to: &data)
        appendVarint(UInt64(bitPattern: Int64(value)), to: &data)
    }

    static func appendBool(field: Int, value: Bool, to data: inout Data) {
        appendTag(field: field, wireType: 0, to: &data)
        data.append(value ? 1 : 0)
    }

    static func appendFixed64(field: Int, value: UInt64, to data: inout Data) {
        appendTag(field: field, wireType: 1, to: &data)
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { ptr in
            data.append(contentsOf: ptr)
        }
    }

    static func appendString(field: Int, value: String, to data: inout Data) {
        appendBytes(field: field, value: Data(value.utf8), to: &data)
    }

    static func appendBytes(field: Int, value: Data, to data: inout Data) {
        appendTag(field: field, wireType: 2, to: &data)
        appendVarint(UInt64(value.count), to: &data)
        data.append(value)
    }

    static func parseFields(from data: Data) -> [Field] {
        var result: [Field] = []
        var idx = 0
        let count = data.count

        func readVarint() -> UInt64? {
            var val: UInt64 = 0
            var shift: UInt64 = 0
            while idx < count && shift < 64 {
                let b = data[idx]
                idx += 1
                val |= UInt64(b & 0x7F) << shift
                if (b & 0x80) == 0 {
                    return val
                }
                shift += 7
            }
            return nil
        }

        while idx < count {
            guard let tag = readVarint() else { break }
            let fieldNum = Int(tag >> 3)
            let wireType = Int(tag & 0x7)
            if fieldNum <= 0 { break }

            switch wireType {
            case 0:
                guard let v = readVarint() else { return result }
                result.append(Field(field: fieldNum, wireType: 0, varint: v, fixed64: 0, bytes: Data()))
            case 1:
                guard idx + 8 <= count else { return result }
                var raw: UInt64 = 0
                for bIdx in 0..<8 {
                    raw |= UInt64(data[idx + bIdx]) << UInt64(bIdx * 8)
                }
                idx += 8
                result.append(Field(field: fieldNum, wireType: 1, varint: 0, fixed64: raw, bytes: Data()))
            case 2:
                guard let lenU64 = readVarint(), lenU64 <= UInt64(count - idx) else { return result }
                let len = Int(lenU64)
                let slice = data.subdata(in: idx..<(idx + len))
                idx += len
                result.append(Field(field: fieldNum, wireType: 2, varint: 0, fixed64: 0, bytes: slice))
            case 5:
                guard idx + 4 <= count else { return result }
                var raw32: UInt64 = 0
                for bIdx in 0..<4 {
                    raw32 |= UInt64(data[idx + bIdx]) << UInt64(bIdx * 8)
                }
                idx += 4
                result.append(Field(field: fieldNum, wireType: 5, varint: raw32, fixed64: 0, bytes: Data()))
            default:
                return result
            }
        }
        return result
    }
}

enum SteamCompressionHelper {
    static func inflateRawDeflate(_ data: Data, expectedSize: Int = 0) -> Data? {
        guard !data.isEmpty else { return Data() }
        var dstCapacity = max(expectedSize > 0 ? expectedSize + 64 : 0, data.count * 4, 4096)
        let maxCapacity = 4 * 1024 * 1024

        while dstCapacity <= maxCapacity {
            var out = Data(count: dstCapacity)
            let decodedSize: Int = data.withUnsafeBytes { srcBuf in
                guard let srcPtr = srcBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return out.withUnsafeMutableBytes { dstBuf in
                    guard let dstPtr = dstBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    return compression_decode_buffer(
                        dstPtr,
                        dstCapacity,
                        srcPtr,
                        data.count,
                        nil,
                        COMPRESSION_ZLIB
                    )
                }
            }
            if decodedSize == 0 {
                return nil
            }
            if decodedSize < dstCapacity || (expectedSize > 0 && decodedSize == expectedSize) {
                out.count = decodedSize
                return out
            }
            dstCapacity *= 2
        }
        return nil
    }

    static func deflateRaw(_ data: Data) -> Data? {
        if data.isEmpty { return Data() }
        let dstCapacity = max(data.count + 512, 1024)
        var out = Data(count: dstCapacity)
        let encodedSize: Int = data.withUnsafeBytes { srcBuf in
            guard let srcPtr = srcBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return out.withUnsafeMutableBytes { dstBuf in
                guard let dstPtr = dstBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(
                    dstPtr,
                    dstCapacity,
                    srcPtr,
                    data.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard encodedSize > 0 else { return nil }
        out.count = encodedSize
        return out
    }

    static func gunzip(_ data: Data) -> Data? {
        guard data.count >= 18, data[0] == 0x1F, data[1] == 0x8B, data[2] == 0x08 else {
            return nil
        }
        let flags = data[3]
        var offset = 10

        if (flags & 0x04) != 0 {
            guard offset + 2 <= data.count else { return nil }
            let xlen = Int(data[offset]) | (Int(data[offset + 1]) << 8)
            offset += 2 + xlen
        }
        if (flags & 0x08) != 0 {
            while offset < data.count && data[offset] != 0 { offset += 1 }
            offset += 1
        }
        if (flags & 0x10) != 0 {
            while offset < data.count && data[offset] != 0 { offset += 1 }
            offset += 1
        }
        if (flags & 0x02) != 0 {
            offset += 2
        }

        guard offset + 8 <= data.count else { return nil }
        let trailerOffset = data.count - 8
        let expectedSize = Int(data[trailerOffset + 4])
            | (Int(data[trailerOffset + 5]) << 8)
            | (Int(data[trailerOffset + 6]) << 16)
            | (Int(data[trailerOffset + 7]) << 24)
        let rawDeflate = data.subdata(in: offset..<trailerOffset)
        return inflateRawDeflate(rawDeflate, expectedSize: expectedSize)
    }
}

enum SteamAccountStoreParser {
    static func parseLoginTokens(fromAccountConfigData data: Data) -> [String: String] {
        guard let inflated = SteamCompressionHelper.inflateRawDeflate(data) else {
            return [:]
        }
        var tokens: [String: String] = [:]
        let topFields = SteamProtobufCodec.parseFields(from: inflated)
        for item in topFields where item.field == 4 && item.wireType == 2 {
            let entryFields = SteamProtobufCodec.parseFields(from: item.bytes)
            var key = ""
            var val = ""
            for f in entryFields where f.wireType == 2 {
                if f.field == 1, let s = String(data: f.bytes, encoding: .utf8) {
                    key = s.trimmingCharacters(in: .whitespacesAndNewlines)
                } else if f.field == 2, let s = String(data: f.bytes, encoding: .utf8) {
                    val = s.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            if !key.isEmpty && !val.isEmpty {
                tokens[key] = val
            }
        }
        return tokens
    }

    static func findAccountConfigFiles(under rootDir: URL) -> [URL] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: rootDir,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: []
        ) else {
            return []
        }

        var found: [(url: URL, mtime: Date)] = []
        for case let fileURL as URL in enumerator {
            if fileURL.lastPathComponent == "account.config" {
                let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey])
                if vals?.isRegularFile == true {
                    found.append((fileURL, vals?.contentModificationDate ?? .distantPast))
                }
            }
        }
        found.sort { $0.mtime > $1.mtime }
        return found.map { $0.url }
    }

    static func findAllAccountConfigFiles(extraRoots: [URL] = []) -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let roots = extraRoots + [
            home.appendingPathComponent("Library/Application Support/IsolatedStorage", isDirectory: true),
            home.appendingPathComponent(".local/share/IsolatedStorage", isDirectory: true),
            home.appendingPathComponent(".config/.isolatedstorage", isDirectory: true),
        ]
        var seen: Set<String> = []
        var collected: [(url: URL, mtime: Date)] = []
        for root in roots {
            for fileURL in findAccountConfigFiles(under: root) {
                let stdPath = fileURL.standardizedFileURL.path
                guard seen.insert(stdPath).inserted else { continue }
                let vals = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey])
                collected.append((fileURL, vals?.contentModificationDate ?? .distantPast))
            }
        }
        collected.sort { $0.mtime > $1.mtime }
        return collected.map { $0.url }
    }

    static func decodeJWTPayload(_ jwt: String) -> (steamID: UInt64, exp: Date?)? {
        let parts = jwt.components(separatedBy: ".")
        guard parts.count >= 2 else { return nil }
        var b64 = parts[1]
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = b64.count % 4
        if rem > 0 {
            b64.append(String(repeating: "=", count: 4 - rem))
        }
        guard let payloadData = Data(base64Encoded: b64),
              let json = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any] else {
            return nil
        }

        let steamID: UInt64
        if let subStr = json["sub"] as? String, let parsed = UInt64(subStr) {
            steamID = parsed
        } else if let subNum = json["sub"] as? NSNumber {
            steamID = subNum.uint64Value
        } else {
            return nil
        }
        guard steamID > 0 else { return nil }

        var expDate: Date? = nil
        if let expNum = json["exp"] as? NSNumber {
            expDate = Date(timeIntervalSince1970: expNum.doubleValue)
        }
        return (steamID, expDate)
    }

    static func stripANSIEscapes(_ input: String) -> String {
        var result = input
        if let oscRegex = try? NSRegularExpression(pattern: "\u{001B}\\][^\u{0007}\u{001B}]*(?:\u{0007}|\u{001B}\\\\)", options: []) {
            let range = NSRange(location: 0, length: (result as NSString).length)
            result = oscRegex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: "")
        }
        if let csiRegex = try? NSRegularExpression(pattern: "\u{001B}\\[[0-9;?]*[A-Za-z]", options: []) {
            let range = NSRange(location: 0, length: (result as NSString).length)
            result = csiRegex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: "")
        }
        return result
    }

    static func isQRHalfBlockLine(_ line: String) -> Bool {
        let clean = stripANSIEscapes(line)
        guard !clean.isEmpty else { return false }
        let hasBlock = clean.contains("█") || clean.contains("▀") || clean.contains("▄")
        guard hasBlock else { return false }
        return clean.unicodeScalars.allSatisfy { scalar in
            scalar == " " || scalar == "\t" || scalar == "█" || scalar == "▀" || scalar == "▄"
        }
    }

    static func renderQRImage(fromUnicodeHalfBlockLines rawLines: [String], targetPixels: Int = 260) -> NSImage? {
        let lines = rawLines
            .map { stripANSIEscapes($0).replacingOccurrences(of: "\r", with: "") }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return nil }

        let width = lines.map { $0.count }.max() ?? 0
        let height = lines.count * 2
        guard width >= 16, height >= 16 else { return nil }

        var grid = [[Bool]](repeating: [Bool](repeating: false, count: width), count: height)
        for (rowIdx, line) in lines.enumerated() {
            let chars = Array(line)
            for colIdx in 0..<width {
                let ch: Character = colIdx < chars.count ? chars[colIdx] : " "
                let topRow = rowIdx * 2
                let botRow = topRow + 1
                switch ch {
                case "█":
                    grid[topRow][colIdx] = true
                    grid[botRow][colIdx] = true
                case "▀":
                    grid[topRow][colIdx] = true
                    grid[botRow][colIdx] = false
                case "▄":
                    grid[topRow][colIdx] = false
                    grid[botRow][colIdx] = true
                default:
                    grid[topRow][colIdx] = false
                    grid[botRow][colIdx] = false
                }
            }
        }

        // Normalize polarity so quiet zone (0,0) is always white (false) and QR modules are black (true)
        if grid[0][0] {
            for r in 0..<height {
                for c in 0..<width {
                    grid[r][c].toggle()
                }
            }
        }

        let quietPad = 2
        let canvasW = width + quietPad * 2
        let canvasH = height + quietPad * 2
        var rgba = [UInt8](repeating: 255, count: canvasW * canvasH * 4)

        for r in 0..<height {
            for c in 0..<width where grid[r][c] {
                let dstR = r + quietPad
                let dstC = c + quietPad
                let offset = (dstR * canvasW + dstC) * 4
                rgba[offset] = 0
                rgba[offset + 1] = 0
                rgba[offset + 2] = 0
                rgba[offset + 3] = 255
            }
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let rawCG = CGImage(
                  width: canvasW,
                  height: canvasH,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: canvasW * 4,
                  space: colorSpace,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              ) else {
            return nil
        }

        let side = max(targetPixels, canvasW)
        guard let ctx = CGContext(
            data: nil,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return NSImage(cgImage: rawCG, size: NSSize(width: side, height: side))
        }

        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        ctx.interpolationQuality = .none
        ctx.draw(rawCG, in: CGRect(x: 0, y: 0, width: side, height: side))

        guard let scaledCG = ctx.makeImage() else {
            return NSImage(cgImage: rawCG, size: NSSize(width: side, height: side))
        }
        return NSImage(cgImage: scaledCG, size: NSSize(width: side, height: side))
    }
}

final class SteamCMWebTokenClient {
    private static let protoMask: UInt32 = 0x8000_0000
    private static let emsgMulti: UInt32 = 1
    private static let emsgServiceMethodResponse: UInt32 = 147
    private static let emsgServiceMethodCallFromClient: UInt32 = 151
    private static let emsgClientLogOnResponse: UInt32 = 751
    private static let emsgClientLogon: UInt32 = 5514
    private static let emsgClientHello: UInt32 = 9805

    private static let generateAccessTokenURL = URL(
        string: "https://api.steampowered.com/IAuthenticationService/GenerateAccessTokenForApp/v1/"
    )!
    private static let cmDirectoryBaseURL = "https://api.steampowered.com/ISteamDirectory/GetCMListForConnect/v1/?cmtype=websockets&maxcount=8"
    private static let endpointQueue = DispatchQueue(label: "cn.ncu.mdwe.cmtoken.endpointcache")
    private static var lastWorkingEndpoint: String?
    private static let fallbackEndpoints = [
        "cmp1-iad1.steamserver.net:27017",
        "cmp1-fra1.steamserver.net:27017",
        "cmp1-sea1.steamserver.net:27017",
    ]

    static func generateWebAccessToken(
        steamID: UInt64,
        refreshToken: String,
        cellID: Int? = nil,
        timeout: TimeInterval = 6.0,
        completion: @escaping (Result<(accessToken: String, renewedRefreshToken: String?), Error>) -> Void
    ) {
        let cleanToken = refreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard steamID > 0, !cleanToken.isEmpty else {
            completion(.failure(NSError(
                domain: "SteamCMWebTokenClient",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Steam 登录凭证无效，请重新扫码登录"]
            )))
            return
        }

        requestAccessTokenViaHTTPS(steamID: steamID, refreshToken: cleanToken) { httpsResult in
            switch httpsResult {
            case .success(let pair):
                completion(.success(pair))
            case .failure(let err):
                let nsErr = err as NSError
                if nsErr.domain == "SteamCMWebTokenClient" && [5, 63, 84, 85].contains(nsErr.code) {
                    completion(.failure(err))
                    return
                }
                Self.fetchCMEndpoints(cellID: cellID) { endpoints in
                    var ordered: [String] = []
                    if let cached = Self.endpointQueue.sync(execute: { Self.lastWorkingEndpoint }), !cached.isEmpty {
                        ordered.append(cached)
                    }
                    for ep in (endpoints.isEmpty ? Self.fallbackEndpoints : endpoints) where !ordered.contains(ep) {
                        ordered.append(ep)
                    }
                    let candidates = Array(ordered.prefix(4))
                    Self.tryConnectEndpoints(
                        candidates,
                        index: 0,
                        steamID: steamID,
                        refreshToken: cleanToken,
                        timeout: min(timeout, 4.5),
                        completion: completion
                    )
                }
            }
        }
    }

    private static func requestAccessTokenViaHTTPS(
        steamID: UInt64,
        refreshToken: String,
        completion: @escaping (Result<(accessToken: String, renewedRefreshToken: String?), Error>) -> Void
    ) {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encodedToken = refreshToken.addingPercentEncoding(withAllowedCharacters: allowed) ?? refreshToken
        let bodyText = "refresh_token=\(encodedToken)&steamid=\(steamID)&renewal_type=0"

        var req = URLRequest(url: generateAccessTokenURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6.0)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("https://steamcommunity.com", forHTTPHeaderField: "Referer")
        req.httpBody = Data(bodyText.utf8)

        URLSession.shared.dataTask(with: req) { data, response, error in
            if let error {
                completion(.failure(error))
                return
            }
            let http = response as? HTTPURLResponse
            let headerEresult = http?.value(forHTTPHeaderField: "X-eresult").flatMap { Int($0) }
            if let code = headerEresult, [5, 63, 84, 85].contains(code) {
                completion(.failure(NSError(
                    domain: "SteamCMWebTokenClient",
                    code: code,
                    userInfo: [NSLocalizedDescriptionKey: "Steam 登录态校验失败（EResult \(code)），请重新扫码登录"]
                )))
                return
            }
            guard let data, !data.isEmpty,
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                completion(.failure(NSError(
                    domain: "SteamCMWebTokenClient",
                    code: 20,
                    userInfo: [NSLocalizedDescriptionKey: "Steam Web API 未返回有效响应"]
                )))
                return
            }
            if let jsonEresult = (root["eresult"] as? NSNumber)?.intValue, [5, 63, 84, 85].contains(jsonEresult) {
                completion(.failure(NSError(
                    domain: "SteamCMWebTokenClient",
                    code: jsonEresult,
                    userInfo: [NSLocalizedDescriptionKey: "Steam 登录态校验失败（EResult \(jsonEresult)），请重新扫码登录"]
                )))
                return
            }
            if let resp = root["response"] as? [String: Any],
               let accessToken = (resp["access_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !accessToken.isEmpty {
                let renewed = (resp["refresh_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                completion(.success((accessToken, renewed?.isEmpty == false ? renewed : nil)))
                return
            }
            completion(.failure(NSError(
                domain: "SteamCMWebTokenClient",
                code: 21,
                userInfo: [NSLocalizedDescriptionKey: "Steam Web API 未返回网页访问令牌"]
            )))
        }.resume()
    }

    private static func fetchCMEndpoints(cellID: Int?, completion: @escaping ([String]) -> Void) {
        var urlStr = cmDirectoryBaseURL
        if let cid = cellID, cid > 0 {
            urlStr += "&cellid=\(cid)"
        }
        guard let url = URL(string: urlStr) else {
            completion(Self.fallbackEndpoints)
            return
        }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5.0)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: req) { data, _, _ in
            guard let data,
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let response = root["response"] as? [String: Any],
                  let serverList = response["serverlist"] as? [[String: Any]] else {
                completion(Self.fallbackEndpoints)
                return
            }
            let endpoints = serverList.compactMap { item -> String? in
                if let ep = item["endpoint"] as? String, !ep.isEmpty {
                    return ep
                }
                if let host = item["host"] as? String, let port = item["port"] as? Int, !host.isEmpty {
                    return "\(host):\(port)"
                }
                return nil
            }
            completion(endpoints.isEmpty ? Self.fallbackEndpoints : endpoints)
        }.resume()
    }

    private static func tryConnectEndpoints(
        _ endpoints: [String],
        index: Int,
        steamID: UInt64,
        refreshToken: String,
        timeout: TimeInterval,
        completion: @escaping (Result<(accessToken: String, renewedRefreshToken: String?), Error>) -> Void
    ) {
        guard index < endpoints.count else {
            completion(.failure(NSError(
                domain: "SteamCMWebTokenClient",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "无法连接 Steam CM 服务器获取网页令牌"]
            )))
            return
        }

        let endpoint = endpoints[index]
        guard let wsURL = URL(string: "wss://\(endpoint)/cmsocket/") else {
            tryConnectEndpoints(endpoints, index: index + 1, steamID: steamID, refreshToken: refreshToken, timeout: timeout, completion: completion)
            return
        }

        let stateQueue = DispatchQueue(label: "cn.ncu.mdwe.cmtoken.\(UUID().uuidString)")
        var finished = false
        var canRetryNextEndpoint = true
        let session = URLSession(configuration: .ephemeral)
        let task = session.webSocketTask(with: wsURL)

        let timeoutItem = DispatchWorkItem {
            let shouldComplete: Bool = stateQueue.sync {
                guard !finished else { return false }
                finished = true
                return true
            }
            guard shouldComplete else { return }
            task.cancel(with: .goingAway, reason: nil)
            session.invalidateAndCancel()
            if index + 1 < endpoints.count {
                tryConnectEndpoints(endpoints, index: index + 1, steamID: steamID, refreshToken: refreshToken, timeout: timeout, completion: completion)
            } else {
                completion(.failure(NSError(
                    domain: "SteamCMWebTokenClient",
                    code: 3,
                    userInfo: [NSLocalizedDescriptionKey: "连接 Steam 服务器超时（\(endpoint)）"]
                )))
            }
        }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout, execute: timeoutItem)

        func finishOnce(_ result: Result<(accessToken: String, renewedRefreshToken: String?), Error>) {
            let shouldRun: Bool = stateQueue.sync {
                guard !finished else { return false }
                finished = true
                return true
            }
            guard shouldRun else { return }
            timeoutItem.cancel()
            task.cancel(with: .normalClosure, reason: nil)
            session.invalidateAndCancel()
            completion(result)
        }

        func handleConnectionFailure(_ err: Error) {
            let decision: (ignore: Bool, shouldRetry: Bool) = stateQueue.sync {
                guard !finished else { return (true, false) }
                finished = true
                let retry = canRetryNextEndpoint && (index + 1 < endpoints.count)
                return (false, retry)
            }
            guard !decision.ignore else { return }
            timeoutItem.cancel()
            task.cancel(with: .goingAway, reason: nil)
            session.invalidateAndCancel()
            if decision.shouldRetry {
                tryConnectEndpoints(endpoints, index: index + 1, steamID: steamID, refreshToken: refreshToken, timeout: timeout, completion: completion)
            } else {
                completion(.failure(err))
            }
        }

        func sendPacket(emsg: UInt32, header: Data, body: Data, completionHandler: @escaping (Error?) -> Void) {
            let packet = buildPacket(emsg: emsg, header: header, body: body)
            task.send(.data(packet), completionHandler: completionHandler)
        }

        func handleDecodedPacket(_ packetData: Data) {
            guard packetData.count >= 8 else { return }
            let rawEMsg = readUInt32LE(packetData, at: 0)
            let isProto = (rawEMsg & Self.protoMask) != 0
            let emsg = rawEMsg & ~Self.protoMask
            guard isProto else { return }

            let hdrLen = Int(readUInt32LE(packetData, at: 4))
            guard hdrLen >= 0, 8 + hdrLen <= packetData.count else { return }
            let hdrData = packetData.subdata(in: 8..<(8 + hdrLen))
            let bodyData = packetData.subdata(in: (8 + hdrLen)..<packetData.count)

            if emsg == Self.emsgMulti {
                let multiFields = SteamProtobufCodec.parseFields(from: bodyData)
                var sizeUnzipped: Int = 0
                var payload = Data()
                for f in multiFields {
                    if f.field == 1 && f.wireType == 0 {
                        sizeUnzipped = Int(f.varint)
                    } else if f.field == 2 && f.wireType == 2 {
                        payload = f.bytes
                    }
                }
                let unpacked: Data
                if sizeUnzipped > 0 {
                    guard let unzipped = SteamCompressionHelper.gunzip(payload) else { return }
                    unpacked = unzipped
                } else {
                    unpacked = payload
                }
                var cursor = 0
                while cursor + 4 <= unpacked.count {
                    let subLen = Int(readUInt32LE(unpacked, at: cursor))
                    cursor += 4
                    guard subLen > 0, cursor + subLen <= unpacked.count else { break }
                    handleDecodedPacket(unpacked.subdata(in: cursor..<(cursor + subLen)))
                    cursor += subLen
                }
                return
            }

            if emsg == Self.emsgClientLogOnResponse {
                stateQueue.sync { canRetryNextEndpoint = false }
                let hdrFields = SteamProtobufCodec.parseFields(from: hdrData)
                let bodyFields = SteamProtobufCodec.parseFields(from: bodyData)
                let clientSessionID = Int32(truncatingIfNeeded: hdrFields.first(where: { $0.field == 2 })?.varint ?? 0)
                let eresult = Int32(truncatingIfNeeded: bodyFields.first(where: { $0.field == 1 })?.varint ?? 2)

                guard eresult == 1 else {
                    finishOnce(.failure(NSError(
                        domain: "SteamCMWebTokenClient",
                        code: Int(eresult),
                        userInfo: [NSLocalizedDescriptionKey: "Steam 登录态校验失败（EResult \(eresult)），请重新扫码登录"]
                    )))
                    return
                }
                Self.endpointQueue.sync { Self.lastWorkingEndpoint = endpoint }

                var svcHdr = Data()
                SteamProtobufCodec.appendFixed64(field: 1, value: steamID, to: &svcHdr)
                SteamProtobufCodec.appendInt32(field: 2, value: clientSessionID, to: &svcHdr)
                SteamProtobufCodec.appendFixed64(field: 10, value: 1, to: &svcHdr)
                SteamProtobufCodec.appendString(field: 12, value: "Authentication.GenerateAccessTokenForApp#1", to: &svcHdr)
                SteamProtobufCodec.appendInt32(field: 32, value: 1, to: &svcHdr)

                var svcBody = Data()
                SteamProtobufCodec.appendString(field: 1, value: refreshToken, to: &svcBody)
                SteamProtobufCodec.appendFixed64(field: 2, value: steamID, to: &svcBody)
                SteamProtobufCodec.appendInt32(field: 3, value: 0, to: &svcBody)

                sendPacket(emsg: Self.emsgServiceMethodCallFromClient, header: svcHdr, body: svcBody) { err in
                    if let err {
                        finishOnce(.failure(err))
                    }
                }
                return
            }

            if emsg == Self.emsgServiceMethodResponse {
                let hdrFields = SteamProtobufCodec.parseFields(from: hdrData)
                let jobTarget = hdrFields.first(where: { $0.field == 11 && $0.wireType == 1 })?.fixed64 ?? 0
                guard jobTarget == 1 else { return }

                let hdrEresult = hdrFields.first(where: { $0.field == 13 && $0.wireType == 0 }).map { Int32(truncatingIfNeeded: $0.varint) } ?? 1
                let errMsg = hdrFields.first(where: { $0.field == 14 && $0.wireType == 2 }).flatMap { String(data: $0.bytes, encoding: .utf8) }
                guard hdrEresult == 1 else {
                    finishOnce(.failure(NSError(
                        domain: "SteamCMWebTokenClient",
                        code: Int(hdrEresult),
                        userInfo: [NSLocalizedDescriptionKey: "刷新网页令牌失败（EResult \(hdrEresult)\(errMsg.map { ": \($0)" } ?? "")）"]
                    )))
                    return
                }

                let bodyFields = SteamProtobufCodec.parseFields(from: bodyData)
                let accessToken = bodyFields.first(where: { $0.field == 1 && $0.wireType == 2 })
                    .flatMap { String(data: $0.bytes, encoding: .utf8) } ?? ""
                let newRefresh = bodyFields.first(where: { $0.field == 2 && $0.wireType == 2 })
                    .flatMap { String(data: $0.bytes, encoding: .utf8) }
                guard !accessToken.isEmpty else {
                    finishOnce(.failure(NSError(
                        domain: "SteamCMWebTokenClient",
                        code: 4,
                        userInfo: [NSLocalizedDescriptionKey: "Steam 返回了空的网页访问令牌"]
                    )))
                    return
                }
                finishOnce(.success((accessToken, newRefresh)))
            }
        }

        func receiveNext() {
            let isDone = stateQueue.sync { finished }
            if isDone { return }
            task.receive { result in
                switch result {
                case .success(let message):
                    switch message {
                    case .data(let data):
                        handleDecodedPacket(data)
                    case .string(let text):
                        if let data = text.data(using: .utf8) {
                            handleDecodedPacket(data)
                        }
                    @unknown default:
                        break
                    }
                    receiveNext()
                case .failure(let error):
                    handleConnectionFailure(error)
                }
            }
        }

        task.resume()
        receiveNext()

        var helloBody = Data()
        SteamProtobufCodec.appendUInt32(field: 1, value: 65580, to: &helloBody)
        sendPacket(emsg: Self.emsgClientHello, header: Data(), body: helloBody) { err in
            if let err {
                handleConnectionFailure(err)
                return
            }
            var logonHdr = Data()
            SteamProtobufCodec.appendFixed64(field: 1, value: steamID, to: &logonHdr)
            SteamProtobufCodec.appendInt32(field: 2, value: 0, to: &logonHdr)

            var logonBody = Data()
            SteamProtobufCodec.appendUInt32(field: 1, value: 65580, to: &logonBody)
            SteamProtobufCodec.appendUInt32(field: 3, value: 0, to: &logonBody)
            SteamProtobufCodec.appendString(field: 6, value: "english", to: &logonBody)
            SteamProtobufCodec.appendInt32(field: 7, value: 16, to: &logonBody)
            SteamProtobufCodec.appendBool(field: 8, value: true, to: &logonBody)
            SteamProtobufCodec.appendString(field: 108, value: refreshToken, to: &logonBody)

            sendPacket(emsg: Self.emsgClientLogon, header: logonHdr, body: logonBody) { err2 in
                if let err2 {
                    handleConnectionFailure(err2)
                }
            }
        }
    }

    private static func buildPacket(emsg: UInt32, header: Data, body: Data) -> Data {
        var packet = Data(capacity: 8 + header.count + body.count)
        var rawEMsg = (emsg | protoMask).littleEndian
        var hdrLen = UInt32(header.count).littleEndian
        withUnsafeBytes(of: &rawEMsg) { packet.append(contentsOf: $0) }
        withUnsafeBytes(of: &hdrLen) { packet.append(contentsOf: $0) }
        packet.append(header)
        packet.append(body)
        return packet
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}

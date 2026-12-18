import CryptoKit
import Foundation

/// Writes the freshly obtained Steam refresh token into DepotDownloader's own
/// `account.config` so the existing `-username <name> -remember-password` download
/// flow keeps working without another QR scan.
enum DepotDownloaderAccountStore {
    private static let assemFilesName = "AssemFiles"
    private static let accountConfigName = "account.config"

    static func accountConfigData(accountName: String, refreshToken: String) -> Data? {
        mergeAccountConfigData(
            existingData: nil,
            accountName: accountName,
            refreshToken: refreshToken,
            expectedSteamID: nil,
            overwriteExistingToken: true
        )?.data
    }

    static func mergeAccountConfigData(
        existingData: Data?,
        accountName: String,
        refreshToken: String,
        expectedSteamID: UInt64? = nil,
        overwriteExistingToken: Bool = true
    ) -> (data: Data, didChange: Bool)? {
        let cleanName = accountName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanToken = refreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, !cleanToken.isEmpty else { return nil }

        var preservedOtherTopFields: [SteamProtobufCodec.Field] = []
        var preservedOtherTokens: [SteamProtobufCodec.Field] = []

        if let existingData, !existingData.isEmpty,
           let inflated = SteamCompressionHelper.inflateRawDeflate(existingData),
           !inflated.isEmpty {
            let topFields = SteamProtobufCodec.parseFields(from: inflated)
            var existingEntries: [(key: String, value: String)] = []

            for item in topFields {
                if item.field == 4 && item.wireType == 2 {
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
                        existingEntries.append((key, val))
                    }
                    if key.caseInsensitiveCompare(cleanName) != .orderedSame {
                        preservedOtherTokens.append(item)
                    }
                } else {
                    preservedOtherTopFields.append(item)
                }
            }

            if !overwriteExistingToken {
                let matchingEntry = existingEntries.first(where: { $0.key == cleanName })
                    ?? existingEntries.first(where: { $0.key.caseInsensitiveCompare(cleanName) == .orderedSame })
                if let entry = matchingEntry,
                   entry.key == cleanName,
                   let jwt = SteamAccountStoreParser.decodeJWTPayload(entry.value),
                   (expectedSteamID == nil || jwt.steamID == expectedSteamID),
                   (jwt.exp == nil || jwt.exp! > Date().addingTimeInterval(300)) {
                    return (existingData, false)
                }
            }
        }

        var store = Data()
        for field in preservedOtherTopFields {
            switch field.wireType {
            case 0:
                SteamProtobufCodec.appendTag(field: field.field, wireType: 0, to: &store)
                SteamProtobufCodec.appendVarint(field.varint, to: &store)
            case 1:
                SteamProtobufCodec.appendFixed64(field: field.field, value: field.fixed64, to: &store)
            case 2:
                SteamProtobufCodec.appendBytes(field: field.field, value: field.bytes, to: &store)
            case 5:
                SteamProtobufCodec.appendTag(field: field.field, wireType: 5, to: &store)
                var le32 = UInt32(truncatingIfNeeded: field.varint).littleEndian
                withUnsafeBytes(of: &le32) { ptr in
                    store.append(contentsOf: ptr)
                }
            default:
                break
            }
        }

        for item in preservedOtherTokens {
            SteamProtobufCodec.appendBytes(field: 4, value: item.bytes, to: &store)
        }

        func appendLoginToken(key: String, token: String) {
            var entry = Data()
            SteamProtobufCodec.appendString(field: 1, value: key, to: &entry)
            SteamProtobufCodec.appendString(field: 2, value: token, to: &entry)
            SteamProtobufCodec.appendBytes(field: 4, value: entry, to: &store)
        }

        appendLoginToken(key: cleanName, token: cleanToken)
        let lowerName = cleanName.lowercased()
        if lowerName != cleanName {
            appendLoginToken(key: lowerName, token: cleanToken)
        }

        guard let deflated = SteamCompressionHelper.deflateRaw(store) else {
            return nil
        }
        return (deflated, true)
    }

    /// Replicates .NET's `IsolatedStorageFile.GetUserStoreForAssembly()` identity
    /// directory naming (`Url.<base32(sha1(uppercase("file://" + path)))>`).
    static func identityDirectoryName(forExecutablePath path: String) -> String {
        let name = "file://" + path
        let upper = name.uppercased()
        let utf8 = Data(upper.utf8)

        var lengthPrefix = [UInt8]()
        var length = utf8.count
        while length >= 0x80 {
            lengthPrefix.append(UInt8(length & 0x7F) | 0x80)
            length >>= 7
        }
        lengthPrefix.append(UInt8(length))

        let digest = Data(Insecure.SHA1.hash(data: Data(lengthPrefix) + utf8))
        return "Url." + base32SuitableForDirectoryName(digest)
    }

    /// Returns the account.config locations that were written or already up-to-date.
    @discardableResult
    static func persistLoginToken(
        accountName: String,
        refreshToken: String,
        executablePaths: [String],
        expectedSteamID: UInt64? = nil,
        overwriteExistingToken: Bool = true
    ) -> [URL] {
        guard !accountName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !refreshToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }
        let fm = FileManager.default
        let storageRoot = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/IsolatedStorage", isDirectory: true)
        var rootPairs = allRootPairs(under: storageRoot)
        if rootPairs.isEmpty, let created = createRootPair(under: storageRoot) {
            rootPairs = [created]
        }

        var expandedExePaths: [String] = []
        var seenExePaths: Set<String> = []
        for rawPath in executablePaths where !rawPath.isEmpty {
            if seenExePaths.insert(rawPath).inserted {
                expandedExePaths.append(rawPath)
            }
            let resolvedPath = URL(fileURLWithPath: rawPath).resolvingSymlinksInPath().path
            if !resolvedPath.isEmpty && seenExePaths.insert(resolvedPath).inserted {
                expandedExePaths.append(resolvedPath)
            }
        }

        var targetURLs: [URL] = []
        var seenTargetPaths: Set<String> = []
        func appendTarget(_ url: URL) {
            let stdPath = url.standardizedFileURL.path
            if seenTargetPaths.insert(stdPath).inserted {
                targetURLs.append(url)
            }
        }

        for pair in rootPairs {
            for path in expandedExePaths {
                let identity = identityDirectoryName(forExecutablePath: path)
                let fileURL = pair
                    .appendingPathComponent(identity, isDirectory: true)
                    .appendingPathComponent(assemFilesName, isDirectory: true)
                    .appendingPathComponent(accountConfigName)
                appendTarget(fileURL)
            }
        }
        for existingConfig in SteamAccountStoreParser.findAllAccountConfigFiles() {
            appendTarget(existingConfig)
        }

        var synced: [URL] = []
        for fileURL in targetURLs {
            let fileExists = fm.fileExists(atPath: fileURL.path)
            let existingData = fileExists ? (try? Data(contentsOf: fileURL)) : nil
            guard let merged = mergeAccountConfigData(
                existingData: existingData,
                accountName: accountName,
                refreshToken: refreshToken,
                expectedSteamID: expectedSteamID,
                overwriteExistingToken: overwriteExistingToken
            ) else {
                continue
            }
            if !fileExists || merged.didChange {
                do {
                    try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try merged.data.write(to: fileURL, options: .atomic)
                    try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
                    synced.append(fileURL)
                } catch {
                    continue
                }
            } else {
                synced.append(fileURL)
            }
        }
        return synced
    }

    private static func allRootPairs(under storageRoot: URL) -> [URL] {
        let fm = FileManager.default
        guard let firstLevel = try? fm.contentsOfDirectory(
            at: storageRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var withUrl: [URL] = []
        var others: [URL] = []
        for first in firstLevel where first.lastPathComponent.count == 12 {
            guard let secondLevel = try? fm.contentsOfDirectory(
                at: first,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for second in secondLevel where second.lastPathComponent.count == 12 {
                if let children = try? fm.contentsOfDirectory(atPath: second.path),
                   children.contains(where: { $0.hasPrefix("Url.") }) {
                    withUrl.append(second)
                } else {
                    others.append(second)
                }
            }
        }
        return withUrl + others
    }

    private static func createRootPair(under storageRoot: URL) -> URL? {
        let fm = FileManager.default
        func randomDirectoryName() -> String {
            let alphabet = Array("abcdefghijklmnopqrstuvwxyz012345")
            let first = String((0..<8).map { _ in alphabet[Int.random(in: 0..<alphabet.count)] })
            let last = String((0..<4).map { _ in alphabet[Int.random(in: 0..<alphabet.count)] })
            return first + "." + last
        }
        let pair = storageRoot
            .appendingPathComponent(randomDirectoryName(), isDirectory: true)
            .appendingPathComponent(randomDirectoryName(), isDirectory: true)
        do {
            try fm.createDirectory(at: pair, withIntermediateDirectories: true)
            return pair
        } catch {
            return nil
        }
    }

    private static func base32SuitableForDirectoryName(_ digest: Data) -> String {
        let base32Chars = Array("abcdefghijklmnopqrstuvwxyz012345")
        let bytes = [UInt8](digest)
        var result = ""
        result.reserveCapacity(bytes.count * 8 / 5)
        var index = 0
        while index < bytes.count {
            let b0 = index < bytes.count ? bytes[index] : 0; index += 1
            let b1 = index < bytes.count ? bytes[index] : 0; index += 1
            let b2 = index < bytes.count ? bytes[index] : 0; index += 1
            let b3 = index < bytes.count ? bytes[index] : 0; index += 1
            let b4 = index < bytes.count ? bytes[index] : 0; index += 1

            result.append(base32Chars[Int(b0 & 0x1F)])
            result.append(base32Chars[Int(b1 & 0x1F)])
            result.append(base32Chars[Int(b2 & 0x1F)])
            result.append(base32Chars[Int(b3 & 0x1F)])
            result.append(base32Chars[Int(b4 & 0x1F)])
            result.append(base32Chars[Int(((b0 & 0xE0) >> 5) | ((b3 & 0x60) >> 2))])
            result.append(base32Chars[Int(((b1 & 0xE0) >> 5) | ((b4 & 0x60) >> 2))])

            var b2High = b2 >> 5
            if (b3 & 0x80) != 0 { b2High |= 0x08 }
            if (b4 & 0x80) != 0 { b2High |= 0x10 }
            result.append(base32Chars[Int(b2High)])
        }
        return result
    }
}

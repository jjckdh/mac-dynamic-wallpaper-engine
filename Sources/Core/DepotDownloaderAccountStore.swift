import CryptoKit
import Foundation

/// Writes the freshly obtained Steam refresh token into DepotDownloader's own
/// `account.config` so the existing `-username <name> -remember-password` download
/// flow keeps working without another QR scan.
enum DepotDownloaderAccountStore {
    private static let assemFilesName = "AssemFiles"
    private static let accountConfigName = "account.config"

    static func accountConfigData(accountName: String, refreshToken: String) -> Data? {
        var entry = Data()
        SteamProtobufCodec.appendString(field: 1, value: accountName, to: &entry)
        SteamProtobufCodec.appendString(field: 2, value: refreshToken, to: &entry)
        var store = Data()
        SteamProtobufCodec.appendBytes(field: 4, value: entry, to: &store)
        return SteamCompressionHelper.deflateRaw(store)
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

    /// Returns the account.config locations that were written.
    @discardableResult
    static func persistLoginToken(
        accountName: String,
        refreshToken: String,
        executablePaths: [String]
    ) -> [URL] {
        guard !accountName.isEmpty, !refreshToken.isEmpty,
              let data = accountConfigData(accountName: accountName, refreshToken: refreshToken) else {
            return []
        }
        let fm = FileManager.default
        let storageRoot = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/IsolatedStorage", isDirectory: true)
        let rootPair = existingRootPair(under: storageRoot)
            ?? createRootPair(under: storageRoot)
        guard let rootPair else { return [] }

        var written: [URL] = []
        for path in executablePaths where !path.isEmpty {
            let identity = identityDirectoryName(forExecutablePath: path)
            let assemFiles = rootPair
                .appendingPathComponent(identity, isDirectory: true)
                .appendingPathComponent(assemFilesName, isDirectory: true)
            do {
                try fm.createDirectory(at: assemFiles, withIntermediateDirectories: true)
                let fileURL = assemFiles.appendingPathComponent(accountConfigName)
                try data.write(to: fileURL, options: .atomic)
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
                written.append(fileURL)
            } catch {
                continue
            }
        }
        return written
    }

    private static func existingRootPair(under storageRoot: URL) -> URL? {
        let fm = FileManager.default
        guard let firstLevel = try? fm.contentsOfDirectory(
            at: storageRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        var fallback: URL?
        for first in firstLevel where first.lastPathComponent.count == 12 {
            guard let secondLevel = try? fm.contentsOfDirectory(
                at: first,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for second in secondLevel where second.lastPathComponent.count == 12 {
                if fallback == nil { fallback = second }
                if let children = try? fm.contentsOfDirectory(atPath: second.path),
                   children.contains(where: { $0.hasPrefix("Url.") }) {
                    return second
                }
            }
        }
        return fallback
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

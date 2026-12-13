import Foundation
import CryptoKit
import CommonCrypto

struct EncryptionHelper {
    private static let v2Prefix = "MACSSH_ENC:v2:"
    private static let legacyPrefix = "MACSSH_ENC:"
    /// OWASP-recommended PBKDF2-HMAC-SHA256 iteration count.
    private static let pbkdf2Rounds: UInt32 = 600_000
    private static let saltLength = 16

    /// PBKDF2-HMAC-SHA256 with a per-message random salt (v2).
    private static func deriveKeyPBKDF2(password: String, salt: Data) throws -> SymmetricKey {
        let passwordData = Data(password.utf8)
        var derivedKey = Data(repeating: 0, count: 32)
        let status = derivedKey.withUnsafeMutableBytes { derivedPtr -> Int32 in
            salt.withUnsafeBytes { saltPtr -> Int32 in
                passwordData.withUnsafeBytes { pwdPtr -> Int32 in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        pwdPtr.baseAddress?.assumingMemoryBound(to: Int8.self),
                        passwordData.count,
                        saltPtr.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        pbkdf2Rounds,
                        derivedPtr.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        32
                    )
                }
            }
        }
        guard status == kCCSuccess else {
            throw NSError(domain: "MacSSH", code: Int(status), userInfo: [NSLocalizedDescriptionKey: String(localized: "Key derivation failed (status \(status))")])
        }
        return SymmetricKey(data: derivedKey)
    }

    /// Legacy key derivation (single SHA-256 round, static salt) — kept only
    /// so that previously-synced payloads can still be decrypted.
    private static func deriveKeyLegacy(password: String, salt: String) -> SymmetricKey {
        let passwordData = password.data(using: .utf8) ?? Data()
        let saltData = salt.data(using: .utf8) ?? Data()
        var hasher = SHA256()
        hasher.update(data: passwordData)
        hasher.update(data: saltData)
        let digest = hasher.finalize()
        return SymmetricKey(data: Data(digest))
    }

    static func encrypt(text: String, password: String) throws -> String {
        var salt = Data(count: saltLength)
        let rc = salt.withUnsafeMutableBytes { buf in
            SecRandomCopyBytes(kSecRandomDefault, saltLength, buf.baseAddress!)
        }
        guard rc == errSecSuccess else {
            throw NSError(domain: "MacSSH", code: -2, userInfo: [NSLocalizedDescriptionKey: String(localized: "Failed to generate random salt")])
        }
        let key = try deriveKeyPBKDF2(password: password, salt: salt)
        let sealedBox = try AES.GCM.seal(Data(text.utf8), using: key)
        guard let combined = sealedBox.combined else {
            throw NSError(domain: "MacSSH", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Encryption failed")])
        }
        var payload = salt
        payload.append(combined)
        return v2Prefix + payload.base64EncodedString()
    }

    static func encryptAsync(text: String, password: String) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            try encrypt(text: text, password: password)
        }.value
    }

    static func decryptAsync(encryptedText: String, password: String) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            try decrypt(encryptedText: encryptedText, password: password)
        }.value
    }

    static func decrypt(encryptedText: String, password: String, allowLegacyV1: Bool = false) throws -> String {
        let trimmedText = encryptedText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedText.hasPrefix(v2Prefix) {
            guard let payload = Data(base64Encoded: String(trimmedText.dropFirst(v2Prefix.count))),
                  payload.count > saltLength else {
                throw NSError(domain: "MacSSH", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Invalid base64 payload")])
            }
            let salt = payload.prefix(saltLength)
            let combined = payload.dropFirst(saltLength)
            let key = try deriveKeyPBKDF2(password: password, salt: salt)
            let sealedBox = try AES.GCM.SealedBox(combined: combined)
            let decryptedData = try AES.GCM.open(sealedBox, using: key)
            guard let decryptedString = String(data: decryptedData, encoding: .utf8) else {
                throw NSError(domain: "MacSSH", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Invalid utf8 decrypted data")])
            }
            return decryptedString
        }

        guard trimmedText.hasPrefix(legacyPrefix) else {
            throw NSError(domain: "MacSSH", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Not encrypted or invalid prefix")])
        }
        guard allowLegacyV1 else {
            throw NSError(domain: "MacSSH", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Legacy v1 encrypted sync format is disabled. Re-upload encrypted data using a current client.")])
        }
        // Legacy payload (single SHA-256 round, static salt).
        let base64Part = String(trimmedText.dropFirst(legacyPrefix.count))
        guard let combinedData = Data(base64Encoded: base64Part) else {
            throw NSError(domain: "MacSSH", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Invalid base64 payload")])
        }
        let key = deriveKeyLegacy(password: password, salt: "MacSSHSyncSalt")
        let sealedBox = try AES.GCM.SealedBox(combined: combinedData)
        let decryptedData = try AES.GCM.open(sealedBox, using: key)
        guard let decryptedString = String(data: decryptedData, encoding: .utf8) else {
            throw NSError(domain: "MacSSH", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Invalid utf8 decrypted data")])
        }
        return decryptedString
    }
}

struct SyncPayloadDecoder {
    static func decode(
        _ data: Data,
        requireEncrypted: Bool,
        masterPassword: String
    ) async throws -> Data {
        if let contentString = String(data: data, encoding: .utf8), contentString.hasPrefix("MACSSH_ENC:") {
            guard !masterPassword.isEmpty else {
                throw NSError(
                    domain: "MacSSH",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: String(localized: "Data is encrypted. Please provide your master password.")]
                )
            }
            let decryptedString = try await EncryptionHelper.decryptAsync(
                encryptedText: contentString,
                password: masterPassword
            )
            guard let decryptedData = decryptedString.data(using: .utf8) else {
                throw NSError(
                    domain: "MacSSH",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: String(localized: "Failed to convert decrypted text to data")]
                )
            }
            return decryptedData
        }
        if requireEncrypted {
            throw NSError(
                domain: "MacSSH",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "Remote sync data is unencrypted while 'Encrypt Sync Data' is enabled.")]
            )
        }
        return data
    }
}

struct GistSyncResponse: Codable {
    let id: String
    let html_url: String?
    let files: [String: GistFile]
}

struct GistFile: Codable {
    let filename: String?
    let type: String?
    let language: String?
    let raw_url: String?
    let size: Int?
    let truncated: Bool?
    let content: String?
}

private let ephemeralSyncSession: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
    config.urlCache = nil
    config.httpCookieStorage = nil
    config.httpShouldSetCookies = false
    config.timeoutIntervalForRequest = 30
    config.timeoutIntervalForResource = 60
    return URLSession(configuration: config)
}()

enum GistSyncService {
    static func isValidGistID(_ gistId: String) -> Bool {
        guard !gistId.isEmpty, gistId.count <= 128 else { return false }
        return gistId.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-"
        }
    }

    static func upload(token: String, gistId: String?, connections: [SSHConnection], password: String? = nil) async throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        let data = try encoder.encode(connections)
        var contentString = String(data: data, encoding: .utf8) ?? ""
        if contentString.isEmpty {
            throw NSError(domain: "MacSSH", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Failed to convert connections data to string")])
        }
        if let password, !password.isEmpty {
            contentString = try await EncryptionHelper.encryptAsync(text: contentString, password: password)
        }

        let urlString: String
        let method: String
        if let rawId = gistId?.trimmingCharacters(in: .whitespacesAndNewlines), !rawId.isEmpty {
            guard isValidGistID(rawId) else {
                throw NSError(domain: "MacSSH", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Invalid Gist ID format")])
            }
            urlString = "https://api.github.com/gists/\(rawId)"
            method = "PATCH"
        } else {
            urlString = "https://api.github.com/gists"
            method = "POST"
        }

        guard let url = URL(string: urlString) else {
            throw NSError(domain: "MacSSH", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Invalid Gist URL")])
        }

        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(trimmedToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("MacSSH-App", forHTTPHeaderField: "User-Agent")

        var bodyJSON: [String: Any] = [
            "description": "MacSSH Server Configurations Sync",
            "files": [
                "connections.json": [
                    "content": contentString
                ]
            ]
        ]
        
        if gistId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
            bodyJSON["public"] = false
        }

        request.httpBody = try JSONSerialization.data(withJSONObject: bodyJSON, options: [])

        let (resData, response) = try await ephemeralSyncSession.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
            let responseString = String(data: resData, encoding: .utf8) ?? "No detail"
            throw NSError(domain: "MacSSH", code: statusCode, userInfo: [NSLocalizedDescriptionKey: "GitHub Gist API error (status \(statusCode)): \(responseString)"])
        }

        let decoder = JSONDecoder()
        let gistResponse = try decoder.decode(GistSyncResponse.self, from: resData)
        return gistResponse.id
    }

    static func download(token: String, gistId: String) async throws -> Data {
        let trimmed = gistId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidGistID(trimmed) else {
            throw NSError(domain: "MacSSH", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Invalid Gist ID format")])
        }
        guard let url = URL(string: "https://api.github.com/gists/\(trimmed)") else {
            throw NSError(domain: "MacSSH", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Invalid Gist URL")])
        }

        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(trimmedToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("MacSSH-App", forHTTPHeaderField: "User-Agent")

        let (resData, response) = try await ephemeralSyncSession.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw NSError(domain: "MacSSH", code: statusCode, userInfo: [NSLocalizedDescriptionKey: "GitHub Gist API error (status \(statusCode))"])
        }

        let gistResponse = try JSONDecoder().decode(GistSyncResponse.self, from: resData)
        guard let file = gistResponse.files["connections.json"] else {
            throw NSError(domain: "MacSSH", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "connections.json file not found in Gist")])
        }

        if file.truncated == true {
            guard let rawURLString = file.raw_url,
                  let rawURL = URL(string: rawURLString),
                  rawURL.scheme?.lowercased() == "https",
                  let host = rawURL.host?.lowercased(),
                  (host == "gist.githubusercontent.com" || host == "raw.githubusercontent.com") else {
                throw NSError(domain: "MacSSH", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Gist content is truncated and missing a valid raw download URL")])
            }
            var rawReq = URLRequest(url: rawURL)
            rawReq.httpMethod = "GET"
            rawReq.setValue("MacSSH-App", forHTTPHeaderField: "User-Agent")
            let (rawData, rawResp) = try await ephemeralSyncSession.data(for: rawReq)
            guard let rawHTTP = rawResp as? HTTPURLResponse, (200...299).contains(rawHTTP.statusCode) else {
                let code = (rawResp as? HTTPURLResponse)?.statusCode ?? -1
                throw NSError(domain: "MacSSH", code: code, userInfo: [NSLocalizedDescriptionKey: "GitHub Gist raw download failed (status \(code))"])
            }
            return rawData
        }

        guard let content = file.content,
              let contentData = content.data(using: .utf8) else {
            throw NSError(domain: "MacSSH", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "connections.json file not found in Gist")])
        }

        return contentData
    }
}

enum DropboxSyncService {
    static func upload(token: String, connections: [SSHConnection], password: String? = nil) async throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        let data = try encoder.encode(connections)
        var uploadData = data
        if let password, !password.isEmpty {
            guard let contentString = String(data: data, encoding: .utf8) else {
                throw NSError(domain: "MacSSH", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Failed to convert connections data to string")])
            }
            let encryptedString = try await EncryptionHelper.encryptAsync(text: contentString, password: password)
            guard let encryptedData = encryptedString.data(using: .utf8) else {
                throw NSError(domain: "MacSSH", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Failed to convert encrypted data to Data")])
            }
            uploadData = encryptedData
        }

        guard let url = URL(string: "https://content.dropboxapi.com/2/files/upload") else {
            throw NSError(domain: "MacSSH", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Invalid Dropbox URL")])
        }

        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(trimmedToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        
        let apiArg: [String: Any] = [
            "path": "/connections.json",
            "mode": "overwrite",
            "autorename": false,
            "mute": true,
            "strict_conflict": false
        ]
        let apiArgData = try JSONSerialization.data(withJSONObject: apiArg, options: [])
        guard let apiArgString = String(data: apiArgData, encoding: .utf8) else {
            throw NSError(domain: "MacSSH", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Failed to construct Dropbox-API-Arg")])
        }
        request.setValue(apiArgString, forHTTPHeaderField: "Dropbox-API-Arg")
        request.httpBody = uploadData

        let (resData, response) = try await ephemeralSyncSession.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
            let responseString = String(data: resData, encoding: .utf8) ?? "No detail"
            throw NSError(domain: "MacSSH", code: statusCode, userInfo: [NSLocalizedDescriptionKey: "Dropbox API error (status \(statusCode)): \(responseString)"])
        }
    }

    static func download(token: String) async throws -> Data {
        guard let url = URL(string: "https://content.dropboxapi.com/2/files/download") else {
            throw NSError(domain: "MacSSH", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Invalid Dropbox URL")])
        }

        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(trimmedToken)", forHTTPHeaderField: "Authorization")
        
        let apiArg: [String: Any] = [
            "path": "/connections.json"
        ]
        let apiArgData = try JSONSerialization.data(withJSONObject: apiArg, options: [])
        guard let apiArgString = String(data: apiArgData, encoding: .utf8) else {
            throw NSError(domain: "MacSSH", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Failed to construct Dropbox-API-Arg")])
        }
        request.setValue(apiArgString, forHTTPHeaderField: "Dropbox-API-Arg")

        let (resData, response) = try await ephemeralSyncSession.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
            let responseString = String(data: resData, encoding: .utf8) ?? "No detail"
            throw NSError(domain: "MacSSH", code: statusCode, userInfo: [NSLocalizedDescriptionKey: "Dropbox API error (status \(statusCode)): \(responseString)"])
        }

        return resData
    }
}

import Darwin
import Foundation
import Security

struct PendingChange: Codable, Equatable, Sendable {
    let id: UUID
    let host: String
    let accountID: UUID
    let username: String
    let replacement: String
    var siteConfirmed: Bool

    var reference: ChangeReference {
        ChangeReference(id: id, host: host, username: username, siteConfirmed: siteConfirmed)
    }
}

struct ChangeReference: Sendable {
    let id: UUID
    let host: String
    let username: String
    let siteConfirmed: Bool
}

actor RotationStore {
    enum Failure: Error {
        case unavailable
    }

    private var lockDescriptor: Int32 = -1

    deinit {
        if lockDescriptor >= 0 { Darwin.close(lockDescriptor) }
    }

    func acquire() throws {
        guard lockDescriptor < 0 else { return }
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil,
            create: true)
        let directory = support.appendingPathComponent("Password Repair", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let lockPath = directory.appendingPathComponent("change.lock").path
        let descriptor = Darwin.open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw Failure.unavailable }
        guard Darwin.lockf(descriptor, F_TLOCK, 0) == 0 else {
            Darwin.close(descriptor)
            throw Failure.unavailable
        }
        lockDescriptor = descriptor
    }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.passwordrepair.app.recovery",
            kSecAttrAccount as String: "pending-change",
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrSynchronizable as String: false,
        ]
    }

    func load() throws -> PendingChange? {
        guard lockDescriptor >= 0 else { throw Failure.unavailable }
        var lookup = query
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &value)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess, let data = value as? Data else {
            throw Failure.unavailable
        }
        return try JSONDecoder().decode(PendingChange.self, from: data)
    }

    func load(id: UUID) throws -> PendingChange {
        guard let change = try load(), change.id == id else {
            throw Failure.unavailable
        }
        return change
    }

    func stage(_ change: PendingChange) throws {
        guard lockDescriptor >= 0 else { throw Failure.unavailable }
        var item = query
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        item[kSecAttrGeneric as String] = Data(change.id.uuidString.utf8)
        item[kSecValueData as String] = try JSONEncoder().encode(change)
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess,
            try load(id: change.id) == change
        else {
            throw Failure.unavailable
        }
    }

    func confirmSite(id: UUID) throws -> ChangeReference {
        var change = try load(id: id)
        change.siteConfirmed = true
        let update = [kSecValueData as String: try JSONEncoder().encode(change)]
        guard SecItemUpdate(exactQuery(id) as CFDictionary, update as CFDictionary) == errSecSuccess
        else {
            throw Failure.unavailable
        }
        return try load(id: id).reference
    }

    func remove(id: UUID) throws {
        guard lockDescriptor >= 0,
            SecItemDelete(exactQuery(id) as CFDictionary) == errSecSuccess
        else {
            throw Failure.unavailable
        }
    }

    private func exactQuery(_ id: UUID) -> [String: Any] {
        var lookup = query
        lookup[kSecAttrGeneric as String] = Data(id.uuidString.utf8)
        return lookup
    }
}

func generateReplacement() throws -> String {
    let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789".utf8)
    let limit = 256 - (256 % alphabet.count)
    let length = 24
    var result: [UInt8] = []
    var bytes = [UInt8](repeating: 0, count: 32)
    while result.count < length {
        let status = bytes.withUnsafeMutableBytes { buffer in
            guard let address = buffer.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, buffer.count, address)
        }
        guard status == errSecSuccess else { throw RotationStore.Failure.unavailable }
        for byte in bytes where Int(byte) < limit {
            result.append(alphabet[Int(byte) % alphabet.count])
            if result.count == length { break }
        }
    }
    return String(decoding: result, as: UTF8.self)
}

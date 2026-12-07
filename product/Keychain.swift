// SPDX-License-Identifier: GPL-2.0-or-later
// The SMC key (OSK) Mac OS X checks at boot. It is Apple's and is never shipped: the user enters it once and it
// stays in the login Keychain. It goes only into QEMU's isa-applesmc argument, never into a file or a log.
import Foundation
import Security

enum OSKStore {
    private static let service = "VMqemu3d SMC key"
    private static let account = "osk"

    /// 64 printable ASCII characters, as Apple's SMC holds it (two 32-byte keys, OSK0 and OSK1).
    static func isValid(_ s: String) -> Bool {
        s.count == 64 && s.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value < 0x7f }
    }

    static func load() -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data,
              let s = String(data: d, encoding: .utf8), isValid(s) else { return nil }
        return s
    }

    static func save(_ key: String) throws {
        guard isValid(key) else { throw EngineError.failed("The SMC key must be 64 characters.") }
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(key.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        let st = SecItemAdd(add as CFDictionary, nil)
        guard st == errSecSuccess else { throw EngineError.failed("Keychain refused the key (\(st)).") }
    }

    static func remove() {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
    }

    /// A key file: the 64 characters, optionally followed by a newline.
    static func read(file: URL) throws -> String {
        let s = try String(contentsOf: file, encoding: .ascii).trimmingCharacters(in: .newlines)
        guard isValid(s) else { throw EngineError.failed("\(file.lastPathComponent) does not hold a 64-character key.") }
        return s
    }
}

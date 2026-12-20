import BrowserRemote
import Foundation
import Observation
import Security

/// Address and login for Browser Remote. The password is only kept in the keychain, and only if the user wants that.
@MainActor
@Observable
final class NetworkSettings {
    var address: String { didSet { defaults.set(address, forKey: "networkAddress") } }
    var user: String { didSet { defaults.set(user, forKey: "networkUser") } }
    var remembersPassword: Bool {
        didSet {
            defaults.set(remembersPassword, forKey: "networkRemembersPassword")
            if !remembersPassword { Self.deletePassword() }
        }
    }
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        address = defaults.string(forKey: "networkAddress") ?? ""
        user = defaults.string(forKey: "networkUser") ?? ""
        remembersPassword = defaults.bool(forKey: "networkRemembersPassword")
    }

    private static let item: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "R5C Remote", kSecAttrAccount: "Browser Remote"]

    /// Asks the keychain, which may show a question of macOS. `nil` if nothing is stored.
    func storedPassword() -> String? {
        guard remembersPassword else { return nil }
        var result: CFTypeRef?
        guard SecItemCopyMatching(Self.item.merging([kSecReturnData: true]) { $1 } as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func store(password: String) {
        Self.deletePassword()
        guard remembersPassword else { return }
        SecItemAdd(Self.item.merging([kSecValueData: Data(password.utf8)]) { $1 } as CFDictionary, nil)
    }

    private static func deletePassword() { SecItemDelete(item as CFDictionary) }
}

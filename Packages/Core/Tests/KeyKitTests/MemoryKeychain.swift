import Foundation
import KeyKit
import Security

final class MemoryKeychain: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    var failure: OSStatus?

    var count: Int { lock.withLock { items.count } }

    var keychain: Keychain {
        Keychain(
            add: { [self] query in
                lock.withLock {
                    if let failure { return failure }
                    let key = Self.key(query)
                    guard items[key] == nil else { return errSecDuplicateItem }
                    items[key] = query[kSecValueData as String] as? Data
                    return errSecSuccess
                }
            },
            copy: { [self] query in
                lock.withLock {
                    if let failure { return (failure, nil) }
                    guard let data = items[Self.key(query)] else { return (errSecItemNotFound, nil) }
                    return (errSecSuccess, query[kSecReturnData as String] as? Bool == true ? data as CFData : nil)
                }
            },
            delete: { [self] query in
                lock.withLock {
                    if let failure { return failure }
                    return items.removeValue(forKey: Self.key(query)) == nil ? errSecItemNotFound : errSecSuccess
                }
            })
    }

    private static func key(_ query: [String: Any]) -> String {
        let service = query[kSecAttrService as String] as? String ?? ""
        let account = query[kSecAttrAccount as String] as? String ?? ""
        return "\(service)\n\(account)"
    }
}

import Foundation
import Security

public struct Keychain: Sendable {
    public var add: @Sendable ([String: Any]) -> OSStatus
    public var copy: @Sendable ([String: Any]) -> (OSStatus, CFTypeRef?)
    public var delete: @Sendable ([String: Any]) -> OSStatus

    public init(
        add: @escaping @Sendable ([String: Any]) -> OSStatus,
        copy: @escaping @Sendable ([String: Any]) -> (OSStatus, CFTypeRef?),
        delete: @escaping @Sendable ([String: Any]) -> OSStatus
    ) {
        self.add = add
        self.copy = copy
        self.delete = delete
    }

    public static let system = Keychain(
        add: { SecItemAdd($0 as CFDictionary, nil) },
        copy: { query in
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            return (status, result)
        },
        delete: { SecItemDelete($0 as CFDictionary) })
}

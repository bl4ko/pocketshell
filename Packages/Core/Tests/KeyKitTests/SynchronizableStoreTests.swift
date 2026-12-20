import Foundation
import Testing

@testable import KeyKit

@Test func synchronizableStoreRequiresSignedApp() throws {
    let account = "unsigned-test"
    let data = Data("pocketshell".utf8)
    #if os(iOS) && !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
        try SynchronizableStore.set(data, account: account)
        do {
            let stored = try SynchronizableStore.get(account: account)
            #expect(stored == data)
        } catch {
            try SynchronizableStore.delete(account: account)
            throw error
        }
        try SynchronizableStore.delete(account: account)
        #expect(try SynchronizableStore.get(account: account) == nil)
    #else
        #expect(throws: SynchronizableStore.StoreError.self) {
            try SynchronizableStore.set(data, account: account)
        }
    #endif
}

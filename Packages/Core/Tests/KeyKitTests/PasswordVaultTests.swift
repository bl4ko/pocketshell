import Foundation
import Security
import Testing

@testable import KeyKit

@Test func setGetRoundtrip() {
    let keychain = MemoryKeychain().keychain
    PasswordVault.set("s3cret", account: "a", keychain: keychain)
    #expect(PasswordVault.get(account: "a", keychain: keychain) == "s3cret")
    #expect(PasswordVault.get(account: "b", keychain: keychain) == nil)
}

@Test func setOverwritesExistingPassword() {
    let memory = MemoryKeychain()
    PasswordVault.set("first", account: "a", keychain: memory.keychain)
    PasswordVault.set("second", account: "a", keychain: memory.keychain)
    #expect(PasswordVault.get(account: "a", keychain: memory.keychain) == "second")
    #expect(memory.count == 1)
}

@Test func getMissingAccountReturnsNil() {
    #expect(PasswordVault.get(account: "missing", keychain: MemoryKeychain().keychain) == nil)
}

@Test func deleteRemovesPassword() {
    let memory = MemoryKeychain()
    PasswordVault.set("gone", account: "a", keychain: memory.keychain)
    #expect(memory.count == 1)
    PasswordVault.delete(account: "a", keychain: memory.keychain)
    #expect(PasswordVault.get(account: "a", keychain: memory.keychain) == nil)
    #expect(memory.count == 0)
}

@Test func aLockedKeychainReadsAsNoPassword() {
    let memory = MemoryKeychain()
    PasswordVault.set("s3cret", account: "a", keychain: memory.keychain)
    memory.failure = errSecInteractionNotAllowed
    #expect(PasswordVault.get(account: "a", keychain: memory.keychain) == nil)
}

@Test func storesKeepToTheirOwnService() throws {
    let memory = MemoryKeychain()
    PasswordVault.set("pw", account: "shared", keychain: memory.keychain)
    let store = DeviceKeyStore(service: "com.bl4ko.pocketshell.tests", keychain: memory.keychain)
    _ = try store.loadOrCreate(tag: "shared", preferEnclave: false)
    #expect(memory.count == 2)
    #expect(PasswordVault.get(account: "shared", keychain: memory.keychain) == "pw")
}

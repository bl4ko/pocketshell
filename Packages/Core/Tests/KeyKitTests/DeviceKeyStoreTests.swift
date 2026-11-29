import Crypto
import Foundation
import Security
import Testing

@testable import KeyKit

@Test func loadOrCreatePersistsSameKeyAcrossCalls() throws {
    let tag = "test-\(UUID().uuidString)"
    let store = DeviceKeyStore(service: "com.bl4ko.pocketshell.tests", keychain: MemoryKeychain().keychain)
    defer { try? store.delete(tag: tag) }

    let first = try store.loadOrCreate(tag: tag, preferEnclave: false)
    let second = try store.loadOrCreate(tag: tag, preferEnclave: false)
    #expect(first.publicKeyRawRepresentation == second.publicKeyRawRepresentation)
}

@Test func softwareKeyKindWhenEnclaveNotPreferred() throws {
    let tag = "test-\(UUID().uuidString)"
    let store = DeviceKeyStore(service: "com.bl4ko.pocketshell.tests", keychain: MemoryKeychain().keychain)
    defer { try? store.delete(tag: tag) }

    let key = try store.loadOrCreate(tag: tag, preferEnclave: false)
    guard case .software = key else {
        Issue.record("expected software key")
        return
    }
}

@Test func deleteRemovesKey() throws {
    let tag = "test-\(UUID().uuidString)"
    let store = DeviceKeyStore(service: "com.bl4ko.pocketshell.tests", keychain: MemoryKeychain().keychain)

    let first = try store.loadOrCreate(tag: tag, preferEnclave: false)
    try store.delete(tag: tag)
    let second = try store.loadOrCreate(tag: tag, preferEnclave: false)
    defer { try? store.delete(tag: tag) }
    #expect(first.publicKeyRawRepresentation != second.publicKeyRawRepresentation)
}

@Test func signProducesValidSignature() throws {
    let tag = "test-\(UUID().uuidString)"
    let store = DeviceKeyStore(service: "com.bl4ko.pocketshell.tests", keychain: MemoryKeychain().keychain)
    defer { try? store.delete(tag: tag) }

    let key = try store.loadOrCreate(tag: tag, preferEnclave: false)
    guard case .software(let privateKey) = key else {
        Issue.record("expected software key")
        return
    }
    let message = Data("hello".utf8)
    let signature = try privateKey.signature(for: message)
    #expect(privateKey.publicKey.isValidSignature(signature, for: message))
}

@Test func deleteLeavesNoItemAndAMissingKeyIsNotAnError() throws {
    let memory = MemoryKeychain()
    let store = DeviceKeyStore(service: "com.bl4ko.pocketshell.tests", keychain: memory.keychain)
    _ = try store.loadOrCreate(tag: "a", preferEnclave: false)
    #expect(memory.count == 1)
    try store.delete(tag: "a")
    #expect(memory.count == 0)
    try store.delete(tag: "a")
    #expect(try store.load(tag: "a") == nil)
}

@Test func keychainFailuresSurfaceTheirStatus() {
    let memory = MemoryKeychain()
    memory.failure = errSecInteractionNotAllowed
    let store = DeviceKeyStore(service: "com.bl4ko.pocketshell.tests", keychain: memory.keychain)
    #expect {
        try store.loadOrCreate(tag: "a", preferEnclave: false)
    } throws: { error in
        guard case DeviceKeyStore.StoreError.keychain(let status) = error else { return false }
        return status == errSecInteractionNotAllowed
    }
    #expect(throws: DeviceKeyStore.StoreError.self) { try store.delete(tag: "a") }
}

@Test func portablePrivateKeyRoundtrip() throws {
    let original = DeviceKeyMaterial.ed25519(Curve25519.Signing.PrivateKey())
    let restored = try #require(PortablePrivateKey(original)).keyMaterial()
    #expect(restored.publicKeyRawRepresentation == original.publicKeyRawRepresentation)
}

@Test func portableP256PrivateKeyRoundtrip() throws {
    let original = DeviceKeyMaterial.software(P256.Signing.PrivateKey())
    let restored = try #require(PortablePrivateKey(original)).keyMaterial()
    #expect(restored.publicKeyRawRepresentation == original.publicKeyRawRepresentation)
}

@Test func sharedKeyPreferenceIsStableAcrossMergeOrder() throws {
    let first = try #require(PortablePrivateKey(.software(P256.Signing.PrivateKey())))
    let second = try #require(PortablePrivateKey(.software(P256.Signing.PrivateKey())))
    let preferred = try #require(PortablePrivateKey.stablePreferred(first, second))
    let reversed = try #require(PortablePrivateKey.stablePreferred(second, first))

    #expect(try preferred.keyMaterial().publicKeyRawRepresentation == reversed.keyMaterial().publicKeyRawRepresentation)
}

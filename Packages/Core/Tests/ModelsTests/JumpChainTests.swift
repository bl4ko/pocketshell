import Foundation
import Models
import Testing

private func host(_ name: String, proxyJump: UUID? = nil) -> HostConfig {
    HostConfig(name: name, hostname: "\(name).test", username: "apollo", keyTag: "device", proxyJump: proxyJump)
}

@Test func jumpChainIsEmptyWithoutProxy() throws {
    let target = host("target")
    #expect(try HostConfig.jumpChain(to: target, in: [target]).isEmpty)
}

@Test func jumpChainListsBastionsOutermostFirst() throws {
    let outer = host("outer")
    let inner = host("inner", proxyJump: outer.id)
    let target = host("target", proxyJump: inner.id)
    let chain = try HostConfig.jumpChain(to: target, in: [outer, inner, target])
    #expect(chain.map(\.name) == ["outer", "inner"])
}

@Test func jumpChainThrowsOnCycle() {
    var first = host("first")
    var second = host("second")
    first.proxyJump = second.id
    second.proxyJump = first.id
    #expect(throws: JumpChainError.cyclicProxyJump(first.id)) {
        _ = try HostConfig.jumpChain(to: first, in: [first, second])
    }
}

@Test func jumpChainThrowsWhenBastionMissing() {
    let missingID = UUID()
    let target = host("target", proxyJump: missingID)
    #expect(throws: JumpChainError.missingBastion(missingID)) {
        _ = try HostConfig.jumpChain(to: target, in: [target])
    }
}

@Test func hostWithoutProxyJumpDecodesFromOlderConfig() throws {
    let json = """
        {"id":"\(UUID().uuidString)","name":"mini","hostname":"a.test","port":22,"username":"apollo","keyTag":"device"}
        """
    let decoded = try JSONDecoder().decode(HostConfig.self, from: Data(json.utf8))
    #expect(decoded.proxyJump == nil)
}

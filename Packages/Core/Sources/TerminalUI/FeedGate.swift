import Foundation

public struct FeedGate {
    public private(set) var isLive = true
    public let maxBufferedBytes: Int
    private var pending = Data()

    public init(maxBufferedBytes: Int = 256 * 1024) {
        self.maxBufferedBytes = maxBufferedBytes
    }

    public mutating func ingest(_ data: Data) -> Data? {
        if isLive { return data }
        pending.append(data)
        if pending.count >= maxBufferedBytes {
            return drain()
        }
        return nil
    }

    public mutating func setLive(_ live: Bool) -> Data? {
        isLive = live
        return live ? drain() : nil
    }

    public mutating func drain() -> Data? {
        guard !pending.isEmpty else { return nil }
        let out = pending
        pending = Data()
        return out
    }
}

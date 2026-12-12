public struct CursorAddressTracker: Sendable {
    private enum State: Sendable {
        case ground
        case escape
        case escapeIntermediate
        case csi
        case string
    }

    public private(set) var addressed = false
    public private(set) var sawHide = false
    public private(set) var sawSyncEnd = false
    private var state = State.ground
    private var privateMarker = false
    private var intermediate = false
    private var params: [UInt8] = []

    public init() {}

    public mutating func beginChunk() {
        sawHide = false
        sawSyncEnd = false
    }

    public mutating func scan(_ bytes: UnsafeRawBufferPointer) {
        let count = bytes.count
        guard count > 0, let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
        var i = 0
        while i < count {
            if state == .ground {
                let byte = base[i]
                if byte == 0x1b {
                    state = .escape
                    i += 1
                    continue
                }
                if byte == 0x18 || byte == 0x1a {
                    i += 1
                    continue
                }
                if byte >= 0x20 || (byte >= 0x08 && byte <= 0x0d) {
                    addressed = false
                }
                i += 1
                while i < count {
                    let next = base[i]
                    if next == 0x1b || next == 0x18 || next == 0x1a { break }
                    if addressed && (next >= 0x20 || (next >= 0x08 && next <= 0x0d)) {
                        addressed = false
                    }
                    i += 1
                }
                continue
            }
            step(base[i])
            i += 1
        }
    }

    public mutating func scan(_ bytes: [UInt8]) {
        bytes.withUnsafeBytes { scan($0) }
    }

    private mutating func step(_ byte: UInt8) {
        if byte == 0x18 || byte == 0x1a {
            state = .ground
            return
        }
        if byte == 0x1b {
            state = .escape
            return
        }
        switch state {
        case .ground:
            if byte >= 0x20 || (0x08...0x0d).contains(byte) {
                addressed = false
            }
        case .escape:
            switch byte {
            case 0x5b:
                state = .csi
                privateMarker = false
                intermediate = false
                params.removeAll(keepingCapacity: true)
            case 0x5d, 0x50, 0x5f, 0x5e, 0x58:
                state = .string
            case 0x20...0x2f:
                state = .escapeIntermediate
            case 0x44, 0x45, 0x4d, 0x38:
                addressed = false
                state = .ground
            case 0x00...0x1f:
                control(byte)
            default:
                state = .ground
            }
        case .escapeIntermediate:
            if byte < 0x20 {
                control(byte)
            } else if byte >= 0x30 {
                state = .ground
            }
        case .csi:
            switch byte {
            case 0x00...0x1f:
                control(byte)
            case 0x3c...0x3f:
                privateMarker = true
            case 0x30...0x3b:
                if params.count < 16 { params.append(byte) }
            case 0x20...0x2f:
                intermediate = true
            case 0x40...0x7e:
                dispatch(byte)
                state = .ground
            default:
                state = .ground
            }
        case .string:
            if byte == 0x07 {
                state = .ground
            }
        }
    }

    private mutating func control(_ byte: UInt8) {
        if (0x08...0x0d).contains(byte) {
            addressed = false
        }
    }

    private mutating func dispatch(_ final: UInt8) {
        if privateMarker {
            guard !intermediate, final == 0x6c else { return }
            var start = 0
            let count = params.count
            while start <= count {
                var end = start
                while end < count, params[end] != 0x3b { end += 1 }
                let len = end - start
                if len == 2, params[start] == 0x32, params[start + 1] == 0x35 {
                    sawHide = true
                } else if len == 4, params[start] == 0x32, params[start + 1] == 0x30,
                    params[start + 2] == 0x32, params[start + 3] == 0x36
                {
                    sawSyncEnd = true
                }
                start = end + 1
            }
            return
        }
        guard !intermediate else { return }
        switch final {
        case 0x48, 0x66:
            addressed = true
        case 0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0x47, 0x60, 0x61, 0x64, 0x65, 0x49, 0x5a, 0x6a, 0x6b, 0x75:
            addressed = false
        default:
            break
        }
    }
}

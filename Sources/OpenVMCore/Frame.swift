// OVMC frames: the fixed header, and a streaming decoder.
import Foundation

/// Wire version of the OVMC channel. Bump only per docs/guest-protocol.md versioning rules.
public nonisolated enum OVMC {
    public static let currentVersion: UInt16 = 1
    /// 1 MiB — the transport refuses anything larger; the file service chunks instead.
    public static let maxPayload = 1 << 20
    /// magic "OVMC"
    public static let magic = Data([0x4F, 0x56, 0x4D, 0x43])
    /// magic(4) + version(2) + type(2) + flags(2) + length(4)
    public static let headerSize = 14
}

/// A receiver stop rule that fired. The connection closes after any of these.
public nonisolated enum FrameError: Error, Equatable, Sendable {
    case badMagic  // not an OVMC frame
    case unsupportedVersion(UInt16)  // framing version we do not speak
    case reservedFlags(UInt16)  // v1 requires flags == 0
    case oversize(UInt32)  // length > OVMC.maxPayload
}

/// One length-prefixed channel frame. Immutable, Sendable.
public nonisolated struct Frame: Equatable, Sendable {
    public var version: UInt16
    public var type: UInt16  // MessageType.rawValue
    public var flags: UInt16
    public var payload: Data

    public init(
        version: UInt16 = OVMC.currentVersion, type: UInt16, flags: UInt16 = 0, payload: Data = Data()
    ) {
        precondition(payload.count <= OVMC.maxPayload, "payload must be ≤ OVMC.maxPayload")
        self.version = version
        self.type = type
        self.flags = flags
        self.payload = payload
    }

    /// Header, big-endian: magic | version | type | flags | length | payload…
    public func encoded() -> Data {
        var d = OVMC.magic
        d.reserveCapacity(OVMC.headerSize + payload.count)
        d.append(contentsOf: Self.u16BE(version))
        d.append(contentsOf: Self.u16BE(type))
        d.append(contentsOf: Self.u16BE(flags))
        d.append(contentsOf: Self.u32BE(UInt32(payload.count)))
        d.append(payload)
        return d
    }

    static func u16BE(_ v: UInt16) -> [UInt8] {
        [UInt8(truncatingIfNeeded: v >> 8), UInt8(truncatingIfNeeded: v)]
    }
    static func u32BE(_ v: UInt32) -> [UInt8] {
        [
            UInt8(truncatingIfNeeded: v >> 24), UInt8(truncatingIfNeeded: v >> 16),
            UInt8(truncatingIfNeeded: v >> 8), UInt8(truncatingIfNeeded: v),
        ]
    }
    static func u16(_ d: Data, _ i: Int) -> UInt16 {
        UInt16(d[d.startIndex + i]) << 8 | UInt16(d[d.startIndex + i + 1])
    }
    static func u32(_ d: Data, _ i: Int) -> UInt32 {
        UInt32(d[d.startIndex + i]) << 24 | UInt32(d[d.startIndex + i + 1]) << 16
            | UInt32(d[d.startIndex + i + 2]) << 8 | UInt32(d[d.startIndex + i + 3])
    }
}

/// Streaming decoder: feed bytes as they arrive, take the frames that became whole.
/// Any validation failure clears the buffer and throws — the peer should treat that as
/// "stop this connection", per docs/guest-protocol.md.
public nonisolated struct FrameDecoder: Sendable {
    private var buffer = Data()
    /// Bytes already turned into frames. Extracting by advancing this offset (and
    /// compacting only once it is large) instead of `removeFirst` per frame keeps a
    /// feed that carries many frames from re-slicing the buffer for each one.
    private var offset = 0

    public init() {}

    public mutating func feed(_ bytes: Data) throws -> [Frame] {
        buffer.append(bytes)
        var out: [Frame] = []
        while buffer.count - offset >= OVMC.headerSize {
            let base = buffer.startIndex + offset
            guard buffer[base..<(base + 4)] == OVMC.magic else {
                buffer = Data()
                offset = 0
                throw FrameError.badMagic
            }
            let version = Frame.u16(buffer, offset + 4)
            let flags = Frame.u16(buffer, offset + 8)
            let length = Frame.u32(buffer, offset + 10)
            if version != OVMC.currentVersion {
                buffer = Data()
                offset = 0
                throw FrameError.unsupportedVersion(version)
            }
            if flags != 0 {
                buffer = Data()
                offset = 0
                throw FrameError.reservedFlags(flags)
            }
            if length > UInt32(OVMC.maxPayload) {
                buffer = Data()
                offset = 0
                throw FrameError.oversize(length)
            }
            let total = OVMC.headerSize + Int(length)
            guard buffer.count - offset >= total else { break }  // payload still arriving
            out.append(
                Frame(
                    version: version, type: Frame.u16(buffer, offset + 6), flags: flags,
                    payload: buffer.subdata(in: (base + OVMC.headerSize)..<(base + total))))
            offset += total
        }
        if offset == buffer.count {
            buffer = Data()
            offset = 0
        } else if offset >= 65536 {
            buffer.removeFirst(offset)
            offset = 0
        }
        return out
    }
}

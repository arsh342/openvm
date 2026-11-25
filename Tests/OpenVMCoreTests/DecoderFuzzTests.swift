// Random and mutated input for the two decoders that read what a guest sends: CBOR bodies and OVMC frames.
//
// A guest is untrusted (docs/threat-model.md), so every byte it sends must be refused or decoded, never crash
// the host. The cases are generated from a fixed seed, so a failure repeats. `make check` runs 10,000 cases of
// each; set OPENVM_FUZZ_CASES (for example 1000000) for a longer run before a release.
import Foundation
import Testing

@testable import OpenVMCore

/// SplitMix64: small, fast, and the same sequence on every machine for a given seed.
private struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private let caseCount: Int = {
    ProcessInfo.processInfo.environment["OPENVM_FUZZ_CASES"].flatMap(Int.init) ?? 10_000
}()

/// Valid bodies shaped like the ones the agents send, to mutate from.
private let seeds: [CBOR] = [
    .map([("op", .text("jobs")), ("id", .uint(7))]),
    .map([
        ("jobs", .array([.map([("job", .text("j-1.pdf")), ("printer", .text("Epson")), ("size", .uint(4096))])])),
        ("id", .uint(3)),
    ]),
    .map([("data", .bytes(Data(repeating: 0x25, count: 64))), ("offset", .uint(65_536)), ("eof", .bool(false))]),
    .map([("error", .text("could not open the spool")), ("id", .uint(UInt64.max))]),
    .map([("width", .uint(2560)), ("height", .uint(1600)), ("scale", .uint(2)), ("delta", .negInt(-12))]),
    .array([.null, .bool(true), .text("é"), .array([.array([.uint(1)])])]),
]

private func mutate(_ data: Data, _ rng: inout SeededRandom) -> Data {
    var bytes = [UInt8](data)
    for _ in 0..<Int.random(in: 1...4, using: &rng) {
        switch Int.random(in: 0..<5, using: &rng) {
        case 0 where !bytes.isEmpty:  // flip a bit
            let i = Int.random(in: 0..<bytes.count, using: &rng)
            bytes[i] ^= 1 << UInt8.random(in: 0..<8, using: &rng)
        case 1 where !bytes.isEmpty:  // replace a byte, often with a header-shaped one
            let i = Int.random(in: 0..<bytes.count, using: &rng)
            bytes[i] = [0x18, 0x19, 0x1A, 0x1B, 0x1F, 0x5F, 0x7B, 0x9F, 0xBF, 0xFF].randomElement(using: &rng)!
        case 2 where !bytes.isEmpty:  // cut the end off
            bytes.removeLast(Int.random(in: 1...bytes.count, using: &rng))
        case 3:  // insert random bytes
            let at = Int.random(in: 0...bytes.count, using: &rng)
            bytes.insert(contentsOf: (0..<Int.random(in: 1...8, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) }, at: at)
        default:  // duplicate a slice
            guard !bytes.isEmpty else { continue }
            let start = Int.random(in: 0..<bytes.count, using: &rng)
            let end = Int.random(in: start...min(bytes.count, start + 16), using: &rng)
            bytes.insert(contentsOf: bytes[start..<end], at: start)
        }
    }
    return Data(bytes)
}

private func randomBytes(_ rng: inout SeededRandom) -> Data {
    Data((0..<Int.random(in: 0...64, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) })
}

@Suite struct DecoderFuzzTests {
    /// Whatever decodes must encode back to bytes that decode to the same value: the decoder never accepts
    /// something it cannot represent, and never reads past what it reports as one value.
    @Test func cborDecodesOrRefusesAndRoundTrips() {
        var rng = SeededRandom(state: 0x6F70_656E_564D_0001)
        var decoded = 0
        for n in 0..<caseCount {
            let input = n % 4 == 0 ? randomBytes(&rng) : mutate(seeds[n % seeds.count].encoded(), &rng)
            guard let value = try? CBOR.decode(input) else { continue }
            decoded += 1
            #expect((try? CBOR.decode(value.encoded())) == value, "case \(n) did not round-trip")
        }
        // Mutations of valid bodies often stay valid; if none decode, the generator is broken, not the decoder.
        #expect(decoded > 0)
    }

    /// Nesting past the limit is refused, however it is reached.
    @Test func deepNestingIsRefused() {
        var deep = Data(repeating: 0x81, count: CBOR.maxDepth + 1)  // arrays of one, nested
        deep.append(0x00)
        #expect(throws: CBOR.DecodeError.self) { try CBOR.decode(deep) }
    }

    /// The stream decoder gives the same frames however the bytes are split, and once it throws, the bytes
    /// fed so far are dropped.
    @Test func framesDecodeTheSameHoweverTheStreamIsSplit() {
        var rng = SeededRandom(state: 0x6F70_656E_564D_0002)
        let valid = seeds.map { Frame(type: 6, payload: $0.encoded()).encoded() }
        for n in 0..<caseCount {
            var stream = Data()
            for _ in 0..<Int.random(in: 1...3, using: &rng) {
                let frame = valid.randomElement(using: &rng)!
                stream.append(Bool.random(using: &rng) ? frame : mutate(frame, &rng))
            }
            var whole = FrameDecoder()
            let oneGo = Result { try whole.feed(stream) }

            var pieces = FrameDecoder()
            var frames: [Frame] = []
            var failed = false
            var rest = stream[...]
            while !rest.isEmpty {
                let size = Int.random(in: 1...max(1, rest.count), using: &rng)
                do { frames += try pieces.feed(Data(rest.prefix(size))) } catch {
                    failed = true
                    break
                }
                rest = rest.dropFirst(size)
            }
            switch oneGo {
            case .success(let all):
                #expect(!failed && frames == all, "case \(n): split decoding differs")
            case .failure:
                // A stream split in pieces may fail later than one fed whole, but it must fail, and must not
                // have produced a frame the whole stream did not.
                #expect(failed, "case \(n): split decoding accepted a stream fed whole refused")
            }
            // Every frame decoded becomes an envelope or a typed refusal.
            for frame in frames { _ = try? EnvelopeCodec.decode(frame) }
        }
    }
}

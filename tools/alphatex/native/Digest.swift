import Foundation
#if canImport(CryptoKit) && !PORTABLE_DIGEST
import CryptoKit

struct Digest {
    private var hash = SHA256()
    mutating func update(_ data: Data) { hash.update(data: data) }
    consuming func finish() -> [UInt8] { Array(hash.finalize()) }
}
#else
// SHA-256 (FIPS 180-4) for systems without CryptoKit.
struct Digest {
    private static let constants: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2]
    private static let blockBytes = 64
    private var state: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
    private var schedule = [UInt32](repeating: 0, count: 64)
    private var rest: [UInt8] = [], byteCount: UInt64 = 0

    mutating func update(_ data: Data) {
        byteCount += UInt64(data.count)
        let input = rest + data, whole = input.count - input.count % Self.blockBytes
        input.withUnsafeBufferPointer { bytes in
            for start in stride(from: 0, to: whole, by: Self.blockBytes) { compress(bytes, start) }
        }
        rest = Array(input[whole...])
    }
    consuming func finish() -> [UInt8] {
        let bits = byteCount * 8, used = rest.count + 1
        let zeros = (Self.blockBytes * 2 - 8 - used) % Self.blockBytes
        update(Data([0x80] + [UInt8](repeating: 0, count: zeros)) + bigEndian(bits))
        return state.flatMap { [UInt8]($0.bytes) }
    }
    private func bigEndian(_ value: UInt64) -> Data {
        Data(stride(from: 56, through: 0, by: -8).map { UInt8(truncatingIfNeeded: value >> UInt64($0)) })
    }
    private mutating func compress(_ bytes: UnsafeBufferPointer<UInt8>, _ start: Int) {
        func rotated(_ value: UInt32, _ count: UInt32) -> UInt32 { value >> count | value << (32 - count) }
        for index in 0..<16 {
            let at = start + index * 4
            schedule[index] = UInt32(bytes[at]) << 24 | UInt32(bytes[at + 1]) << 16 | UInt32(bytes[at + 2]) << 8 | UInt32(bytes[at + 3])
        }
        for index in 16..<64 {
            let early = schedule[index - 15], late = schedule[index - 2]
            schedule[index] = schedule[index - 16] &+ (rotated(early, 7) ^ rotated(early, 18) ^ early >> 3)
                &+ schedule[index - 7] &+ (rotated(late, 17) ^ rotated(late, 19) ^ late >> 10)
        }
        var a = state[0], b = state[1], c = state[2], d = state[3], e = state[4], f = state[5], g = state[6], h = state[7]
        for index in 0..<64 {
            let choice = (e & f) ^ (~e & g), majority = (a & b) ^ (a & c) ^ (b & c)
            let first = h &+ (rotated(e, 6) ^ rotated(e, 11) ^ rotated(e, 25)) &+ choice &+ Self.constants[index] &+ schedule[index]
            let second = (rotated(a, 2) ^ rotated(a, 13) ^ rotated(a, 22)) &+ majority
            h = g; g = f; f = e; e = d &+ first; d = c; c = b; b = a; a = first &+ second
        }
        for (index, value) in [a, b, c, d, e, f, g, h].enumerated() { state[index] = state[index] &+ value }
    }
}
private extension UInt32 {
    var bytes: [UInt8] { stride(from: 24, through: 0, by: -8).map { UInt8(self >> UInt32($0) & 255) } }
}
#endif

extension Digest {
    consuming func hexadecimal() -> String { finish().map { String(format: "%02x", $0) }.joined() }
}

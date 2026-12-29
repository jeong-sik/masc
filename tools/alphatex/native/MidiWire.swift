import Foundation

let umpMessageWordCounts = [1,1,1,2,2,4,1,1,2,2,2,3,3,4,4,4]
// A driver packet contains complete UMP messages.
func umpMessages(_ words: [UInt32]) throws -> [[UInt32]] {
    var messages: [[UInt32]] = [], offset = 0
    while offset < words.count {
        let count = umpMessageWordCounts[Int(words[offset] >> 28)]
        guard offset + count <= words.count else { throw MidiFailure("truncated UMP message") }
        messages.append(Array(words[offset..<offset + count]))
        offset += count
    }
    return messages
}

// UMP v1.1.2 Appendix D.1.3: canonical min-center-max upscaling. An inverse
// is admitted only when every bit agrees; arbitrary precision is never rounded.
func umpScaleUp(_ value: UInt32, from: Int, to: Int) -> UInt32 {
    var result = value << (to - from)
    if value > UInt32(1 << (from - 1)) {
        var repeated = (value & UInt32((1 << (from - 1)) - 1)) << (to - 2 * from + 1)
        while repeated != 0 { result |= repeated; repeated >>= from - 1 }
    }
    return result
}
func umpExactDown(_ value: UInt32, from: Int, to: Int) throws -> UInt32 {
    let result = value >> (from - to)
    guard umpScaleUp(result, from: to, to: from) == value else { throw MidiFailure("captured MIDI precision requires a native MIDI 2.0 output") }
    return result
}

// Bytes of one complete MIDI 1.0 message, SysEx excepted.
private func midi1Length(_ status: UInt8) throws -> Int {
    switch status {
    case 0x80...0xbf, 0xe0...0xef, 0xf2: return 3
    case 0xc0...0xdf, 0xf1, 0xf3: return 2
    case 0xf6, 0xf8...0xff: return 1
    default: throw MidiFailure("MIDI 1.0 has no message with status \(status)")
    }
}

// The MIDI 1.0 wire messages of MIDI 1.0 protocol UMP words, one per UMP. A
// SysEx7 UMP is a piece of its message: only its first begins with F0 and only
// its last ends with F7.
func midi1Messages(_ words: [UInt32]) throws -> [[UInt8]] {
    var messages: [[UInt8]] = [], offset = 0
    while offset < words.count {
        let word = words[offset], type = word >> 28, count = umpMessageWordCounts[Int(type)]
        guard offset + count <= words.count else { throw MidiFailure("truncated MIDI 1.0 UMP message") }
        let bytes = words[offset..<offset + count].flatMap { word in stride(from: 24, through: 0, by: -8).map { UInt8(word >> UInt32($0) & 255) } }
        offset += count
        switch type {
        case 1, 2: messages.append(Array(bytes[1..<1 + (try midi1Length(bytes[1]))]))
        case 3:
            let status = word >> 20 & 15, length = Int(word >> 16 & 15)
            guard status <= 3, length <= 6 else { throw MidiFailure("invalid MIDI 1.0 SysEx7 message") }
            var piece = Array(bytes[2..<2 + length])
            if status <= 1 { piece.insert(0xf0, at: 0) }
            if status == 0 || status == 3 { piece.append(0xf7) }
            messages.append(piece)
        default: throw MidiFailure("UMP message type \(type) has no MIDI 1.0 wire form")
        }
    }
    return messages
}

// One MIDI 1.0 source as group-zero MIDI 2.0 protocol UMP words, the form in
// which every input owner reads its packets (UMP v1.1.2 Appendix D.3). Bank
// Select waits for its Program Change, and Data Entry becomes the registered
// or assignable controller that was selected before it.
struct Midi1Stream {
    private struct Channel {
        var bankMSB: UInt32 = 0, bankLSB: UInt32 = 0, bankSelected = false
        var registered = true, parameterMSB: UInt32?, parameterLSB: UInt32?, dataMSB: UInt32 = 0
        mutating func select(registered: Bool, msb: UInt32? = nil, lsb: UInt32? = nil) {
            if registered != self.registered { parameterMSB = nil; parameterLSB = nil }
            self.registered = registered; dataMSB = 0
            if let msb { parameterMSB = msb }
            if let lsb { parameterLSB = lsb }
        }
    }
    private var channels = [Channel](repeating: Channel(), count: 16)
    // The payload of an open SysEx that no packet carries yet.
    private var exclusive: [UInt8]?, exclusiveStarted = false

    // Complete channel and system messages, each with its own status byte.
    mutating func messages(_ bytes: [UInt8]) throws -> [UInt32] {
        var words: [UInt32] = [], offset = 0
        while offset < bytes.count {
            let length = try midi1Length(bytes[offset])
            guard offset + length <= bytes.count, bytes[offset + 1..<offset + length].allSatisfy({ $0 < 128 }) else {
                throw MidiFailure("incomplete MIDI 1.0 input message")
            }
            let first = length > 1 ? UInt32(bytes[offset + 1]) : 0, second = length > 2 ? UInt32(bytes[offset + 2]) : 0
            words += bytes[offset] < 0xf0 ? channelVoice(UInt32(bytes[offset]), first, second)
                : [0x10000000 | UInt32(bytes[offset]) << 16 | first << 8 | second]
            offset += length
        }
        return words
    }
    private mutating func channelVoice(_ status: UInt32, _ first: UInt32, _ second: UInt32) -> [UInt32] {
        let prefix = 0x40000000 | status << 16, index = Int(status & 15)
        switch status >> 4 {
        // A Note On without velocity is a Note Off.
        case 9 where second == 0: return [0x40800000 | (status & 15) << 16 | first << 8, 0]
        case 8, 9: return [prefix | first << 8, umpScaleUp(second, from: 7, to: 16) << 16]
        case 10: return [prefix | first << 8, umpScaleUp(second, from: 7, to: 32)]
        case 11: return controlChange(prefix, index, first, second)
        case 12:
            let channel = channels[index]
            channels[index].bankSelected = false
            guard channel.bankSelected else { return [prefix, first << 24] }
            return [prefix | 1, first << 24 | channel.bankMSB << 8 | channel.bankLSB]
        case 13: return [prefix, umpScaleUp(first, from: 7, to: 32)]
        default: return [prefix, umpScaleUp(second << 7 | first, from: 14, to: 32)]
        }
    }
    private mutating func controlChange(_ prefix: UInt32, _ index: Int, _ controller: UInt32, _ value: UInt32) -> [UInt32] {
        switch controller {
        case 0: channels[index].bankMSB = value; channels[index].bankSelected = true
        case 32: channels[index].bankLSB = value; channels[index].bankSelected = true
        case 98: channels[index].select(registered: false, lsb: value)
        case 99: channels[index].select(registered: false, msb: value)
        case 100: channels[index].select(registered: true, lsb: value)
        case 101: channels[index].select(registered: true, msb: value)
        // A receiver acts on the MSB alone and refines it with the LSB, so each
        // one is a complete value here as well.
        case 6: channels[index].dataMSB = value; return parameter(index, value << 7)
        case 38: return parameter(index, channels[index].dataMSB << 7 | value)
        default: return [prefix | controller << 8, umpScaleUp(value, from: 7, to: 32)]
        }
        return []
    }
    // Data Entry changes nothing while no parameter, or the null one, is selected.
    private func parameter(_ index: Int, _ value: UInt32) -> [UInt32] {
        let channel = channels[index]
        guard let msb = channel.parameterMSB, let lsb = channel.parameterLSB, msb != 127 || lsb != 127 else { return [] }
        let status: UInt32 = channel.registered ? 0x40200000 : 0x40300000
        return [status | UInt32(index) << 16 | msb << 8 | lsb, umpScaleUp(value, from: 14, to: 32)]
    }

    // A piece of a SysEx message as SysEx7 packets. The last bytes wait here
    // until F7 tells which packet ends the message.
    mutating func exclusive(_ piece: [UInt8]) throws -> [UInt32] {
        var words: [UInt32] = []
        for byte in piece {
            if byte >= 0xf8 {
                words += try messages([byte])
                continue
            }
            // A message already under way when this stream began is left out.
            guard var payload = exclusive else {
                if byte == 0xf0 { exclusive = []; exclusiveStarted = false }
                continue
            }
            switch byte {
            case 0xf7:
                words += sysex7(payload, status: exclusiveStarted ? 3 : 0); exclusive = nil
            case 0..<128:
                if payload.count == 6 {
                    words += sysex7(payload, status: exclusiveStarted ? 2 : 1)
                    payload.removeAll(); exclusiveStarted = true
                }
                payload.append(byte); exclusive = payload
            default: throw MidiFailure("MIDI input SysEx was interrupted by status \(byte)")
            }
        }
        return words
    }
    private func sysex7(_ payload: [UInt8], status: UInt32) -> [UInt32] {
        var words: [UInt32] = [0x3000 | status << 4 | UInt32(payload.count), 0]
        for index in 0..<6 {
            let word = index < 2 ? 0 : 1
            words[word] = words[word] << 8 | (index < payload.count ? UInt32(payload[index]) : 0)
        }
        return words
    }
}

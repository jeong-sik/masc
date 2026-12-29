// MIDI 1.0 wire messages against the UMP words that stand for them.
import { mkdtemp, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { deviceFree, runSwift } from '../test/helpers/swift-harness.mjs'

const root = await mkdtemp(join(tmpdir(), 'masc-midi-wire-'))
try {
  const main = join(root, 'main.swift')
  await writeFile(main, `import Foundation
func same(_ found: [UInt32], _ expected: [UInt32], _ line: UInt = #line) {
    precondition(found == expected, "line \\(line): \\(found.map { String($0, radix: 16) })")
}
func refuses(_ body: () throws -> Void, _ line: UInt = #line) { do { try body(); preconditionFailure("line \\(line): admitted") } catch {} }

// Input: what a MIDI 1.0 source sends, as the MIDI 2.0 packets owners read.
var stream = Midi1Stream()
same(try stream.messages([0x92, 60, 100]), [0x40923c00, umpScaleUp(100, from: 7, to: 16) << 16])
same(try stream.messages([0x92, 60, 0]), [0x40823c00, 0])
same(try stream.messages([0x82, 60, 64]), [0x40823c00, 0x80000000])
same(try stream.messages([0xa1, 61, 127]), [0x40a13d00, 0xffffffff])
same(try stream.messages([0xb0, 64, 127, 0xb0, 64, 0]), [0x40b04000, 0xffffffff, 0x40b04000, 0])
same(try stream.messages([0xd3, 64]), [0x40d30000, 0x80000000])
same(try stream.messages([0xe4, 0, 64]), [0x40e40000, 0x80000000])
same(try stream.messages([0xf8]), [0x10f80000])
same(try stream.messages([0xf2, 1, 2]), [0x10f20102])
// A bank waits for its program and is used once; another channel keeps its own.
same(try stream.messages([0xb5, 0, 1, 0xb5, 32, 2]), [])
same(try stream.messages([0xc6, 9]), [0x40c60000, 0x09000000])
same(try stream.messages([0xc5, 9]), [0x40c50001, 0x09000102])
same(try stream.messages([0xc5, 10]), [0x40c50000, 0x0a000000])
// Data Entry is the selected parameter, first with its MSB, then with both.
same(try stream.messages([0xb0, 101, 0, 0xb0, 100, 0]), [])
same(try stream.messages([0xb0, 6, 12]), [0x40200000, umpScaleUp(12 << 7, from: 14, to: 32)])
same(try stream.messages([0xb0, 38, 50]), [0x40200000, umpScaleUp(12 << 7 | 50, from: 14, to: 32)])
same(try stream.messages([0xb0, 99, 3, 0xb0, 98, 4, 0xb0, 6, 64]), [0x40300304, 0x80000000])
same(try stream.messages([0xb0, 101, 127, 0xb0, 100, 127, 0xb0, 6, 1]), [])
same(try stream.messages([0xb1, 6, 1]), [])
refuses { _ = try stream.messages([0x90, 60]) }
refuses { _ = try stream.messages([0x90, 60, 200]) }
refuses { _ = try stream.messages([60, 60]) }

// SysEx arrives in pieces of any size and leaves as the same packets.
let payload = (0..<20).map(UInt8.init), whole = [0xf0] + payload + [0xf7]
var once = Midi1Stream()
let packets = try once.exclusive(whole)
precondition(packets.enumerated().filter { $0.offset % 2 == 0 }.map { $0.element >> 16 & 0xff } == [0x16, 0x26, 0x26, 0x32])
for size in 1...whole.count {
    var pieces = Midi1Stream(), words: [UInt32] = []
    for start in stride(from: 0, to: whole.count, by: size) { words += try pieces.exclusive(Array(whole[start..<min(start + size, whole.count)])) }
    same(words, packets)
}
same(try once.exclusive([0xf0, 1, 2, 3, 0xf7]), [0x30030102, 0x03000000])
same(try once.exclusive([0xf0, 0xf7]), [0x30000000, 0])
var interleaved = Midi1Stream()
same(try interleaved.exclusive([0xf0, 1, 0xf8, 2]), [0x10f80000])
same(try interleaved.exclusive([3, 0xfe, 4, 0xf7]), [0x10fe0000, 0x30040102, 0x03040000])
var late = Midi1Stream()
same(try late.exclusive([4, 5, 0xf7]), [])
same(try late.exclusive([0xf0, 7, 0xf7]), [0x30010700, 0])
refuses { var broken = Midi1Stream(); _ = try broken.exclusive([0xf0, 1, 0xf0, 2]) }

// Output: the words a MIDI 1.0 destination gets, as wire bytes.
func wire(_ words: [UInt32], _ expected: [[UInt8]], _ line: UInt = #line) throws {
    let found = try midi1Messages(words)
    precondition(found == expected, "line \\(line): \\(found)")
}
let returned = try midi1Messages(packets).flatMap { $0 }
precondition(returned == whole)
try wire([0x20b00001, 0x20b02002, 0x20c00900], [[0xb0, 0, 1], [0xb0, 32, 2], [0xc0, 9]])
try wire([0x10f80000, 0x10f20102, 0x20e30140], [[0xf8], [0xf2, 1, 2], [0xe3, 1, 0x40]])
refuses { _ = try midi1Messages([0x40903c00, 0x80000000]) }
refuses { _ = try midi1Messages([0x30010100]) }
refuses { _ = try midi1Messages([0x10f40000]) }
// Every channel message comes back from its MIDI 2.0 form unchanged.
for status in [0x80, 0x90, 0xa0, 0xd0, 0xe0] as [UInt8] {
    for value in UInt8(1)...127 {
        let message = status == 0xd0 ? [status, value] : [status, value, value]
        var source = Midi1Stream()
        try wire(umpMidi1Words(source.messages(message)), [message])
    }
}
print("MIDI_WIRE_PASS: input, output, SysEx pieces and exact return")
`)
  console.log(runSwift([main, ...deviceFree('ump')], join(root, 'probe')))
} finally { await rm(root, { recursive: true, force: true }) }

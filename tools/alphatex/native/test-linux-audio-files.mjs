// The Linux WAV files and sample-rate conversion. They use no device and no
// Linux call, so this runs on macOS as well.
import assert from 'node:assert/strict'
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { sourcePaths } from '../native-programs.mjs'
import { runSwift } from '../test/helpers/swift-harness.mjs'

const linux = ['AudioFormat', 'AudioFile', 'Resampler'].map(name => fileURLToPath(new URL(`./linux/${name}.swift`, import.meta.url)))
const root = await mkdtemp(join(tmpdir(), 'masc-linux-audio-'))

// The same two-channel frames in every encoding: -1, -0.5, 0, 0.25 and the
// largest value below 1, reversed on the right.
const levels = [-1, -0.5, 0, 0.25]
function wave({ tag, bits, extensible = false }) {
  const bytes = bits / 8, frames = levels.map((left, index) => [left, levels[levels.length - 1 - index]])
  const data = Buffer.alloc(frames.length * 2 * bytes)
  frames.flat().forEach((value, index) => {
    const at = index * bytes
    if (tag === 3) bits === 32 ? data.writeFloatLE(value, at) : data.writeDoubleLE(value, at)
    else if (bits === 8) data.writeUInt8(value * 128 + 128, at)
    else data.writeIntLE(value * 2 ** (bits - 1), at, bytes)
  })
  const format = Buffer.alloc(extensible ? 40 : 16)
  format.writeUInt16LE(extensible ? 0xfffe : tag, 0); format.writeUInt16LE(2, 2); format.writeUInt32LE(48000, 4)
  format.writeUInt32LE(48000 * 2 * bytes, 8); format.writeUInt16LE(2 * bytes, 12); format.writeUInt16LE(bits, 14)
  if (extensible) { format.writeUInt16LE(22, 16); format.writeUInt16LE(bits, 18); format.writeUInt16LE(tag, 24) }
  const chunk = (id, body) => { const head = Buffer.alloc(8); head.write(id, 'latin1'); head.writeUInt32LE(body.length, 4); return Buffer.concat([head, body, Buffer.alloc(body.length % 2)]) }
  // An unknown odd-sized chunk stands before the format.
  const body = Buffer.concat([Buffer.from('WAVE'), chunk('junk', Buffer.from('abc')), chunk('fmt ', format), chunk('data', data)])
  return chunk('RIFF', body)
}

try {
  const cases = [{ tag: 1, bits: 8 }, { tag: 1, bits: 16 }, { tag: 1, bits: 24 }, { tag: 1, bits: 32 }, { tag: 3, bits: 32 }, { tag: 3, bits: 64 },
    { tag: 1, bits: 24, extensible: true }]
  const files = await Promise.all(cases.map(async (value, index) => {
    const path = join(root, `${index}.wav`)
    await writeFile(path, wave(value))
    return path
  }))
  const written = join(root, 'written.wav'), broken = join(root, 'broken.wav')
  await writeFile(broken, wave(cases[1]).subarray(0, -3))
  const main = join(root, 'main.swift')
  await writeFile(main, String.raw`import Foundation
func buffer(_ rate: Double, _ channels: UInt32, _ frames: Int) -> AVAudioPCMBuffer {
    let value = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)!, frameCapacity: UInt32(frames))!
    value.frameLength = UInt32(frames); return value
}
func refuses(_ body: () throws -> Void, _ line: UInt = #line) { do { try body(); preconditionFailure("line \(line): admitted") } catch {} }
let paths = Array(CommandLine.arguments.dropFirst()), sources = paths.dropLast(2), written = paths[paths.count - 2], broken = paths[paths.count - 1]
for path in sources {
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: path), commonFormat: .pcmFormatFloat32, interleaved: false)
    precondition(file.length == 4 && file.processingFormat.sampleRate == 48000 && file.processingFormat.channelCount == 2)
    let all = buffer(48000, 2, 4)
    file.framePosition = 1
    try file.read(into: all, frameCount: 2)
    precondition(all.frameLength == 2 && file.framePosition == 3 && all.floatChannelData![0][0] == -0.5 && all.floatChannelData![1][1] == -0.5)
    file.framePosition = 0
    try file.read(into: all, frameCount: 9)
    precondition(all.frameLength == 4)
    let left = (0..<4).map { all.floatChannelData![0][$0] }, right = (0..<4).map { all.floatChannelData![1][$0] }
    precondition(left == [-1, -0.5, 0, 0.25] && right == [0.25, 0, -0.5, -1], "\(path): \(left) \(right)")
    try file.read(into: all, frameCount: 4)
    precondition(all.frameLength == 0)
}
refuses { _ = try AVAudioFile(forReading: URL(fileURLWithPath: broken), commonFormat: .pcmFormatFloat32, interleaved: false) }

// Each block of a recording is readable as soon as it is written.
let output = try AVAudioFile(forWriting: URL(fileURLWithPath: written), settings: buffer(44100, 3, 1).format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
for block in 0..<2 {
    let part = buffer(44100, 3, 5)
    for channel in 0..<3 { for frame in 0..<5 { part.floatChannelData![channel][frame] = Float(block * 5 + frame) + Float(channel) / 4 } }
    try output.write(from: part)
    let reader = try AVAudioFile(forReading: URL(fileURLWithPath: written), commonFormat: .pcmFormatFloat32, interleaved: false)
    precondition(reader.length == Int64(block * 5 + 5))
}
refuses { _ = try AVAudioFile(forWriting: URL(fileURLWithPath: written), settings: buffer(44100, 3, 1).format.settings, commonFormat: .pcmFormatFloat32, interleaved: false) }

func tone(_ hertz: Double, _ rate: Double, _ frames: Int) -> AVAudioPCMBuffer {
    let value = buffer(rate, 2, frames)
    for frame in 0..<frames {
        value.floatChannelData![0][frame] = Float(sin(2 * .pi * hertz * Double(frame) / rate))
        value.floatChannelData![1][frame] = 0.5
    }
    return value
}
// Feeds blocks of any size only when more source is needed, as a player does.
func converted(_ source: AVAudioPCMBuffer, to rate: Double, block: Int) throws -> [[Float]] {
    let resampler = try Resampler(from: source.format.sampleRate, to: rate, channels: 2), target = buffer(rate, 2, 997)
    var result: [[Float]] = [[], []], position = 0
    while true {
        while resampler.needed(for: 997) > 0 {
            let count = min(block, Int(source.frameLength) - position)
            if count == 0 { resampler.end(); break }
            var starts = (0..<2).map { source.floatChannelData![$0] + position }
            resampler.append(&starts, frames: count); position += count
        }
        let count = resampler.read(into: target.floatChannelData!, frames: 997)
        for channel in 0..<2 { result[channel] += (0..<count).map { target.floatChannelData![channel][$0] } }
        if count < 997 { return result }
    }
}
for (from, to) in [(48000.0, 44100.0), (44100, 48000), (96000, 44100), (22050, 48000), (44101, 48000), (48000, 48000)] {
    let frames = 20011, source = tone(1000, from, frames), result = try converted(source, to: to, block: 700)
    let expected = (UInt64(frames) * UInt64(to) + UInt64(from) - 1) / UInt64(from)
    precondition(result[0].count == Int(expected), "\(from) to \(to): \(result[0].count) frames, not \(expected)")
    var worst = 0.0
    for frame in 1000..<result[0].count - 1000 {
        worst = max(worst, abs(Double(result[0][frame]) - sin(2 * .pi * 1000 * Double(frame) / to)), abs(Double(result[1][frame]) - 0.5))
    }
    precondition(worst < 5e-5, "\(from) to \(to): off by \(worst)")
    let other = try converted(source, to: to, block: 33)
    precondition(other == result, "\(from) to \(to): block size changed the result")
    print("RATE \(Int(from)) \(Int(to)) \(worst)")
}
// A file can name any rate, and its weights must not take all the memory.
refuses { _ = try Resampler(from: Double(UInt32.max), to: 48000, channels: 2) }
_ = try Resampler(from: 768000, to: 8000, channels: 2)
// What the lower rate cannot carry is removed instead of folding back.
let folded = try converted(tone(23000, 48000, 20000), to: 44100, block: 512)[0].dropFirst(1000).dropLast(1000).map(abs).max()!
precondition(folded < 2e-4, "a 23 kHz tone left \(folded)")
print("LINUX_AUDIO_FILES_PASS")
`)
  console.log(runSwift([main, ...linux, ...sourcePaths(['AudioFailure'])], join(root, 'probe'), [...files, written, broken]))
  const bytes = await readFile(written), view = bytes.subarray(44)
  assert.deepEqual([bytes.readUInt32LE(4), bytes.readUInt16LE(20), bytes.readUInt16LE(22), bytes.readUInt32LE(24), bytes.readUInt32LE(40)],
    [bytes.length - 8, 3, 3, 44100, 10 * 3 * 4])
  assert.deepEqual(Array.from({ length: 30 }, (_, index) => view.readFloatLE(index * 4)),
    Array.from({ length: 30 }, (_, index) => Math.floor(index / 3) + (index % 3) / 4))
} finally { await rm(root, { recursive: true, force: true }) }

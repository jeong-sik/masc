// The Linux audio engine on a device that runs dry or tells its position late:
// whatever is heard is what the files have at that time. A scripted device
// stands in for ALSA, so this runs on macOS as well.
import { mkdtemp, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { sourcePaths } from '../native-programs.mjs'
import { runSwift } from '../test/helpers/swift-harness.mjs'

const root = await mkdtemp(join(tmpdir(), 'masc-linux-engine-'))
try {
  const main = join(root, 'main.swift')
  await writeFile(main, `import Foundation

// Time is counted in frames of the device. It runs dry before a wait or a
// write, and after its next \`prepare\` the queue ends \`away\` frames later
// than the block that was due then.
// Like the real one it holds three periods, and starts when they are full.
final class AlsaPlayback: @unchecked Sendable {
    enum Room { case ready, waiting, broken }
    enum Trouble { case none, atWait(away: Int), atWrite(away: Int) }
    let rate = 48000.0, channels = 2, period = 512
    let trouble: Trouble, block: Int, done = DispatchSemaphore(value: 0)
    var late: (Int) -> Int = { _ in 0 } // how much later than it is a block reads
    var atBlock: (number: Int, run: () -> Void)?
    private(set) var heard = [Float](repeating: 0, count: 40000)
    private var end = 0, writes = 0, away: Int?, spent = false, queued = 0, running = false
    init(_ trouble: Trouble, block: Int) { self.trouble = trouble; self.block = block }
    func prepare() throws { end += away ?? 0; away = nil; queued = 2 * period; running = false }
    func start() throws { running = true }
    func waitForPeriod() throws -> Room {
        if away != nil { return .broken }
        precondition(running || queued <= 2 * period, "the device waits for a period that no longer fits")
        if let atBlock, atBlock.number == writes { self.atBlock = nil; atBlock.run() }
        guard end + 2 * period < heard.count else { done.signal(); Thread.sleep(forTimeInterval: 0.001); return .waiting }
        if case .atWait(let frames) = trouble, writes == block, !spent { spent = true; away = frames; return .broken }
        return .ready
    }
    func nextHostTime() -> UInt64 { UInt64(Double(end + late(writes)) / rate * 1e9) }
    func write(_ samples: UnsafePointer<Float>, frames: Int) throws -> Bool {
        if case .atWrite(let away) = trouble, writes == block, !spent { spent = true; self.away = period + away; return false }
        for frame in 0..<frames { heard[end + frame] = samples[frame * channels] }
        end += frames; writes += 1; queued += frames
        if queued >= 3 * period { running = true }
        return true
    }
    func drop() {}
}

func value(_ frame: Int) -> Float { Float(frame + 1) / 65536 }
let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
// How many frames stay silent: what was away, a lost block, and what a device
// that is back early has to wait. Every other frame of the file is heard.
let cases: [(String, AlsaPlayback.Trouble, Int)] = [("nothing", .none, 0), ("a wait", .atWait(away: 1300), 1300), ("a write", .atWrite(away: 1300), 512 + 1300),
    ("a write, back at once", .atWrite(away: 0), 512), ("a wait, back early", .atWait(away: -700), 700),
    ("a wait, back a little early", .atWait(away: -100), 100)]
for (name, trouble, silent) in cases {
    let playback = AlsaPlayback(trouble, block: 5), engine = AVAudioEngine(), player = AVAudioPlayerNode()
    engine.outputNode.playback = playback
    engine.attach(player)
    try connect(engine, player, to: engine.mainMixerNode, format: format)
    let file = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 40000)!
    file.frameLength = 40000
    for frame in 0..<40000 { file.floatChannelData![0][frame] = value(frame) }
    player.scheduleBuffer(file)
    player.play()
    try engine.start()
    precondition(playback.done.wait(timeout: .now() + 20) == .success, "\\(name): the engine stopped asking for sound")
    engine.stop()
    let last = playback.heard.lastIndex { $0 != 0 }!
    var missing = 0
    for frame in 0...last {
        if playback.heard[frame] == 0 { missing += 1; continue }
        precondition(playback.heard[frame] == value(frame), "\\(name): frame \\(frame) of the output is frame \\(Int(playback.heard[frame] * 65536) - 1) of the file")
    }
    precondition(last > 30000 && missing == silent, "\\(name): \\(missing) silent frames up to \\(last)")
}

// Files that start at a time of the host while the engine runs.
func arrange(_ playback: AlsaPlayback, _ parts: [(start: Int, values: Range<Int>)]) throws -> [Float] {
    let engine = AVAudioEngine()
    engine.outputNode.playback = playback
    let players = try parts.map { part in
        let player = AVAudioPlayerNode(), file = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(part.values.count))!
        engine.attach(player)
        try connect(engine, player, to: engine.mainMixerNode, format: format)
        file.frameLength = UInt32(part.values.count)
        for (frame, number) in part.values.enumerated() { file.floatChannelData![0][frame] = value(number) }
        player.scheduleBuffer(file)
        return player
    }
    playback.atBlock = (number: 10, run: { for (part, player) in zip(parts, players) { player.play(at: AVAudioTime(hostTime: UInt64(Double(part.start) / 48000 * 1e9))) } })
    try engine.start()
    precondition(playback.done.wait(timeout: .now() + 20) == .success, "the engine stopped asking for sound")
    engine.stop()
    return playback.heard
}
func check(_ heard: [Float], _ name: String, from first: Int, value number: Int, through last: Int) {
    let begin = heard.firstIndex { $0 != 0 }
    precondition(begin == first, "\(name): the first sound came at \(begin ?? -1)")
    for frame in first..<last {
        precondition(heard[frame] == value(number + frame - first), "\(name): frame \(frame) is \(Int(heard[frame] * 65536) - 1) of the files")
    }
}
// The thread is held up after most readings, by up to 300 frames.
let held = AlsaPlayback(.none, block: 0)
held.late = { $0 % 8 == 0 ? 0 : $0 * 37 % 300 }
check(try arrange(held, [(10000, 0..<7000), (17000, 7000..<20000)]), "two pieces of one file", from: 10000, value: 0, through: 30000)
// The device stands still from frame 10240 to 11540.
let missed = AlsaPlayback(.atWait(away: 1300), block: 20)
check(try arrange(missed, [(10500, 0..<9000)]), "a start that was missed", from: 11540, value: 1040, through: 19500)
print("LINUX_AUDIO_ENGINE_PASS")
`)
  const sources = ['Program', 'HostClock', 'AudioFailure', ...['AudioFormat', 'Resampler', 'AudioEngine'].map(name => `linux/${name}`)]
  console.log(runSwift([main, ...sourcePaths(sources)], join(root, 'engine')))
} finally { await rm(root, { recursive: true, force: true }) }

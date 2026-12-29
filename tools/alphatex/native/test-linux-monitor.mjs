// The Linux input monitor between two devices whose clocks differ: a tone goes
// through without a gap or a jump. The devices and the host clock are
// scripted, so this runs on macOS as well.
import { mkdtemp, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { sourcePaths } from '../native-programs.mjs'
import { runSwift } from '../test/helpers/swift-harness.mjs'

const root = await mkdtemp(join(tmpdir(), 'masc-linux-monitor-'))
try {
  const main = join(root, 'main.swift')
  await writeFile(main, `import Foundation

struct HostClock {
    nonisolated(unsafe) static var seconds = 0.0
    static func ticks(_ seconds: Double) -> UInt64 { 1_000_000_000_000 + UInt64(seconds * 1e9) }
    static func now() -> UInt64 { ticks(seconds) }
}
let rate = 48000.0, hertz = 441.0, length = 15.0
let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!

// An output that runs \`shift\` faster than the input. Both hand over a block at
// the next multiple of \`tick\` seconds. One wakeup of the input is \`stall\`
// seconds late.
final class AlsaPlayback: @unchecked Sendable {
    enum Room { case ready, waiting, broken }
    let rate = 48000.0, channels = 2, period = 256, done = DispatchSemaphore(value: 0)
    let shift: Double, tick: Double, stall: Double
    private(set) var heard: [Float] = []
    private let input: AVAudioPCMBuffer
    private var blocks = 0
    var monitor: MonitorNode?
    init(shift: Double, tick: Double, stall: Double) {
        self.shift = shift; self.tick = tick; self.stall = stall
        input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 256)!
        input.frameLength = 256
    }
    private func handedOver(_ seconds: Double) -> Double { tick > 0 ? (seconds / tick - 1e-6).rounded(.up) * tick : seconds }
    private func played(_ frames: Int) -> Double { 0.0021 + Double(frames) / (rate * (1 + shift)) }
    func prepare() throws {}
    func waitForPeriod() throws -> Room {
        let now = handedOver(played(heard.count))
        guard now < length else { done.signal(); Thread.sleep(forTimeInterval: 0.001); return .waiting }
        while true {
            let end = Double((blocks + 1) * 256) / rate
            var arrival = handedOver(end)
            if arrival > 8, arrival < 8 + stall { arrival = 8 + stall }
            guard arrival <= now else { break }
            HostClock.seconds = arrival
            for frame in 0..<256 { input.floatChannelData![0][frame] = Float(sin(2 * .pi * hertz * Double(blocks * 256 + frame) / rate) / 2) }
            monitor!.append(input.floatChannelData!, frames: 256, host: HostClock.ticks(end - 256 / rate))
            blocks += 1
        }
        HostClock.seconds = now
        return .ready
    }
    // Two blocks are always queued.
    func nextHostTime() -> UInt64 { HostClock.ticks(played(heard.count + 512)) }
    func write(_ samples: UnsafePointer<Float>, frames: Int) throws -> Bool {
        for frame in 0..<frames { heard.append(samples[frame * channels]) }
        return true
    }
    func drop() {}
}

let cases: [(Double, Double, Double)] = [(0.0001, 0, 0), (0.002, 0, 0), (-0.002, 0.004, 0), (0.002, 0.004, 0), (0.0001, 0.001, 0.05)]
for (shift, tick, stall) in cases {
    let playback = AlsaPlayback(shift: shift, tick: tick, stall: stall), engine = AVAudioEngine()
    let monitor = MonitorNode(format, outputRate: rate), name = "shift \\(shift), tick \\(tick), stall \\(stall)"
    playback.monitor = monitor
    engine.outputNode.playback = playback
    engine.attach(monitor)
    try connect(engine, monitor, to: engine.mainMixerNode, format: format)
    try engine.start()
    precondition(playback.done.wait(timeout: .now() + 120) == .success, "\\(name): the engine stopped asking for sound")
    engine.stop()
    let heard = playback.heard, start = heard.firstIndex { $0 != 0 }!
    precondition(Double(start) / rate < 0.7, "\\(name): the first sound came after \\(Double(start) / rate) s")
    // The tone cannot step further than this, and passes zero in one frame.
    let greatest = Float(1.05 * .pi * hertz / rate)
    var gaps = 0, silent = 0, jumps = 0
    for frame in (start + 48)..<heard.count {
        silent = heard[frame] == 0 ? silent + 1 : 0
        if silent == 8 { gaps += 1 }
        if abs(heard[frame] - heard[frame - 1]) > greatest { jumps += 1 }
    }
    if stall > 0 {
        precondition(gaps == 1 && jumps <= 2, "\\(name): \\(gaps) gaps, \\(jumps) jumps")
    } else {
        precondition(gaps == 0 && jumps == 0, "\\(name): \\(gaps) gaps, \\(jumps) jumps")
    }
    // In frames of the output the tone is lower by what the output is faster.
    var rises: [Double] = []
    for frame in (heard.count - Int(4 * rate))..<heard.count where heard[frame - 1] < 0 && heard[frame] >= 0 {
        rises.append(Double(frame) - Double(heard[frame] / (heard[frame] - heard[frame - 1])))
    }
    let pitch = Double(rises.count - 1) / (rises.last! - rises.first!) * rate / hertz
    if stall == 0 { precondition(abs(pitch * (1 + shift) - 1) < 0.0002, "\\(name): the tone is at \\(pitch) of its pitch") }
    print("MONITOR \\(name): \\(pitch)")
}
print("LINUX_MONITOR_PASS")
`)
  const sources = ['Program', 'AudioFailure', ...['AudioFormat', 'Resampler', 'AudioEngine', 'MonitorNode'].map(name => `linux/${name}`)]
  console.log(runSwift([main, ...sourcePaths(sources)], join(root, 'monitor')))
} finally { await rm(root, { recursive: true, force: true }) }

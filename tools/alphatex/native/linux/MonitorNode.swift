import Foundation

// The greatest of the recent values: it follows a rise at once and forgets it
// within seconds.
private struct Peak {
    private static let release = 10.0
    private(set) var value = 0.0
    mutating func add(_ new: Double, after seconds: Double) {
        value = max(new, value + (new - value) * min(1, seconds / Self.release))
    }
}

// Plays what an input records. The two devices keep their own clocks, so the
// source is read a little faster or slower to hold the time from recording a
// frame to hearing it: a correction of at most half a percent, too small to
// hear. How long that has to be is measured, because blocks arrive as unevenly
// as each driver makes them: the longest wait for a new block and the longest
// queue of the output must fit into it. The length of the queue here says
// little, because it jumps with every block.
final class MonitorNode: AVAudioNode {
    private static let half = 16, greatestCorrection = 0.005
    private static let gain = 6e-5 // correction for each source frame of lateness
    // Seconds: how long the devices are measured before the first sound, how
    // fast the lateness is followed, and what is kept beyond the measured time.
    private static let listening = 0.5, settling = 0.17, reserve = 0.001
    private static let longest = 1.0 // seconds kept for an output that stands still
    private let lock = NSLock()
    private let channels: Int, sourceRate: Double
    private let table: [Float], ratio: Double
    private var queue: [[Float]], position = Double(MonitorNode.half) // of the next output frame, in the queue
    private var output: AVAudioPCMBuffer?
    private var recorded: UInt64? // when the end of the queue was recorded
    private var wait = Peak(), lead = Peak(), measuredSince: UInt64?
    private var playing = false, late = 0.0

    init(_ format: AVAudioFormat, outputRate: Double) {
        channels = Int(format.channelCount); sourceRate = format.sampleRate; ratio = format.sampleRate / outputRate
        table = Resampler.weights(half: Self.half, cutoff: min(1, outputRate / format.sampleRate) * 0.9)
        queue = Array(repeating: [Float](repeating: 0, count: Self.half), count: channels)
    }
    override func connect(_ format: AVAudioFormat) throws {
        guard let playback = engine?.outputNode.playback, Int(format.channelCount) == channels, format.sampleRate == sourceRate,
              let outputFormat = AVAudioFormat(standardFormatWithSampleRate: playback.rate, channels: format.channelCount),
              let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: UInt32(playback.period)) else {
            throw AudioFailure("monitor output has no usable audio stream")
        }
        lock.withLock { self.output = output }
    }
    // Frames that wait to be played.
    var queued: Double { Double(queue[0].count) - position }
    private static func seconds(from start: UInt64, to end: UInt64) -> Double { Double(Int64(bitPattern: end &- start)) / 1e9 }
    // `host` is when the first of the frames was recorded.
    func append(_ samples: UnsafePointer<UnsafeMutablePointer<Float>>, frames: Int, host: UInt64) {
        lock.withLock {
            let length = Double(frames) / sourceRate
            if let recorded { wait.add(Self.seconds(from: recorded, to: HostClock.now()), after: length) }
            recorded = host + UInt64(length * 1e9)
            for channel in 0..<channels { queue[channel].append(contentsOf: UnsafeBufferPointer(start: samples[channel], count: frames)) }
            discard(max(0, Int(queued - Self.longest * sourceRate)))
        }
    }
    private func discard(_ frames: Int) {
        for channel in 0..<channels { queue[channel].removeFirst(frames) }
    }
    override func render(_ block: RenderBlock) {
        lock.withLock {
            guard let output, let samples = output.floatChannelData, let recorded else { return }
            let length = Double(block.frames) / block.rate
            lead.add(Self.seconds(from: HostClock.now(), to: block.host), after: length)
            let since = measuredSince ?? block.host
            measuredSince = since
            let needed = Double(block.frames) * ratio * (1 + Self.greatestCorrection) + Double(Self.half) + 1
            let held = needed + (wait.value + lead.value + Self.reserve) * sourceRate
            let age = Self.seconds(from: recorded, to: block.host) * sourceRate + queued
            // An output that stood still leaves sound that is too old to catch up.
            if age > 2 * held { playing = false }
            if !playing {
                let excess = Int(max(0, age - held))
                guard Self.seconds(from: since, to: block.host) >= Self.listening, age >= held, queued - Double(excess) >= needed else { return }
                discard(excess)
                playing = true; late = 0
            } else {
                guard queued >= needed else { playing = false; return }
                late += (age - held - late) * min(1, length / Self.settling)
            }
            let correction = max(-Self.greatestCorrection, min(Self.greatestCorrection, late * Self.gain))
            let step = ratio * (1 + correction), width = 2 * Self.half
            table.withUnsafeBufferPointer { weights in
                for frame in 0..<block.frames {
                    let at = position + Double(frame) * step, whole = Int(at), phase = (at - Double(whole)) * Double(Resampler.phases)
                    let row = min(Int(phase), Resampler.phases - 1), blend = Float(phase - Double(row))
                    let low = weights.baseAddress! + row * width, high = low + width, start = whole - Self.half + 1
                    for channel in 0..<channels {
                        queue[channel].withUnsafeBufferPointer { source in
                            var sum: Float = 0
                            for tap in 0..<width { sum += source[start + tap] * (low[tap] + (high[tap] - low[tap]) * blend) }
                            samples[channel][frame] = sum
                        }
                    }
                }
            }
            position += Double(block.frames) * step
            let used = Int(position) - Self.half
            if used > 0 { discard(used); position -= Double(used) }
            block.add(samples, channels: channels, at: 0, frames: block.frames)
        }
    }
}

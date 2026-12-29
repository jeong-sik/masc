import Foundation

// Plays what an input records. The two devices keep their own clocks, so the
// source is read a little faster or slower to hold the queue between them at
// its target: a correction of at most half a percent, too small to hear.
final class MonitorNode: AVAudioNode {
    private static let half = 16, greatestCorrection = 0.005
    private let lock = NSLock()
    private let channels: Int, sourceRate: Double
    private let target: Double // queued source frames to hold
    private let table: [Float], ratio: Double
    private var queue: [[Float]], position = Double(MonitorNode.half) // of the next output frame, in the queue
    private var output: AVAudioPCMBuffer?
    private var playing = false, smoothed: Double

    // `block` is how many frames arrive at a time.
    init(_ format: AVAudioFormat, block: Int, outputRate: Double, outputBlock: Int) {
        channels = Int(format.channelCount); sourceRate = format.sampleRate; ratio = format.sampleRate / outputRate
        target = Double(block) + Double(outputBlock) * ratio + Double(Self.half)
        smoothed = target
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
    private var queued: Double { Double(queue[0].count) - position }
    func append(_ samples: UnsafePointer<UnsafeMutablePointer<Float>>, frames: Int) {
        lock.withLock {
            for channel in 0..<channels { queue[channel].append(contentsOf: UnsafeBufferPointer(start: samples[channel], count: frames)) }
            // An output that stood still leaves a queue that would be heard as delay.
            if queued > target * 4 { discard(Int(queued - target)); smoothed = target }
        }
    }
    private func discard(_ frames: Int) {
        for channel in 0..<channels { queue[channel].removeFirst(frames) }
    }
    override func render(_ block: RenderBlock) {
        lock.withLock {
            guard let output, let samples = output.floatChannelData else { return }
            let needed = Double(block.frames) * ratio * (1 + Self.greatestCorrection) + Double(Self.half) + 1
            if !playing { guard queued >= target else { return }; playing = true; smoothed = target }
            guard queued >= needed else { playing = false; return }
            smoothed += (queued - smoothed) * 0.05
            let correction = max(-Self.greatestCorrection, min(Self.greatestCorrection, (smoothed - target) / target * 0.05))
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

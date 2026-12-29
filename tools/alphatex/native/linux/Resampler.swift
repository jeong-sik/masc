import Foundation

// Sample-rate conversion with a windowed sinc (Kaiser). Output frame n is the
// source at exactly n * from / to: there is no delay to correct, and a source
// of N frames gives ceil(N * to / from) frames. The source is silent outside
// its frames.
final class Resampler {
    static let phases = 512
    private static let zeroCrossings = 64, kaiserBeta = 9.0
    // Keeps the transition band below the lower of the two Nyquist limits.
    private static let passband = 0.95
    // The weights grow with the ratio, and the rate comes from a file. This is
    // 768 kHz to 8 kHz, whose weights take 27 MB.
    static let greatestReduction = 96.0
    let channels: Int
    private let from: UInt64, to: UInt64
    private let half: Int // source frames on each side of an output frame
    private let table: [Float] // (phases + 1) rows of 2 * half weights
    private var history: [[Float]] // per channel, source frames from `first` on
    private var first: Int64
    private(set) var produced: UInt64 = 0
    private var received: Int64 = 0, ended = false

    init(from: Double, to: Double, channels: Int) throws {
        guard from >= 1, to >= 1, from == from.rounded(), to == to.rounded(), from <= Double(UInt32.max), to <= Double(UInt32.max), channels > 0 else {
            throw AudioFailure("sample-rate conversion needs whole rates")
        }
        guard from <= to * Self.greatestReduction else {
            throw AudioFailure("cannot convert \(UInt64(from)) Hz to \(UInt64(to)) Hz: the source rate is more than \(Int(Self.greatestReduction)) times the output rate")
        }
        self.channels = channels; self.from = UInt64(from); self.to = UInt64(to)
        let cutoff = from == to ? 1 : min(1, to / from) * Self.passband
        half = from == to ? 1 : Int((Double(Self.zeroCrossings) / cutoff).rounded(.up))
        table = from == to ? [] : Self.weights(half: half, cutoff: cutoff)
        (first, history) = Self.silence(half, channels)
    }
    // The same conversion for another source, without computing its weights again.
    private init(_ other: Resampler) {
        channels = other.channels; from = other.from; to = other.to; half = other.half; table = other.table
        (first, history) = Self.silence(half, channels)
    }
    func restarted() -> Resampler { Resampler(self) }
    // What stands before the first source frame.
    private static func silence(_ half: Int, _ channels: Int) -> (Int64, [[Float]]) {
        (-Int64(half), Array(repeating: [Float](repeating: 0, count: half), count: channels))
    }
    // (phases + 1) rows of 2 * half weights, for a sinc that ends at `cutoff`.
    static func weights(half: Int, cutoff: Double) -> [Float] {
        func bessel(_ x: Double) -> Double {
            var sum = 1.0, term = 1.0, k = 1.0
            while term > sum * 1e-12 { term *= (x / (2 * k)) * (x / (2 * k)); sum += term; k += 1 }
            return sum
        }
        let scale = bessel(kaiserBeta), width = 2 * half
        var rows = [Float](repeating: 0, count: (phases + 1) * width)
        for phase in 0...phases {
            let fraction = Double(phase) / Double(phases)
            var row = (0..<width).map { tap -> Double in
                let x = Double(tap - half + 1) - fraction, edge = x / Double(half)
                guard abs(edge) < 1 else { return 0 }
                let angle = Double.pi * x * cutoff
                return (x == 0 ? cutoff : cutoff * sin(angle) / angle) * bessel(kaiserBeta * (1 - edge * edge).squareRoot()) / scale
            }
            // Every phase passes a constant unchanged.
            let total = row.reduce(0, +)
            for tap in 0..<width { row[tap] /= total; rows[phase * width + tap] = Float(row[tap]) }
        }
        return rows
    }
    func append(_ source: UnsafePointer<UnsafeMutablePointer<Float>>, frames: Int) {
        precondition(!ended, "the resampler source has ended")
        for channel in 0..<channels { history[channel].append(contentsOf: UnsafeBufferPointer(start: source[channel], count: frames)) }
        received += Int64(frames)
    }
    func end() {
        guard !ended else { return }
        ended = true
        for channel in 0..<channels { history[channel].append(contentsOf: repeatElement(0, count: half + 1)) }
    }
    // Source frames still needed before `frames` more can be produced.
    func needed(for frames: Int) -> Int {
        guard !ended, frames > 0 else { return 0 }
        let last = (UInt64(produced) + UInt64(frames) - 1).multipliedFullWidth(by: from)
        let index = Int64(to.dividingFullWidth(last).quotient)
        return Int(max(0, index + Int64(from == to ? 0 : half) + 1 - received))
    }
    // Frames written; fewer than asked for when the source has to supply more
    // or has ended.
    func read(into target: UnsafePointer<UnsafeMutablePointer<Float>>, at offset: Int = 0, frames: Int) -> Int {
        var count = 0
        let width = 2 * half
        while count < frames {
            let (whole, part) = to.dividingFullWidth(produced.multipliedFullWidth(by: from)), index = Int64(whole)
            if ended && index >= received { break }
            if from == to {
                guard index < received else { break }
                for channel in 0..<channels { target[channel][offset + count] = history[channel][Int(index - first)] }
            } else {
                let start = Int(index - Int64(half) + 1 - first)
                guard start + width <= history[0].count else { break }
                let phase = Float(Double(part) / Double(to) * Double(Self.phases)), row = min(Int(phase), Self.phases - 1), blend = phase - Float(row)
                table.withUnsafeBufferPointer { weights in
                    let low = weights.baseAddress! + row * width, high = low + width
                    for channel in 0..<channels {
                        history[channel].withUnsafeBufferPointer { samples in
                            var sum: Float = 0
                            for tap in 0..<width { sum += samples[start + tap] * (low[tap] + (high[tap] - low[tap]) * blend) }
                            target[channel][offset + count] = sum
                        }
                    }
                }
            }
            count += 1; produced += 1
        }
        discard()
        return count
    }
    // Releases source frames that no later output frame reaches.
    private func discard() {
        let next = Int64(to.dividingFullWidth(produced.multipliedFullWidth(by: from)).quotient) - Int64(half) + 1
        let count = min(Int(next - first), history[0].count)
        guard count > 4096 else { return }
        for channel in 0..<channels { history[channel].removeFirst(count) }
        first += Int64(count)
    }
}

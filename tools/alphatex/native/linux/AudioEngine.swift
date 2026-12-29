import Foundation

// The part of AVAudioEngine that the music programs use: sources that play
// into one mixer, and one output device whose thread pulls them.
extension Notification.Name {
    static let AVAudioEngineConfigurationChange = Notification.Name("AVAudioEngineConfigurationChange")
}
func autoreleasepool<R>(invoking body: () throws -> R) rethrows -> R { try body() }
// Host time is nanoseconds of CLOCK_MONOTONIC here.
func AudioConvertHostTimeToNanos(_ host: UInt64) -> UInt64 { host }

final class AVAudioTime {
    let hostTime: UInt64, sampleTime: AVAudioFramePosition, sampleRate: Double
    let isHostTimeValid: Bool, isSampleTimeValid: Bool
    init(hostTime: UInt64) {
        self.hostTime = hostTime; sampleTime = 0; sampleRate = 0; isHostTimeValid = true; isSampleTimeValid = false
    }
    init(sampleTime: AVAudioFramePosition, atRate rate: Double) {
        hostTime = 0; self.sampleTime = sampleTime; sampleRate = rate; isHostTimeValid = false; isSampleTimeValid = true
    }
    init(hostTime: UInt64, sampleTime: AVAudioFramePosition, atRate rate: Double) {
        self.hostTime = hostTime; self.sampleTime = sampleTime; sampleRate = rate; isHostTimeValid = true; isSampleTimeValid = true
    }
    static func seconds(forHostTime host: UInt64) -> Double { Double(host) / 1e9 }
    static func hostTime(forSeconds seconds: Double) -> UInt64 { UInt64((seconds * 1e9).rounded()) }
}

// One block that the output thread is filling.
struct RenderBlock {
    let mix: UnsafePointer<UnsafeMutablePointer<Float>>
    let channels: Int, frames: Int, rate: Double
    let start: Int64 // its first frame on the timeline of the device
    let host: UInt64 // when that frame is heard
    func hostTime(after frames: Double) -> UInt64 { host + UInt64(max(0, frames) / rate * 1e9) }
    func frame(at time: UInt64) -> Int64 { start + Int64((Double(Int64(bitPattern: time &- host)) / 1e9 * rate).rounded()) }
    // Mono plays on every output channel; wider sources keep their channels.
    func add(_ source: UnsafePointer<UnsafeMutablePointer<Float>>, channels sources: Int, at offset: Int, frames: Int) {
        for channel in 0..<channels where sources == 1 || channel < sources {
            let from = source[sources == 1 ? 0 : channel], to = mix[channel] + offset
            for frame in 0..<frames { to[frame] += from[frame] }
        }
    }
}

// Tells when a frame of the device is heard. A reading is late by as long as
// its thread was held up, so the earliest of the recent ones counts.
private struct DeviceClock {
    private static let readings = 32
    let rate: Double
    private var origins: [Int64] = [] // when frame 0 was heard, by each reading
    init(rate: Double) { self.rate = rate }
    mutating func read(_ host: UInt64, at frame: Int64) -> UInt64 {
        let elapsed = Int64((Double(frame) / rate * 1e9).rounded())
        if origins.count == Self.readings { origins.removeFirst() }
        origins.append(Int64(host) - elapsed)
        return UInt64(origins.min()! + elapsed)
    }
}

class AVAudioNode {
    fileprivate(set) weak var engine: AVAudioEngine?
    // nil while the engine is not rendering.
    var lastRenderTime: AVAudioTime? { engine?.lastRender }
    func connect(_ format: AVAudioFormat) throws {}
    func render(_ block: RenderBlock) {}
    // The device played nothing for a while; time went on.
    // `frames` from `start` on were not heard.
    fileprivate func skip(_ frames: Int, from start: Int64, rate: Double) {}
}
final class AVAudioMixerNode: AVAudioNode {}
final class AVAudioOutputNode: AVAudioNode {
    var playback: AlsaPlayback?
    // Block host times already include the queue of the device.
    let presentationLatency = 0.0
    func outputFormat(forBus: Int) -> AVAudioFormat {
        guard let playback, let format = AVAudioFormat(standardFormatWithSampleRate: playback.rate, channels: UInt32(playback.channels)) else {
            preconditionFailure("the audio output is selected before its format is read")
        }
        return format
    }
}

// `render` fills the two channels for a host time and returns whether they
// are silent. The engine always asks for stereo, so `refused` is never called.
final class AVAudioSourceNode: AVAudioNode {
    fileprivate let fill: (Int, UInt64?, UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>) -> Bool
    private var buffer: AVAudioPCMBuffer?
    fileprivate init(_ fill: @escaping (Int, UInt64?, UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>) -> Bool) { self.fill = fill }
    override func connect(_ format: AVAudioFormat) throws {
        guard let playback = engine?.outputNode.playback, format.sampleRate == playback.rate, format.channelCount == 2,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(playback.period)) else {
            throw AudioFailure("a live source plays stereo at the output rate")
        }
        self.buffer = buffer
    }
    override func render(_ block: RenderBlock) {
        guard let samples = buffer?.floatChannelData, !fill(block.frames, block.host, samples[0], samples[1]) else { return }
        block.add(samples, channels: 2, at: 0, frames: block.frames)
    }
}
func stereoSource(_ format: AVAudioFormat, refused: @escaping (Int) -> Void,
                  render: @escaping (Int, UInt64?, UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>) -> Bool) -> AVAudioSourceNode {
    AVAudioSourceNode(render)
}

struct AVAudioPlayerNodeBufferOptions: OptionSet {
    let rawValue: Int
    static let loops = Self(rawValue: 1), interruptsAtLoop = Self(rawValue: 2)
}
enum AVAudioPlayerNodeCompletionCallbackType { case dataConsumed, dataPlayedBack }

// Plays scheduled buffers one after another on its own timeline, which begins
// at the first frame it is heard and counts frames of the source rate.
final class AVAudioPlayerNode: AVAudioNode {
    private struct Item {
        let buffer: AVAudioPCMBuffer, start: AVAudioFramePosition?, options: AVAudioPlayerNodeBufferOptions
        let callback: AVAudioPlayerNodeCompletionCallbackType, finished: ((AVAudioPlayerNodeCompletionCallbackType) -> Void)?
    }
    private static let callbacks = DispatchQueue(label: "music.audio.completions", qos: .userInitiated)
    // Held by the output thread while it renders this node; the programs hold
    // it only to change these fields.
    private let lock = NSLock()
    private var format: AVAudioFormat?, resampler: Resampler?, source: AVAudioPCMBuffer?, output: AVAudioPCMBuffer?
    private var items: [Item] = [], itemOffset = 0
    private var pulled: AVAudioFramePosition = 0 // source frames given to the resampler
    // A start time becomes a frame of the device once, so that sounds which
    // follow each other stay together however far the two clocks drift.
    private var playing = false, begun = false, startHost: UInt64?, startFrame: Int64?
    private var rendered: Double? // source position of the last block

    var isPlaying: Bool { lock.withLock { playing } }
    override func connect(_ format: AVAudioFormat) throws {
        guard let playback = engine?.outputNode.playback, let outputFormat = AVAudioFormat(standardFormatWithSampleRate: playback.rate, channels: format.channelCount),
              let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: UInt32(playback.period)),
              let source = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024) else { throw AudioFailure("cannot allocate audio player buffers") }
        let resampler = try Resampler(from: format.sampleRate, to: playback.rate, channels: Int(format.channelCount))
        lock.withLock { self.format = format; self.output = output; self.source = source; self.resampler = resampler }
    }
    func scheduleBuffer(_ buffer: AVAudioPCMBuffer, at when: AVAudioTime? = nil, options: AVAudioPlayerNodeBufferOptions = [],
                        completionCallbackType: AVAudioPlayerNodeCompletionCallbackType = .dataConsumed,
                        completionHandler: ((AVAudioPlayerNodeCompletionCallbackType) -> Void)? = nil) {
        precondition(buffer.frameLength > 0, "an audio player buffer needs frames")
        lock.withLock {
            precondition(buffer.format == format, "an audio player buffer has the format of its connection")
            items.append(Item(buffer: buffer, start: when.map(\.sampleTime), options: options, callback: completionCallbackType, finished: completionHandler))
        }
    }
    func prepare(withFrameCount: AVAudioFrameCount) {}
    func play(at when: AVAudioTime? = nil) {
        lock.withLock { playing = true; if !begun { startHost = when?.hostTime; startFrame = nil } }
    }
    func pause() { lock.withLock { playing = false } }
    // Ends the timeline. The buffers it had left are released without a call:
    // each owner has already moved on to its next generation.
    func stop() {
        lock.withLock {
            playing = false; begun = false; startHost = nil; startFrame = nil; rendered = nil
            items.removeAll(); itemOffset = 0; pulled = 0; resampler = resampler?.restarted()
        }
    }
    // The timeline position of the block that `lastRenderTime` belongs to.
    func playerTime(forNodeTime: AVAudioTime) -> AVAudioTime? {
        lock.withLock {
            guard playing, let rendered, let format else { return nil }
            return AVAudioTime(sampleTime: AVAudioFramePosition(rendered), atRate: format.sampleRate)
        }
    }

    override func render(_ block: RenderBlock) {
        lock.withLock {
            guard playing, let format, let resampler, let output, let samples = output.floatChannelData else { return }
            var offset = 0
            if !begun {
                if let startHost { startFrame = block.frame(at: startHost); self.startHost = nil }
                offset = Int(max(0, (startFrame ?? block.start) - block.start))
                guard offset < block.frames else { return }
                begun = true
            }
            rendered = Double(resampler.produced) * format.sampleRate / block.rate
            // Some drivers know their position only to within a block, so a
            // buffer counts as heard one block later than they say.
            let frames = block.frames - offset, first = Double(offset + block.frames) - Double(resampler.produced)
            pull(resampler.needed(for: frames)) { end in block.hostTime(after: Double(end) / format.sampleRate * block.rate + first) }
            _ = resampler.read(into: samples, frames: frames)
            block.add(samples, channels: Int(format.channelCount), at: offset, frames: frames)
        }
    }
    fileprivate override func skip(_ frames: Int, from start: Int64, rate: Double) {
        lock.withLock {
            guard playing, let resampler, let output, let samples = output.floatChannelData else { return }
            var left = frames
            if !begun {
                guard let startFrame, startFrame < start + Int64(frames) else { return }
                left -= Int(max(0, startFrame - start)); begun = true
            }
            while left > 0 {
                let count = min(left, Int(output.frameCapacity)), now = HostClock.now()
                pull(resampler.needed(for: count)) { _ in now }
                left -= resampler.read(into: samples, frames: count)
            }
        }
    }
    // Moves `count` source frames into the resampler: the scheduled buffers,
    // and silence where there is none. `heard` names when a frame is heard.
    private func pull(_ count: Int, heard: (AVAudioFramePosition) -> UInt64) {
        guard let source, let target = source.floatChannelData, let resampler, let format else { return }
        let channels = Int(format.channelCount)
        var left = count
        while left > 0 {
            var frames = min(left, Int(source.frameCapacity))
            if let item = items.first, (item.start ?? pulled) <= pulled || itemOffset > 0, let samples = item.buffer.floatChannelData {
                frames = min(frames, Int(item.buffer.frameLength) - itemOffset)
                for channel in 0..<channels { target[channel].update(from: samples[channel] + itemOffset, count: frames) }
                itemOffset += frames
            } else {
                if let start = items.first?.start { frames = Int(min(Int64(frames), start - pulled)) }
                for channel in 0..<channels { target[channel].update(repeating: 0, count: frames) }
            }
            resampler.append(target, frames: frames)
            pulled += Int64(frames); left -= frames
            advance(heard)
        }
    }
    private func advance(_ heard: (AVAudioFramePosition) -> UInt64) {
        guard let item = items.first, itemOffset == Int(item.buffer.frameLength) else { return }
        itemOffset = 0
        // A loop repeats until a buffer that may interrupt it is waiting.
        if item.options.contains(.loops), !(items.count > 1 && items[1].options.contains(.interruptsAtLoop)) { return }
        items.removeFirst()
        guard let finished = item.finished else { return }
        switch item.callback {
        case .dataConsumed: Self.callbacks.async { finished(.dataConsumed) }
        case .dataPlayedBack: Self.callbacks.asyncAfter(deadline: DispatchTime(uptimeNanoseconds: heard(pulled))) { finished(.dataPlayedBack) }
        }
    }
}

final class AVAudioEngine {
    let outputNode = AVAudioOutputNode(), mainMixerNode = AVAudioMixerNode()
    private final class Run { let lock = NSLock(), ended = DispatchSemaphore(value: 0); var cancelled = false }
    private let lock = NSLock()
    private var sources: [AVAudioNode] = [], observers: [Int: (UInt64) -> Void] = [:], nextObserver = 0
    private var run: Run?, render: AVAudioTime?
    var isRunning: Bool { lock.withLock { run != nil } }
    fileprivate var lastRender: AVAudioTime? { lock.withLock { run == nil ? nil : render } }
    init() { outputNode.engine = self; mainMixerNode.engine = self }
    // The output thread can hold the last reference, so this does not wait for it.
    deinit { run.map(Self.cancel) }

    func attach(_ node: AVAudioNode) { node.engine = self }
    fileprivate func connect(_ source: AVAudioNode, _ format: AVAudioFormat) throws {
        try source.connect(format)
        lock.withLock { sources.append(source) }
    }
    // `observer` runs on the output thread after each block is written, with
    // the host time of that block.
    fileprivate func observe(_ observer: @escaping (UInt64) -> Void) -> Int {
        lock.withLock { nextObserver += 1; observers[nextObserver] = observer; return nextObserver }
    }
    fileprivate func forget(_ observer: Int) { lock.withLock { observers[observer] = nil } }

    func prepare() {}
    func start() throws {
        guard !isRunning else { return }
        guard let playback = outputNode.playback else { throw AudioFailure("no audio output is selected") }
        try playback.prepare()
        let run = Run()
        lock.withLock { self.run = run; render = nil }
        let thread = Thread { [weak self] in
            var failure: Error?
            do { try AVAudioEngine.play(playback, run) { self } } catch { failure = error }
            // `stop` may be waiting on the thread that receives the notification.
            run.ended.signal()
            guard let failure, let self, self.lock.withLock({ () -> Bool in
                guard self.run === run else { return false }
                self.run = nil
                return true
            }) else { return }
            report(String(describing: failure))
            NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: self)
        }
        thread.name = "audio-output"
        thread.start()
    }
    func pause() { stop() }
    // Returns after the output thread has ended; nothing is heard after it.
    func stop() {
        guard let run = lock.withLock({ () -> Run? in defer { self.run = nil }; return self.run }) else { return }
        Self.cancel(run)
        run.ended.wait()
        outputNode.playback?.drop()
    }

    private static func cancel(_ run: Run) { run.lock.withLock { run.cancelled = true } }
    private static func play(_ playback: AlsaPlayback, _ run: Run, _ engine: () -> AVAudioEngine?) throws {
        let frames = playback.period, channels = playback.channels
        guard let format = AVAudioFormat(standardFormatWithSampleRate: playback.rate, channels: UInt32(channels)),
              let mix = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(frames)), let samples = mix.floatChannelData else {
            throw AudioFailure("cannot allocate the audio output mix")
        }
        let silence = [Float](repeating: 0, count: frames * channels)
        var interleaved = silence
        // When the block after the last rendered one is due. A device that ran
        // dry goes on at another time, and the sources have to meet it there;
        // a block it lost counts as heard.
        var next: UInt64?, resumed = false
        var clock = DeviceClock(rate: playback.rate), start: Int64 = 0
        while !run.lock.withLock({ run.cancelled }) {
            switch try playback.waitForPeriod() {
            case .waiting: continue
            case .broken: try playback.prepare(); resumed = true; continue
            case .ready: break
            }
            guard let engine = engine() else { return }
            let reading = playback.nextHostTime()
            let (sources, observers) = engine.lock.withLock { (engine.sources, Array(engine.observers.values)) }
            if resumed, let next {
                let late = Int(((Double(reading) - Double(next)) * playback.rate / 1e9).rounded())
                // A computer that wakes up finds sound that was never heard.
                guard late >= 0 else {
                    // Less than a period does not fill the queue, and only a
                    // full one starts the device by itself.
                    if try playback.write(silence, frames: min(-late, frames)) { try playback.start() } else { try playback.prepare() }
                    continue
                }
                for source in sources { source.skip(late, from: start, rate: playback.rate) }
                start += Int64(late)
            }
            resumed = false
            let host = clock.read(reading, at: start)
            for channel in 0..<channels { samples[channel].update(repeating: 0, count: frames) }
            let block = RenderBlock(mix: samples, channels: channels, frames: frames, rate: playback.rate, start: start, host: host)
            for source in sources { source.render(block) }
            for channel in 0..<channels {
                for frame in 0..<frames { interleaved[frame * channels + channel] = max(-1, min(1, samples[channel][frame])) }
            }
            next = block.hostTime(after: Double(frames)); start += Int64(frames)
            guard try playback.write(interleaved, frames: frames) else { try playback.prepare(); resumed = true; continue }
            engine.lock.withLock { engine.render = AVAudioTime(hostTime: host) }
            for observer in observers { observer(host) }
        }
    }
}

// The edges CoreAudioDevice.swift has for two macOS editions.
func connect(_ engine: AVAudioEngine, _ source: AVAudioNode, to destination: AVAudioNode, format: AVAudioFormat?) throws {
    guard let format else { throw AudioFailure("an audio source needs a format") }
    try engine.connect(source, format)
}
func play(_ player: AVAudioPlayerNode, at when: AVAudioTime? = nil) throws { player.play(at: when) }
func maximumFramesToRender(_ node: AVAudioOutputNode) -> AVAudioFrameCount { UInt32(node.playback?.period ?? 0) }

struct AURenderFlags: OptionSet {
    let rawValue: Int
    static let unitRenderAction_PostRender = Self(rawValue: 1), unitRenderAction_PostRenderError = Self(rawValue: 2)
}
struct AudioTimeStamp {
    struct Flags: OptionSet { let rawValue: Int; static let hostTimeValid = Self(rawValue: 1) }
    var mHostTime: UInt64, mFlags = Flags.hostTimeValid
}
typealias AURenderObserver = (AURenderFlags, UnsafePointer<AudioTimeStamp>, AVAudioFrameCount, Int) -> Void
func addRenderObserver(_ node: AVAudioMixerNode, _ observer: @escaping AURenderObserver) -> Int {
    node.engine?.observe { host in
        withUnsafePointer(to: AudioTimeStamp(mHostTime: host)) { observer(.unitRenderAction_PostRender, $0, 0, 0) }
    } ?? 0
}
func removeRenderObserver(_ node: AVAudioMixerNode, _ token: Int) { node.engine?.forget(token) }

// Pulls source buffers through a sample-rate and channel conversion.
// `channelMap` names the source channel of each output channel, or -1.
final class SampleConverter {
    private let resampler: Resampler, channelMap: [Int], converted: AVAudioFormat
    init(from source: AVAudioFormat, to target: AVAudioFormat, channelMap: [Int]) throws {
        guard channelMap.count == Int(target.channelCount), channelMap.allSatisfy({ (-1..<Int(source.channelCount)).contains($0) }),
              let converted = AVAudioFormat(standardFormatWithSampleRate: target.sampleRate, channels: source.channelCount) else {
            throw AudioFailure("unsupported WAV export sample conversion")
        }
        resampler = try Resampler(from: source.sampleRate, to: target.sampleRate, channels: Int(source.channelCount))
        self.channelMap = channelMap; self.converted = converted
    }
    // Fills `output` and returns whether the source has ended. `next` supplies
    // up to the requested frames, or nil after its last.
    func read(into output: AVAudioPCMBuffer, _ next: (AVAudioFrameCount) throws -> AVAudioPCMBuffer?) throws -> Bool {
        let frames = Int(output.frameCapacity)
        guard let scratch = AVAudioPCMBuffer(pcmFormat: converted, frameCapacity: output.frameCapacity),
              let samples = scratch.floatChannelData, let target = output.floatChannelData else { throw AudioFailure("cannot allocate WAV conversion buffer") }
        while case let needed = resampler.needed(for: frames), needed > 0 {
            if let buffer = try next(AVAudioFrameCount(needed)), let source = buffer.floatChannelData { resampler.append(source, frames: Int(buffer.frameLength)) }
            else { resampler.end() }
        }
        let count = resampler.read(into: samples, frames: frames)
        for (channel, source) in channelMap.enumerated() {
            if source < 0 { target[channel].update(repeating: 0, count: count) } else { target[channel].update(from: samples[source], count: count) }
        }
        output.frameLength = AVAudioFrameCount(count)
        return count < frames
    }
}

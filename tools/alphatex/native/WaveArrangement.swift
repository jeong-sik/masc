// Two reusable source-rate buffers per voice bound decoded storage independently
// of duration/repetition. Disk streaming uses 64 KiB per channel, rounded up to
// an output render quantum, so refill IO need not finish within one render call.
import Foundation
import AVFoundation
import CoreAudio
import CryptoKit

// macOS 27 puts a node's audio unit behind a borrowing closure and lets
// connecting, tapping and playing report failure. Each Mac compiles these
// sources at install. An SDK before macOS 27 (its AVFAudio module version is
// below 794) or an older running system keeps the earlier calls, which act on
// the same device and unit.
private func deviceID(of node: AVAudioNode) -> AudioDeviceID {
#if canImport(AVFAudio, _version: 794)
    if #available(macOS 27.0, *) { return node.withAUAudioUnit { $0.deviceID } }
    else { return node.auAudioUnit.deviceID }
#else
    return node.auAudioUnit.deviceID
#endif
}

private func setDevice(_ device: AudioDeviceID, of node: AVAudioNode) throws {
#if canImport(AVFAudio, _version: 794)
    if #available(macOS 27.0, *) { try node.withAUAudioUnit { try $0.setDeviceID(device) } }
    else { try node.auAudioUnit.setDeviceID(device) }
#else
    try node.auAudioUnit.setDeviceID(device)
#endif
}

private func maximumFramesToRender(_ node: AVAudioNode) -> AUAudioFrameCount {
#if canImport(AVFAudio, _version: 794)
    if #available(macOS 27.0, *) { return node.withAUAudioUnit { $0.maximumFramesToRender } }
    else { return node.auAudioUnit.maximumFramesToRender }
#else
    return node.auAudioUnit.maximumFramesToRender
#endif
}

private func addRenderObserver(_ node: AVAudioNode, _ observer: @escaping AURenderObserver) -> Int {
#if canImport(AVFAudio, _version: 794)
    if #available(macOS 27.0, *) { return node.withAUAudioUnit { $0.token(byAddingRenderObserver: observer) } }
    else { return node.auAudioUnit.token(byAddingRenderObserver: observer) }
#else
    return node.auAudioUnit.token(byAddingRenderObserver: observer)
#endif
}

private func removeRenderObserver(_ node: AVAudioNode, _ token: Int) {
#if canImport(AVFAudio, _version: 794)
    if #available(macOS 27.0, *) { node.withAUAudioUnit { $0.removeRenderObserver(token) } }
    else { node.auAudioUnit.removeRenderObserver(token) }
#else
    node.auAudioUnit.removeRenderObserver(token)
#endif
}

private func connect(_ engine: AVAudioEngine, _ source: AVAudioNode, to destination: AVAudioNode,
                     format: AVAudioFormat?) throws {
#if canImport(AVFAudio, _version: 794)
    if #available(macOS 27.0, *) { try engine.connectNode(source, to: destination, format: format) }
    else { engine.connect(source, to: destination, format: format) }
#else
    engine.connect(source, to: destination, format: format)
#endif
}

private func play(_ player: AVAudioPlayerNode, at when: AVAudioTime) throws {
#if canImport(AVFAudio, _version: 794)
    if #available(macOS 27.0, *) { try player.playAudio(at: when) }
    else { player.play(at: when) }
#else
    player.play(at: when)
#endif
}

func audioChecked(_ value: OSStatus, _ operation: String) throws {
    if value != noErr { throw AudioFailure("\(operation): OSStatus \(value)") }
}
func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}
func deviceNumber(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> UInt32 {
    var key = address(selector), value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
    try audioChecked(AudioObjectGetPropertyData(object, &key, 0, nil, &size, &value), "read selected device property")
    return value
}
func deviceString(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> String {
    var key = address(selector), size = UInt32(MemoryLayout<UnsafeRawPointer?>.size), value: UnsafeRawPointer?
    try audioChecked(AudioObjectGetPropertyData(object, &key, 0, nil, &size, &value), "read selected device identity")
    guard let value else { throw AudioFailure("selected device identity is unavailable") }
    return Unmanaged<CFString>.fromOpaque(value).takeRetainedValue() as String
}
func outputChannels(_ object: AudioObjectID) throws -> Int {
    var key = address(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput), size: UInt32 = 0
    try audioChecked(AudioObjectGetPropertyDataSize(object, &key, 0, nil, &size), "read output configuration size")
    guard size >= MemoryLayout<AudioBufferList>.size else { throw AudioFailure("output configuration is unavailable") }
    let memory = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
    defer { memory.deallocate() }
    try audioChecked(AudioObjectGetPropertyData(object, &key, 0, nil, &size, memory), "read output configuration")
    return UnsafeMutableAudioBufferListPointer(memory.assumingMemoryBound(to: AudioBufferList.self)).reduce(0) { $0 + Int($1.mNumberChannels) }
}
struct OutputDevice {
    let object: AudioObjectID
    let uid: String
    let name: String
    let channels: Int
    var json: [String: Any] { ["id": uid, "name": name, "outputs": channels] }
    init(_ requested: String?) throws {
        var object = AudioObjectID(kAudioObjectUnknown)
        if let requested {
            var key = address(kAudioHardwarePropertyTranslateUIDToDevice), uid = requested as CFString
            var size = UInt32(MemoryLayout<AudioObjectID>.size)
            try withUnsafePointer(to: &uid) { pointer in
                try audioChecked(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &key,
                    UInt32(MemoryLayout<CFString>.size), pointer, &size, &object), "resolve selected output UID")
            }
        } else { object = try deviceNumber(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice) }
        guard object != kAudioObjectUnknown else { throw AudioFailure("selected audio output is unavailable") }
        self.object = object
        uid = try deviceString(object, kAudioDevicePropertyDeviceUID)
        name = try deviceString(object, kAudioObjectPropertyName)
        channels = try outputChannels(object)
        guard channels > 0, requested == nil || requested == uid else { throw AudioFailure("selected device has no matching audio output") }
    }
}
func audioEmit(_ value: [String: Any]) throws {
    var data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]); data.append(10)
    try FileHandle.standardOutput.write(contentsOf: data)
}
func report(_ value: String) { try? FileHandle.standardError.write(contentsOf: Data((value + "\n").utf8)) }
func futureHost(_ seconds: Double, from origin: UInt64) throws -> UInt64 {
    guard seconds.isFinite, seconds >= 0, seconds < AVAudioTime.seconds(forHostTime: UInt64.max - origin) else {
        throw AudioFailure("region exceeds the native host timestamp range")
    }
    let (result, overflow) = origin.addingReportingOverflow(AVAudioTime.hostTime(forSeconds: seconds))
    guard !overflow else { throw AudioFailure("region exceeds the native host timestamp range") }
    return result
}
struct Asset: Decodable {
    let id: String
    let path: String
    let sha256: String
    let sampleRate: Double
    let channels: AVAudioChannelCount
    let frames: AVAudioFramePosition
}
struct CaptureAudioChannel: Decodable {
    let input: AVAudioChannelCount
    let output: AVAudioChannelCount
}
struct CalibrationOutput: Decodable {
    let id: String
    let sampleRate: Double
    let bufferFrames: AVAudioFrameCount
    func validate(deviceUID: String, rate: Double, frames: AVAudioFrameCount) throws {
        guard !id.isEmpty, sampleRate.isFinite, sampleRate > 0, bufferFrames > 0,
              id == deviceUID, sampleRate == rate, bufferFrames == frames else {
            throw AudioFailure("calibration output device, sample rate or hardware buffer size changed; remeasure or choose a manual offset")
        }
    }
}
struct Region: Decodable {
    let id: String
    let asset: String
    let startSeconds: Double
    let offsetFrames: AVAudioFramePosition
    let frameCount: AVAudioFramePosition
    let repetitions: AVAudioFramePosition
    let captureClock: CaptureAudioClock?
    var sourceClock: SourceAudioClock? = nil
    var pulseClock: PulseAudioClock? = nil
    var pulseLoopUnit: Int64? = nil
    var component: CaptureRegionComponent? = nil
    var audioChannel: CaptureAudioChannel? = nil
    var calibrationOutput: CalibrationOutput? = nil
    var projectTick: Int64? = nil
    var startNanoseconds: ExactNanoseconds? = nil
    var exportStartFrame: Int64? = nil
    var gain: Float? = nil
    enum CodingKeys: String, CodingKey { case id, asset, startSeconds, offsetFrames, frameCount, captureClock, sourceClock, pulseClock, pulseLoopUnit, component, audioChannel, calibrationOutput, projectTick, startNanoseconds, exportStartFrame, gain; case repetitions = "repeat" }
    func loopLayout(_ loop: WaveLoopClock, rate: Double) throws -> WaveLoopLayout {
        guard pulseClock == nil else { throw AudioFailure("practice pulse looping is not connected") }
        if let captureClock {
            guard let startNanoseconds, projectTick == nil else { throw AudioFailure("captured loop needs its exact source placement") }
            let capture = try captureClock.layout(rate: rate, offsetFrames: offsetFrames, frameCount: frameCount, repetitions: repetitions)
            return try loop.layout(rate: rate, start: startNanoseconds, startSeconds: startSeconds, capture: capture)
        }
        guard startNanoseconds == nil, let tick = projectTick, tick >= 0, tick <= 9_007_199_254_740_991,
              startSeconds == Double(tick) / Double(loop.ppq) * 60 / loop.tempo else {
            throw AudioFailure("audio loop placement differs from its project clock")
        }
        if let sourceClock {
            return try loop.layout(rate: rate, projectTick: tick, source: sourceClock.layout(rate: rate,
                offsetFrames: offsetFrames, frameCount: frameCount, repetitions: repetitions))
        }
        return try loop.layout(rate: rate, projectTick: tick, frameCount: frameCount, repetitions: repetitions)
    }
    func totalFrames() throws -> AVAudioFramePosition {
        let (total, overflow) = frameCount.multipliedReportingOverflow(by: repetitions)
        guard frameCount > 0, repetitions > 0, !overflow, total > 0 else { throw AudioFailure("region exceeds the native frame timeline") }
        return total
    }
}
struct Plan: Decodable {
    let schemaVersion: Int
    let kind: String
    let duration: Double
    let assets: [Asset]
    let regions: [Region]
    let midi: Timeline?
    let ump: UmpTimeline?
    let umpRegions: UmpArrangement?
    var practice: PracticePlan? = nil
    var loop: WaveLoopClock? = nil
    var captured: Bool { kind == "capture-session" }
    var capturedAudio: Bool { kind == "capture-audio-arrangement" }
    var pairedRegions: Bool { kind == "capture-arrangement" }
    var hybrid: Bool { kind == "hybrid-arrangement" }
    var clocked: Bool { capturedAudio || pairedRegions || hybrid || practice != nil }
    var mixed: Bool { kind == "mixed-arrangement" }
    func validate() throws {
        guard (schemaVersion == 1 && kind == "wave-arrangement" && midi == nil && ump == nil && umpRegions == nil
               || schemaVersion == 2 && mixed && midi?.schemaVersion == 3 && ump == nil && umpRegions == nil
               || schemaVersion == 3 && captured && midi == nil && ump?.schemaVersion == 4 && umpRegions == nil
               || schemaVersion == 4 && capturedAudio && midi == nil && ump == nil && umpRegions == nil
               || schemaVersion == 5 && pairedRegions && midi == nil && ump == nil && umpRegions?.schemaVersion == 1
               || schemaVersion == 6 && hybrid && midi?.schemaVersion == 3 && ump == nil && umpRegions?.schemaVersion == 1), duration.isFinite, duration > 0,
              (!regions.isEmpty || (captured || clocked) && assets.isEmpty), Set(assets.map(\.id)).count == assets.count, Set(regions.map(\.id)).count == regions.count else { throw AudioFailure("invalid WAV arrangement plan") }
        if let loop {
            try loop.validate()
            guard (kind == "wave-arrangement" || mixed || capturedAudio || pairedRegions || hybrid) else { throw AudioFailure("audio looping requires an arrangement and its authored clock") }
            if let practice { try practice.validate(loop: loop) }
            else { guard duration == loop.duration else { throw AudioFailure("audio loop duration differs from its clock") } }
        }
        if let practice {
            guard !captured, practice.countInSeconds.isFinite, practice.countInSeconds >= 0,
                  practice.duration.isFinite, practice.duration > 0,
                  abs(practice.countInSeconds + practice.duration - duration) <= duration.ulp else {
                throw AudioFailure("invalid practice timeline")
            }
            guard loop != nil || practice.loop == nil else { throw AudioFailure("practice loop is missing its backing clock") }
            if let clock = practice.loop {
                let pulses = regions.filter { $0.pulseClock != nil }
                let intro = pulses.filter { $0.pulseLoopUnit == nil }
                let backing = pulses.filter { $0.pulseLoopUnit != nil }
                guard intro.count == (practice.countInSeconds > 0 ? 1 : 0), backing.count == (clock.metronome ? 1 : 0),
                      intro.allSatisfy({ $0.pulseClock!.duration == practice.countInSeconds && $0.pulseClock!.beatCount == clock.countInBeats }),
                      backing.allSatisfy({ $0.pulseLoopUnit == clock.unit && $0.pulseClock!.duration == practice.duration && $0.pulseClock!.beatCount == nil }),
                      pulses.allSatisfy({ $0.pulseClock!.period.numerator == clock.period.numerator && $0.pulseClock!.period.denominator == clock.period.denominator && $0.pulseClock!.beatsPerBar == clock.beatsPerBar }) else {
                    throw AudioFailure("practice loop pulse voices disagree with the common clock")
                }
            }
        }
        for asset in assets {
            guard !asset.id.isEmpty, !asset.path.isEmpty, asset.sampleRate.isFinite, asset.sampleRate > 0,
                  asset.channels > 0, asset.frames >= 0 else { throw AudioFailure("invalid WAV source identity or format") }
        }
        var end: Double = 0
        for region in regions {
            guard !region.id.isEmpty, region.startSeconds.isFinite, region.startSeconds >= 0, region.offsetFrames >= 0,
                  region.frameCount >= 0, region.frameCount > 0 || region.sourceClock != nil, region.repetitions > 0,
                  let asset = assets.first(where: { $0.id == region.asset }),
                  region.frameCount <= asset.frames, region.offsetFrames <= asset.frames - region.frameCount else { throw AudioFailure("invalid region source bounds") }
            guard region.captureClock == nil || capturedAudio || pairedRegions || hybrid else { throw AudioFailure("captured audio clock requires an explicit captured audio plan") }
            guard region.sourceClock == nil || region.captureClock == nil && region.pulseClock == nil
                && region.component == nil && region.audioChannel == nil && region.calibrationOutput == nil
                && region.startNanoseconds == nil else { throw AudioFailure("source audio has conflicting clock authorities") }
            guard region.component == nil || region.component == .audio && region.captureClock != nil else { throw AudioFailure("invalid captured audio component") }
            if let channel = region.audioChannel {
                guard region.component == .audio, channel.input > 0, channel.input <= asset.channels, channel.output > 0 else {
                    throw AudioFailure("invalid captured audio channel routing")
                }
            }
            if let calibrated = region.calibrationOutput {
                guard region.component == .audio, region.audioChannel != nil else { throw AudioFailure("calibration requires a routed audio component") }
                try calibrated.validate(deviceUID: calibrated.id, rate: calibrated.sampleRate, frames: calibrated.bufferFrames)
            }
            if let gain = region.gain {
                guard region.pulseClock == nil, gain.isFinite, gain >= 0, gain <= 4 else {
                    throw AudioFailure("invalid region gain")
                }
            }
            let total: AVAudioFramePosition
            if let pulse = region.pulseClock {
                guard practice != nil, region.captureClock == nil, region.component == nil, region.audioChannel == nil,
                      region.calibrationOutput == nil, region.offsetFrames == 0, region.repetitions == 1,
                      region.startSeconds == 0, region.projectTick == nil, region.startNanoseconds == nil,
                      pulse.duration <= duration else { throw AudioFailure("invalid practice pulse region") }
                guard practice?.loop != nil || pulse.beatCount == nil else { throw AudioFailure("exact count-in requires its loop practice clock") }
                total = try pulse.layout(rate: asset.sampleRate, frameCount: region.frameCount).totalFrames
            } else if let clock = region.sourceClock {
                total = try clock.layout(rate: asset.sampleRate, offsetFrames: region.offsetFrames,
                                        frameCount: region.frameCount, repetitions: region.repetitions).totalFrames
            } else if let clock = region.captureClock {
                total = try clock.layout(rate: asset.sampleRate, offsetFrames: region.offsetFrames,
                                         frameCount: region.frameCount, repetitions: region.repetitions).totalFrames
            } else { total = try region.totalFrames() }
            let regionEnd = region.startSeconds + Double(total) / asset.sampleRate
            guard regionEnd.isFinite, regionEnd > region.startSeconds else { throw AudioFailure("region time is not representable") }
            // The plan duration is the exact clock end. A captured end rounds up
            // to a whole frame of its own source, never of another asset.
            guard !clocked || loop != nil || regionEnd <= duration || regionEnd - duration < 1 / asset.sampleRate else {
                throw AudioFailure("captured audio exceeds its arrangement duration")
            }
            if let unit = region.pulseLoopUnit {
                guard let loop, practice?.loop != nil, let pulse = region.pulseClock else { throw AudioFailure("loop pulse is missing its practice clock") }
                _ = try PulseLoopLayout(loop: loop, pulse: pulse, unit: unit, rate: asset.sampleRate, frameCount: region.frameCount)
            } else if let loop, region.pulseClock == nil {
                _ = try region.loopLayout(loop, rate: asset.sampleRate)
            }
            end = max(end, regionEnd)
        }
        // Float arithmetic may differ by a final ULP, never by a source sample.
        let sample = assets.map { 1 / $0.sampleRate }.min() ?? 0
        if mixed, let midi {
            try midi.validate(cycle: loop?.midiCycle())
            let midiEnd = midi.regions.map(\.end).max() ?? 0
            guard loop != nil || midi.duration == duration && abs(max(end, midiEnd) - duration) < sample else { throw AudioFailure("mixed duration does not match its source regions") }
        } else if let ump {
            let events = try ump.events(), midiEnd = events.map(\.seconds).max() ?? 0
            guard ump.duration == duration, abs(max(end, midiEnd) - duration) < (sample > 0 ? sample : 1e-9) else { throw AudioFailure("capture duration does not match its source clocks") }
        } else if clocked {
            if hybrid, let midi, let umpRegions {
                guard loop != nil || midi.duration == duration else { throw AudioFailure("hybrid SMF duration differs from the common clock") }
                _ = try HybridMidiTransport(midi: midi, ump: umpRegions, cycle: loop?.midiCycle())
            }
            if let umpRegions {
                guard loop != nil || umpRegions.duration == duration else { throw AudioFailure("captured MIDI duration differs from the paired clock") }
                if let loop { _ = try UmpLoopPlan(timeline: umpRegions, cycle: loop.midiCycle()) }
                else { _ = try UmpRegionTransport(timeline: umpRegions) }
                for region in regions {
                    guard let clock = region.captureClock else { continue }
                    if region.component == .audio {
                        guard !umpRegions.regions.contains(where: { $0.id == region.id }) else { throw AudioFailure("separated audio cannot silently pair with UMP") }
                        if let source = umpRegions.sources.first(where: { $0.id == region.asset }) {
                            guard source.timeline.clock.origin == clock.origin,
                                  source.timeline.clock.numer == clock.numer, source.timeline.clock.denom == clock.denom else { throw AudioFailure("separated components disagree on their original source clock") }
                        }
                        continue
                    }
                    guard let notes = umpRegions.regions.first(where: { $0.id == region.id }),
                          let source = umpRegions.sources.first(where: { $0.id == notes.source }),
                          notes.component == nil, notes.source == region.asset, notes.startSeconds == region.startSeconds,
                          notes.offset == clock.offset, notes.extent == clock.extent,
                          notes.repeatCount == UInt64(region.repetitions),
                          source.timeline.clock.origin == clock.origin,
                          source.timeline.clock.numer == clock.numer, source.timeline.clock.denom == clock.denom else {
                        throw AudioFailure("paired WAV and UMP regions disagree on their source identity or clock")
                    }
                    if loop != nil {
                        guard let audioStart = region.startNanoseconds, let midiStart = notes.startNanoseconds else {
                            throw AudioFailure("paired loop requires exact shared placement")
                        }
                        let a = try audioStart.rational(displaySeconds: region.startSeconds)
                        let b = try midiStart.rational(displaySeconds: notes.startSeconds)
                        guard !umpRationalLess(a.0, a.1, b.0, b.1), !umpRationalLess(b.0, b.1, a.0, a.1) else {
                            throw AudioFailure("paired WAV and UMP exact placements disagree")
                        }
                    }
                }
                guard !umpRegions.regions.contains(where: { notes in notes.component == .midi && regions.contains(where: { $0.id == notes.id }) }) else { throw AudioFailure("separated MIDI cannot silently pair with WAV") }
            }
        } else {
            guard loop != nil || abs(end - duration) < sample else { throw AudioFailure("duration does not match region sources") }
        }
    }
}
final class Voice {
    let region: Region
    let asset: Asset
    let file: AVAudioFile
    let format: AVAudioFormat
    let player = AVAudioPlayerNode()
    let queue: DispatchQueue
    let buffers: [AVAudioPCMBuffer]
    let scratch: AVAudioPCMBuffer
    let cached: AVAudioPCMBuffer?
    let capacity: AVAudioFrameCount
    let total: AVAudioFramePosition
    let captureLayout: CaptureAudioLayout?
    let sourceLayout: SourceAudioLayout?
    let pulseLayout: PulseAudioLayout?
    let loopLayout: WaveLoopLayout?
    let pulseLoopLayout: PulseLoopLayout?
    var repeating: Bool { loopLayout != nil || pulseLoopLayout != nil }
    var generation: UInt64 = 0 // only the stream queue accesses these fields
    var cursor: AVAudioFramePosition = 0
    var origin: AVAudioFramePosition = 0
    init(region: Region, asset: Asset, capacity: AVAudioFrameCount, outputChannels: AVAudioChannelCount, outputLayout: AVAudioChannelLayout? = nil, loop: WaveLoopClock? = nil) throws {
        self.region = region; self.asset = asset; self.capacity = capacity
        queue = DispatchQueue(label: "music.arrangement.stream.\(region.id)", qos: .userInitiated)
        captureLayout = try region.captureClock?.layout(rate: asset.sampleRate, offsetFrames: region.offsetFrames,
                                                       frameCount: region.frameCount, repetitions: region.repetitions)
        sourceLayout = try region.sourceClock?.layout(rate: asset.sampleRate, offsetFrames: region.offsetFrames,
                                                     frameCount: region.frameCount, repetitions: region.repetitions)
        pulseLayout = try region.pulseClock?.layout(rate: asset.sampleRate, frameCount: region.frameCount)
        if let loop, let pulse = region.pulseClock, let unit = region.pulseLoopUnit {
            pulseLoopLayout = try PulseLoopLayout(loop: loop, pulse: pulse, unit: unit, rate: asset.sampleRate, frameCount: region.frameCount)
        } else { pulseLoopLayout = nil }
        if let loop, region.pulseClock == nil {
            loopLayout = try region.loopLayout(loop, rate: asset.sampleRate)
        } else { loopLayout = nil }
        total = try pulseLayout?.totalFrames ?? sourceLayout?.totalFrames ?? captureLayout?.totalFrames ?? region.totalFrames()
        file = try AVAudioFile(forReading: URL(fileURLWithPath: asset.path), commonFormat: .pcmFormatFloat32, interleaved: false)
        let sourceFormat = file.processingFormat
        guard file.length == asset.frames, sourceFormat.sampleRate == asset.sampleRate, sourceFormat.channelCount == asset.channels,
              capacity > 0 else { throw AudioFailure("WAV source format changed") }
        if let channel = region.audioChannel {
            guard region.component == .audio, channel.input > 0, channel.input <= asset.channels,
                  channel.output > 0, channel.output <= outputChannels else {
                throw AudioFailure("selected captured channel is unavailable on source or output")
            }
            let layout: AVAudioChannelLayout
            if let actual = outputLayout { layout = actual }
            else {
                // Count-only AVAudioFormat initializers support at most stereo.
                // DiscreteInOrder encodes its count in the low UInt16 bits.
                guard outputChannels <= UInt32(UInt16.max) else { throw AudioFailure("output channel count exceeds the native discrete layout range") }
                let tag = outputChannels == 1 ? kAudioChannelLayoutTag_Mono : outputChannels == 2 ? kAudioChannelLayoutTag_Stereo : kAudioChannelLayoutTag_DiscreteInOrder | outputChannels
                guard let inferred = AVAudioChannelLayout(layoutTag: tag) else { throw AudioFailure("selected output channel layout is unavailable") }
                layout = inferred
            }
            guard layout.channelCount == outputChannels else { throw AudioFailure("selected output channel layout disagrees with its format") }
            format = AVAudioFormat(standardFormatWithSampleRate: asset.sampleRate, channelLayout: layout)
        } else { format = sourceFormat }
        func buffer(_ count: AVAudioFrameCount, format: AVAudioFormat) throws -> AVAudioPCMBuffer {
            guard let value = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else { throw AudioFailure("cannot allocate audio stream buffer") }
            return value
        }
        buffers = try [buffer(capacity, format: format), buffer(capacity, format: format)]
        scratch = try buffer(capacity, format: sourceFormat)
        if region.frameCount > 0 && region.frameCount <= AVAudioFramePosition(capacity) {
            let period = try buffer(AVAudioFrameCount(region.frameCount), format: sourceFormat)
            file.framePosition = region.offsetFrames
            var written: AVAudioFrameCount = 0
            while written < AVAudioFrameCount(region.frameCount) {
                try file.read(into: scratch, frameCount: AVAudioFrameCount(region.frameCount) - written)
                let count = scratch.frameLength
                guard count > 0, let target = period.floatChannelData, let source = scratch.floatChannelData else { throw AudioFailure("WAV source did not supply its period") }
                for channel in 0..<Int(asset.channels) { memcpy(target[channel].advanced(by: Int(written)), source[channel], Int(count) * MemoryLayout<Float>.size) }
                written += count
            }
            period.frameLength = written
            cached = period
        } else { cached = nil }
    }
    func fill(_ target: AVAudioPCMBuffer, maximum: AVAudioFrameCount? = nil) throws -> Bool {
        guard repeating || cursor < total else { return false }
        guard let output = target.floatChannelData else { throw AudioFailure("audio output is not planar float") }
        let limit = min(capacity, maximum ?? capacity)
        guard limit > 0, target.frameCapacity >= limit else { throw AudioFailure("invalid audio buffer capacity") }
        var written: AVAudioFrameCount = 0
        while written < limit && (repeating || cursor < total) {
            let available = Int64(limit - written)
            let remaining = repeating ? available : min(available, total - cursor)
            let loopSpan = try loopLayout?.span(at: cursor, maximum: remaining)
            let base = loopSpan ?? sourceLayout?.span(at: cursor, maximum: remaining) ?? captureLayout?.span(at: cursor, maximum: remaining)
                ?? (source: cursor % region.frameCount, count: min(remaining, region.frameCount - cursor % region.frameCount))
            let span = try pulseLoopLayout?.span(at: cursor, maximum: remaining)
                ?? loopSpan.map { (source: $0.source, count: $0.count, gain: Float(1)) }
                ?? pulseLayout?.span(at: cursor, maximum: remaining) ?? (source: base.source, count: base.count, gain: Float(1))
            var count = AVAudioFrameCount(span.count)
            guard count > 0 else { throw AudioFailure("captured audio clock did not advance") }
            guard cursor <= Int64.max - Int64(count) else { throw AudioFailure("audio stream exceeds the native frame timeline") }
            guard let local = span.source else {
                for channel in 0..<Int(format.channelCount) { memset(output[channel].advanced(by: Int(written)), 0, Int(count) * MemoryLayout<Float>.size) }
                written += count; cursor += AVAudioFramePosition(count); continue
            }
            let input: AVAudioPCMBuffer
            let offset: Int
            if let cached { input = cached; offset = Int(local) }
            else {
                file.framePosition = region.offsetFrames + local
                try file.read(into: scratch, frameCount: count)
                guard scratch.frameLength > 0, scratch.frameLength <= count else { throw AudioFailure("WAV stream ended before its declared frames") }
                count = scratch.frameLength
                input = scratch; offset = 0
            }
            guard let samples = input.floatChannelData else { throw AudioFailure("WAV decoder is not planar float") }
            let effectiveGain = span.gain * (region.gain ?? 1)
            for channel in 0..<Int(format.channelCount) {
                if let selected = region.audioChannel {
                    if channel == Int(selected.output) - 1 {
                        if effectiveGain == 1 {
                            memcpy(output[channel].advanced(by: Int(written)), samples[Int(selected.input) - 1].advanced(by: offset), Int(count) * MemoryLayout<Float>.size)
                        } else {
                            for sample in 0..<Int(count) {
                                output[channel][Int(written) + sample] = samples[Int(selected.input) - 1][offset + sample] * effectiveGain
                            }
                        }
                    } else { memset(output[channel].advanced(by: Int(written)), 0, Int(count) * MemoryLayout<Float>.size) }
                } else if effectiveGain == 1 {
                    memcpy(output[channel].advanced(by: Int(written)), samples[channel].advanced(by: offset), Int(count) * MemoryLayout<Float>.size)
                } else {
                    for sample in 0..<Int(count) { output[channel][Int(written) + sample] = samples[channel][offset + sample] * effectiveGain }
                }
            }
            written += count; cursor += AVAudioFramePosition(count)
        }
        target.frameLength = written
        return written > 0
    }
    func enqueue(_ buffer: AVAudioPCMBuffer, expected: UInt64, finished: @escaping () -> Void, failed: @escaping (Error) -> Void) throws {
        let scheduled = cursor - origin
        guard generation == expected, try fill(buffer) else { return }
        if player.isPlaying, let render = player.lastRenderTime, let time = player.playerTime(forNodeTime: render), time.sampleTime > scheduled {
            throw AudioFailure("audio source missed its next buffer frame; playback stopped rather than stretching the region")
        }
        let final = !repeating && cursor == total
        player.scheduleBuffer(buffer, at: AVAudioTime(sampleTime: scheduled, atRate: asset.sampleRate),
            completionCallbackType: final ? .dataPlayedBack : .dataConsumed) { [weak self] _ in
            guard let self else { return }
            self.queue.async {
                guard self.generation == expected else { return }
                if final { DispatchQueue.main.async(execute: finished) }
                else {
                    do { try self.enqueue(buffer, expected: expected, finished: finished, failed: failed) }
                    catch { DispatchQueue.main.async { failed(error) } }
                }
            }
        }
    }
    func prepare(from seconds: Double, finished: @escaping () -> Void, failed: @escaping (Error) -> Void) throws -> Bool {
        try queue.sync {
            generation &+= 1
            let skipped = max(0, repeating ? seconds : seconds - region.startSeconds) * asset.sampleRate
            guard skipped.isFinite, skipped < Double(Int64.max) else { throw AudioFailure("audio seek exceeds the native frame timeline") }
            if !repeating && skipped >= Double(total) { cursor = total; return false }
            cursor = AVAudioFramePosition(skipped.rounded(.down)); origin = cursor
            let expected = generation
            for buffer in buffers { try enqueue(buffer, expected: expected, finished: finished, failed: failed) }
            return true
        }
    }
    func stop() { queue.sync { generation &+= 1 }; player.stop() }
}
enum AudioCommand: Decodable {
    case pause, resume, seek(Double), status, stop, recordingEpoch(String)
    enum Keys: String, CodingKey { case kind, seconds, request }
    enum Kind: String, Decodable { case pause, resume, seek, status, stop, recordingEpoch }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Keys.self), kind = try values.decode(Kind.self, forKey: .kind)
        guard kind == .seek || !values.contains(.seconds) else { throw AudioFailure("seconds is only valid for seek") }
        switch kind {
        case .pause: self = .pause
        case .resume: self = .resume
        case .seek: self = .seek(try values.decode(Double.self, forKey: .seconds))
        case .status: self = .status
        case .stop: self = .stop
        case .recordingEpoch:
            let request = try values.decode(String.self, forKey: .request)
            guard UUID(uuidString: request) != nil else { throw AudioFailure("invalid recording epoch request") }
            self = .recordingEpoch(request)
        }
    }
}
enum PracticeLoopPosition {
    case introduction(UInt64?)
    case backing(Double)
    var backing: Double { if case .backing(let phase) = self { return phase }; return 0 }
}
final class ArrangementTransport {
    enum State { case prepared, starting, playing, paused, stopped }
    let plan: Plan
    let device: OutputDevice
    let engine = AVAudioEngine()
    let capacity: AVAudioFrameCount
    let renderQuantum: AVAudioFrameCount
    let bufferFrames: UInt32
    let renderChannels: AVAudioChannelCount
    var voices: [Voice] = []
    var active = Set<String>()
    var horizon: DispatchSourceTimer?
    var horizonEnded = false
    var renderStartSource: DispatchSourceUserDataAdd?
    var renderObserver: Int?
    // A command refused while starting, acknowledged by that start's fence.
    var startRefusal: String?
    var state = State.prepared
    var position: Double = 0
    var anchor: UInt64 = 0
    var musicalAnchor: UInt64 = 0
    var loopPosition = PracticeLoopPosition.introduction(nil)
    var generation: UInt64 = 0
    var listeners: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    var signals: [DispatchSourceSignal] = []
    var configuration: NSObjectProtocol?
    var midi: (any CoordinatedMidiTransport)?
    var midiEnded = false
    init(plan: Plan, output: String?, loop: Bool = false) throws {
        guard loop == (plan.loop != nil) else { throw AudioFailure("audio loop selection differs from the prepared plan") }
        try plan.validate(); self.plan = plan; device = try OutputDevice(output)
        try setDevice(device.object, of: engine.outputNode)
        bufferFrames = try deviceNumber(device.object, kAudioDevicePropertyBufferFrameSize)
        guard bufferFrames > 0 else { throw AudioFailure("output hardware buffer size is unavailable") }
        renderQuantum = maximumFramesToRender(engine.outputNode)
        guard renderQuantum > 0 else { throw AudioFailure("output render quantum is unavailable") }
        let block = AVAudioFrameCount(64 * 1024 / MemoryLayout<Float>.size)
        capacity = ((block - 1) / renderQuantum + 1) * renderQuantum
        for asset in plan.assets {
            let file = try FileHandle(forReadingFrom: URL(fileURLWithPath: asset.path))
            defer { try? file.close() }
            var hash = SHA256()
            // Fixed streaming IO block, not a source-size or duration limit.
            while try autoreleasepool(invoking: {
                guard let bytes = try file.read(upToCount: 64 * 1024), !bytes.isEmpty else { return false }
                hash.update(data: bytes)
                return true
            }) {}
            let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
            guard digest == asset.sha256 else { throw AudioFailure("WAV source changed before native admission") }
        }
        let destinationFormat = engine.outputNode.outputFormat(forBus: 0)
        renderChannels = destinationFormat.channelCount
        guard renderChannels > 0, Int(renderChannels) <= device.channels else { throw AudioFailure("selected audio graph output channels are unavailable") }
        for region in plan.regions {
            try region.calibrationOutput?.validate(deviceUID: device.uid, rate: destinationFormat.sampleRate, frames: bufferFrames)
        }
        for region in plan.regions {
            guard let asset = plan.assets.first(where: { $0.id == region.asset }) else { throw AudioFailure("missing WAV source") }
            let voice = try Voice(region: region, asset: asset, capacity: capacity, outputChannels: renderChannels, outputLayout: destinationFormat.channelLayout, loop: plan.loop)
            voices.append(voice); engine.attach(voice.player)
            try connect(engine, voice.player, to: engine.mainMixerNode, format: voice.format)
        }
        if plan.hybrid, let notes = plan.midi, let captured = plan.umpRegions {
            let transport = try HybridMidiTransport(midi: notes, ump: captured, cycle: plan.loop?.midiCycle())
            midi = transport; try transport.prepare()
            transport.onCoordinatedFailure = { [weak self] reason, error in self?.finish(reason: reason, error: error) }
            transport.onCoordinatedEnd = { [weak self] in self?.midiReachedEnd() }
        } else if let timeline = plan.umpRegions {
            let transport: any CoordinatedMidiTransport
            if let loop = plan.loop { transport = try UmpLoopTransport(timeline: timeline, cycle: loop.midiCycle()) }
            else { transport = try UmpRegionTransport(timeline: timeline) }
            midi = transport; try transport.prepare()
            transport.onCoordinatedFailure = { [weak self] reason, error in self?.finish(reason: reason, error: error) }
            transport.onCoordinatedEnd = { [weak self] in self?.midiReachedEnd() }
        } else if let timeline = plan.ump {
            let transport = try UmpTransport(timeline: timeline)
            midi = transport; try transport.prepare()
            transport.onCoordinatedFailure = { [weak self] reason, error in self?.finish(reason: reason, error: error) }
            transport.onCoordinatedEnd = { [weak self] in self?.midiReachedEnd() }
        } else if let timeline = plan.midi {
            guard let uid = timeline.bindings.first?.destination else { throw AudioFailure("missing mixed MIDI destination") }
            let transport = try MidiTransport(timeline: timeline, uid: uid, loop: plan.loop != nil, coordinated: true, cycle: try plan.loop?.midiCycle())
            midi = transport; try transport.prepare()
            transport.onCoordinatedFailure = { [weak self] reason, error in self?.finish(reason: reason, error: error) }
            transport.onCoordinatedEnd = { [weak self] in self?.midiReachedEnd() }
        }
    }
    var completed: Bool { plan.loop == nil && active.isEmpty && (midi == nil || midiEnded) && (!plan.clocked || horizonEnded) }
    func midiReachedEnd() {
        guard state != .stopped else { return }
        midiEnded = true
        if completed { finish(reason: "finished") }
    }
    func checkOutput() throws {
        let alive = try deviceNumber(device.object, kAudioDevicePropertyDeviceIsAlive)
        let currentBufferFrames = try deviceNumber(device.object, kAudioDevicePropertyBufferFrameSize)
        guard currentBufferFrames == bufferFrames else { throw AudioFailure("output hardware buffer size changed during playback; restart or remeasure") }
        guard alive != 0, try outputChannels(device.object) >= Int(renderChannels),
              engine.outputNode.outputFormat(forBus: 0).channelCount == renderChannels, try deviceString(device.object, kAudioDevicePropertyDeviceUID) == device.uid,
              deviceID(of: engine.outputNode) == device.object else { throw AudioFailure("selected output is unavailable or changed") }
        if (state == .playing || state == .starting) && !engine.isRunning { throw AudioFailure("audio engine stopped after output configuration changed") }
        for region in plan.regions {
            try region.calibrationOutput?.validate(deviceUID: device.uid, rate: engine.outputNode.outputFormat(forBus: 0).sampleRate,
                                                  frames: currentBufferFrames)
        }
    }
    func backingTime() -> Double {
        guard let loop = plan.loop, plan.practice?.loop != nil else { return currentTime() - (plan.practice?.countInSeconds ?? 0) }
        guard state == .playing, let time = engine.outputNode.lastRenderTime, time.isHostTimeValid,
              time.hostTime > musicalAnchor else { return loopPosition.backing }
        return (loopPosition.backing + AVAudioTime.seconds(forHostTime: time.hostTime - musicalAnchor))
            .truncatingRemainder(dividingBy: loop.duration)
    }
    func introRemaining() -> Double {
        guard let practice = plan.practice else { return 0 }
        guard practice.loop != nil else { return max(0, practice.countInSeconds - currentTime()) }
        if state == .playing, let time = engine.outputNode.lastRenderTime, time.isHostTimeValid {
            let frontier = max(anchor, time.hostTime)
            return musicalAnchor > frontier ? AVAudioTime.seconds(forHostTime: musicalAnchor - frontier) : 0
        }
        switch loopPosition {
        case .introduction(let remaining): return remaining.map { AVAudioTime.seconds(forHostTime: $0) } ?? practice.countInSeconds
        case .backing: return 0
        }
    }
    func currentTime() -> Double {
        guard state == .playing, let time = engine.outputNode.lastRenderTime, time.isHostTimeValid, time.hostTime > anchor else { return position }
        if let practice = plan.practice, practice.loop != nil, plan.loop != nil {
            if time.hostTime < musicalAnchor {
                return max(0, practice.countInSeconds - AVAudioTime.seconds(forHostTime: musicalAnchor - time.hostTime))
            }
            return practice.countInSeconds + backingTime()
        }
        let elapsed = position + AVAudioTime.seconds(forHostTime: time.hostTime - anchor)
        return plan.loop == nil ? min(plan.duration, elapsed) : elapsed.truncatingRemainder(dividingBy: plan.duration)
    }
    func snapshot(_ kind: String) -> [String: Any] {
        var value: [String: Any] = ["kind": kind, "currentTime": max(0, backingTime()), "duration": plan.practice?.duration ?? plan.duration, "device": device.json,
         "loop": plan.loop != nil, "format": plan.kind, "streamBufferFrames": capacity, "regions": voices.count]
        if plan.practice != nil {
            let remaining = introRemaining()
            value["practice"] = ["phase": remaining > 0 ? "count-in" : "backing", "remainingSeconds": remaining] as [String: Any]
        }
        if let midi { value["bindings"] = midi.snapshot(kind)["bindings"] }
        do {
            var timebase = mach_timebase_info_data_t(); mach_timebase_info(&timebase)
            var clock: [String: Any] = ["kind": "mach-host-time", "anchor": String(musicalAnchor), "position": plan.practice?.loop != nil ? loopPosition.backing : max(0, position - (plan.practice?.countInSeconds ?? 0)),
                "numer": timebase.numer, "denom": timebase.denom,
                "renderQuantum": renderQuantum, "bufferFrames": bufferFrames, "sampleRate": engine.outputNode.outputFormat(forBus: 0).sampleRate,
                "presentationLatency": engine.outputNode.presentationLatency]
            if let loop = plan.loop {
                clock["cycle"] = ["kind": "project", "start": loop.start, "end": loop.end, "ppq": loop.ppq, "tempo": loop.tempo]
            }
            if kind == "stopped" { clock["end"] = String(mach_absolute_time()) }
            if let midi {
                clock["midiAnchorNanoseconds"] = String(AudioConvertHostTimeToNanos(musicalAnchor))
                clock["midiPosition"] = max(0, midi.position(at: DispatchTime.now().uptimeNanoseconds)
                    - (plan.practice?.loop == nil ? plan.practice?.countInSeconds ?? 0 : 0))
            }
            value["clock"] = clock
        }
        return value
    }
    func publish(refusal: String? = nil) {
        var event = snapshot(state == .playing ? "playing" : "paused")
        if let refusal { event["refusal"] = refusal }
        do { try audioEmit(event) }
        catch { finish(reason: "event-output-failed", error: error, publish: false) }
    }
    func clearRenderStart() {
        renderStartSource?.cancel(); renderStartSource = nil
        if let observer = renderObserver { removeRenderObserver(engine.mainMixerNode, observer) }
        renderObserver = nil; startRefusal = nil
    }
    func stopVoices() { horizon?.cancel(); horizon = nil; horizonEnded = false; generation &+= 1; clearRenderStart(); for voice in voices { voice.stop() }; active.removeAll() }
    func schedule(from seconds: Double, playing: Bool) throws { try schedule(from: seconds, playing: playing, phase: loopPosition) }
    // The phase becomes the transport state only after the MIDI stage is admitted.
    func schedule(from seconds: Double, playing: Bool, phase: PracticeLoopPosition) throws {
        guard state != .stopped else { return }
        if plan.loop == nil && seconds >= plan.duration { position = plan.duration; finish(reason: "finished"); return }
        let backing = plan.practice?.loop == nil ? seconds : phase.backing
        // A refused MIDI reconstruction throws before either part changes.
        try midi?.stageCoordinated(at: backing); midiEnded = false
        loopPosition = phase
        engine.pause(); stopVoices(); position = seconds
        let expected = generation
        for voice in voices {
            let intro = plan.practice?.loop != nil && voice.region.pulseClock != nil && voice.region.pulseLoopUnit == nil
            // The intro ends at an exact fractional source frame. A generic
            // floor seek at C can still admit its final ceil(C*rate) sample.
            if intro, case .backing = loopPosition { continue }
            let admitted = try voice.prepare(from: intro ? seconds : backing, finished: { [weak self] in
                guard let self, self.generation == expected, self.state == .playing else { return }
                self.active.remove(voice.region.id)
                if self.completed { self.finish(reason: "finished") }
            }, failed: { [weak self] error in
                guard let self, self.generation == expected, self.state != .stopped else { return }
                self.finish(reason: "source-read-failed", error: error)
            })
            if admitted { active.insert(voice.region.id) }
        }
        state = .paused
        if playing { try run() }
    }
    func run() throws {
        guard state != .stopped else { return }
        guard (plan.loop != nil || position < plan.duration), !active.isEmpty || midi != nil || plan.clocked else { position = plan.duration; finish(reason: "finished"); return }
        try checkOutput(); clearRenderStart()
        for voice in voices where active.contains(voice.region.id) {
            voice.player.prepare(withFrameCount: voice.capacity)
        }
        let expected = generation, earliest = mach_absolute_time()
        let source = DispatchSource.makeUserDataAddSource(queue: .main)
        renderStartSource = source
        source.setEventHandler { [weak self] in
            guard let self, self.state == .starting, self.generation == expected else { return }
            let refusal = self.startRefusal
            self.clearRenderStart()
            do { try self.beginPlayback(); self.publish(refusal: refusal) }
            catch { self.finish(reason: "start-failed", error: error) }
        }
        source.resume()
        // A restarted engine may still expose its previous lastRenderTime.
        // Observe a real new render before reserving any audio/MIDI deadline.
        // The render callback only merges a notification; ownership and all
        // graph/control work remain on main, with no wait or startup timeout.
        renderObserver = addRenderObserver(engine.mainMixerNode) { flags, timestamp, _, _ in
            if flags.contains(.unitRenderAction_PostRender), !flags.contains(.unitRenderAction_PostRenderError),
               timestamp.pointee.mFlags.contains(.hostTimeValid),
               timestamp.pointee.mHostTime >= earliest { source.add(data: 1) }
        }
        state = .starting
        engine.prepare(); try engine.start()
    }
    func beginPlayback() throws {
        try checkOutput()
        let rate = engine.outputNode.outputFormat(forBus: 0).sampleRate, latency = engine.outputNode.presentationLatency
        guard rate.isFinite, rate > 0, latency.isFinite, latency >= 0 else { throw AudioFailure("output clock is unavailable") }
        // A node may already have rendered beyond wall-clock now. Apple defines
        // play(at:) before lastRenderTime as immediate playback, so reserve the
        // common lead beyond every active render frontier, not just wall time.
        var frontier = mach_absolute_time()
        let renderTimes = voices.filter({ active.contains($0.region.id) }).map({ $0.player.lastRenderTime })
        if !renderTimes.isEmpty {
            for candidate in [engine.outputNode.lastRenderTime] + renderTimes {
                guard let time = candidate, time.isHostTimeValid else { throw AudioFailure("audio render clock is unavailable at start") }
                frontier = max(frontier, time.hostTime)
            }
        }
        let lead = Double(renderQuantum) / rate * Double(active.count + 1) + latency
        anchor = try futureHost(lead, from: frontier)
        if let practice = plan.practice, let clock = practice.loop {
            var timebase = mach_timebase_info_data_t(); mach_timebase_info(&timebase)
            let remaining: UInt64
            switch loopPosition {
            case .introduction(let retained): remaining = try retained ?? clock.hostTicks(numer: timebase.numer, denom: timebase.denom)
            case .backing: remaining = 0
            }
            let future = anchor.addingReportingOverflow(remaining)
            guard !future.overflow else { throw AudioFailure("count-in exceeds the native host timeline") }
            musicalAnchor = future.partialValue
        } else {
            musicalAnchor = try futureHost(max(0, (plan.practice?.countInSeconds ?? 0) - position), from: anchor)
        }
        _ = try futureHost(plan.duration - position, from: anchor)
        for voice in voices where active.contains(voice.region.id) {
            let intro = plan.practice?.loop != nil && voice.region.pulseClock != nil && voice.region.pulseLoopUnit == nil
            let when = try futureHost(plan.loop == nil ? max(0, voice.region.startSeconds - position) : 0,
                from: plan.practice?.loop != nil && !intro ? musicalAnchor : anchor)
            guard let render = voice.player.lastRenderTime, render.isHostTimeValid, render.hostTime < when else {
                report("audio start missed: region=\(voice.region.id) render=\(voice.player.lastRenderTime?.hostTime.description ?? "unavailable") deadline=\(when) frontier=\(frontier) active=\(active.count) quantum=\(renderQuantum) rate=\(rate)")
                throw AudioFailure("audio node passed its common start deadline")
            }
            try play(voice.player, at: AVAudioTime(hostTime: when))
        }
        if let midi { try midi.runCoordinated(anchorNanoseconds: AudioConvertHostTimeToNanos(plan.practice?.loop == nil ? anchor : musicalAnchor)) }
        guard mach_absolute_time() < anchor else { throw AudioFailure("audio graph missed its common start deadline") }
        state = .playing; try checkOutput()
        if plan.clocked && plan.loop == nil {
            let expected = generation, end = try futureHost(plan.duration - position, from: anchor)
            let timer = DispatchSource.makeTimerSource(queue: .main); horizon = timer
            timer.schedule(deadline: DispatchTime(uptimeNanoseconds: AudioConvertHostTimeToNanos(end)), leeway: .nanoseconds(0))
            timer.setEventHandler { [weak self] in
                guard let self, self.generation == expected, self.state == .playing else { return }
                self.horizonEnded = true; self.horizon?.cancel(); self.horizon = nil
                if self.completed { self.finish(reason: "finished") }
            }
            timer.resume()
        }
    }
    func monitor(_ object: AudioObjectID, _ original: AudioObjectPropertyAddress) throws {
        var key = original
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, self.state != .stopped else { return }
            do { try self.checkOutput() } catch { self.finish(reason: "output-unavailable", error: error) }
        }
        try audioChecked(AudioObjectAddPropertyListenerBlock(object, &key, .main, listener), "observe selected output")
        listeners.append((object, key, listener))
    }
    func start() throws {
        try checkOutput()
        try monitor(device.object, address(kAudioDevicePropertyDeviceIsAlive))
        try monitor(device.object, address(kAudioDevicePropertyBufferFrameSize))
        try monitor(device.object, address(kAudioDevicePropertyNominalSampleRate))
        try monitor(device.object, address(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput))
        try monitor(AudioObjectID(kAudioObjectSystemObject), address(kAudioHardwarePropertyDevices))
        configuration = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            guard let self, self.state != .stopped else { return }
            do { try self.checkOutput() } catch { self.finish(reason: "output-configuration-changed", error: error) }
        }
        for number in [SIGINT, SIGTERM, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in self?.finish(reason: "signal") }; source.resume(); signals.append(source)
        }
        try schedule(from: 0, playing: true)
    }
    func receive(_ line: String) {
        guard state != .stopped else { return }
        do {
            try checkOutput()
            let command = try JSONDecoder().decode(AudioCommand.self, from: Data(line.utf8))
            switch command {
            case .pause: if state == .playing || state == .starting {
                let time = currentTime()
                if plan.loop == nil && time >= plan.duration { position = plan.duration; finish(reason: "finished"); return }
                var phase = loopPosition
                if plan.practice?.loop != nil && state == .playing {
                    let backing = backingTime()
                    let render = engine.outputNode.lastRenderTime
                    let frontier = render?.isHostTimeValid == true ? max(anchor, render!.hostTime) : anchor
                    phase = musicalAnchor > frontier ? .introduction(musicalAnchor - frontier) : .backing(backing)
                }
                try midi?.stageCoordinated(at: plan.practice?.loop == nil ? time : phase.backing)
                loopPosition = phase
                engine.pause(); stopVoices(); position = time; state = .paused
            }
            case .resume: if state == .paused { try schedule(from: position, playing: true) }
            case .seek(let seconds):
                let duration = plan.practice?.duration ?? plan.duration
                guard seconds.isFinite, seconds >= 0, seconds <= duration else { throw AudioFailure("seek outside arrangement duration") }
                let raw = (seconds == duration && plan.loop != nil ? 0 : seconds) + (plan.practice?.countInSeconds ?? 0)
                let phase = plan.practice?.loop != nil ? .backing(seconds == duration && plan.loop != nil ? 0 : seconds) : loopPosition
                if seconds == duration && plan.loop == nil { position = plan.duration; finish(reason: "finished"); return }
                try schedule(from: raw, playing: state == .playing || state == .starting, phase: phase)
            case .status: break
            case .recordingEpoch(let request):
                var event = snapshot(state == .playing ? "playing" : "paused")
                event["recordingRequest"] = request; try audioEmit(event); return
            case .stop: finish(reason: "stop"); return
            }
            if state != .stopped && state != .starting { publish() }
        } catch let refusal as UmpRefusal {
            // Neither part changed: acknowledge the kept state with the reason. A
            // starting transport has no fresh clock yet, so its render fence
            // acknowledges the reason with its playing event.
            report(refusal.description)
            if state == .starting { startRefusal = refusal.description } else { publish(refusal: refusal.description) }
        } catch { finish(reason: "command-failed", error: error) }
    }
    func finish(reason: String, error: Error? = nil, publish: Bool = true) {
        guard state != .stopped else { return }
        var event = snapshot("stopped"), finalError = error
        if reason == "finished" { event["currentTime"] = plan.practice?.duration ?? plan.duration }
        state = .stopped; stopVoices(); engine.stop()
        midi?.finish(reason: reason, error: finalError, publish: false)
        finalError = finalError ?? midi?.terminalFailure
        if let configuration { NotificationCenter.default.removeObserver(configuration) }; configuration = nil
        for (object, original, listener) in listeners { var key = original; AudioObjectRemovePropertyListenerBlock(object, &key, .main, listener) }
        listeners.removeAll(); for source in signals { source.cancel() }; signals.removeAll()
        var failure = finalError != nil; event["reason"] = reason; event["success"] = !failure
        if let finalError { report(String(describing: finalError)) }
        if publish {
            do { if let finalError { try audioEmit(["kind": "error", "message": String(describing: finalError)]) }; try audioEmit(event) }
            catch { failure = true; report("audio event output failed: \(error)") }
        }
        exit(failure ? 1 : 0)
    }
}
// Offline export reuses the same source trim/repeat/captured-clock reader as
// playback. Conversion never opens an audio device or physical MIDI endpoint.
final class ExportVoice {
    let voice: Voice
    let converter: AVAudioConverter
    let start: Int64
    let minimumFrames: Int64
    let end: Int64
    var frames: Int64 = 0
    var ended = false
    init(region: Region, asset: Asset, format: AVAudioFormat, capacity: AVAudioFrameCount) throws {
        voice = try Voice(region: region, asset: asset, capacity: capacity, outputChannels: format.channelCount)
        guard let converter = AVAudioConverter(from: voice.format, to: format) else { throw AudioFailure("unsupported WAV export sample conversion") }
        self.converter = converter
        // Mono occupies every output channel. Wider sources retain discrete
        // channel order; an absent source channel contributes silence.
        let sourceChannels = voice.format.channelCount
        converter.channelMap = (0..<Int(format.channelCount)).map { channel in
            NSNumber(value: sourceChannels == 1 ? 0 : channel < Int(sourceChannels) ? channel : -1)
        }
        guard let origin = region.exportStartFrame, origin >= 0,
              asset.sampleRate.rounded(.down) == asset.sampleRate, asset.sampleRate <= Double(UInt32.max) else {
            throw AudioFailure("WAV export needs exact source-rate and project-frame placement")
        }
        let scaled = UInt128(voice.total) * UInt128(format.sampleRate), divisor = UInt128(asset.sampleRate)
        let minimum = scaled / divisor, extent = minimum + (scaled % divisor == 0 ? 0 : 1)
        guard extent <= UInt128(Int64.max - origin) else {
            throw AudioFailure("WAV export exceeds the native frame timeline")
        }
        start = origin; minimumFrames = Int64(minimum); end = origin + Int64(extent)
    }
    func read(_ count: AVAudioFrameCount, format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else { throw AudioFailure("cannot allocate WAV conversion buffer") }
        if ended { return output }
        var conversionError: NSError?, sourceError: Error?
        let status = converter.convert(to: output, error: &conversionError) { requested, state in
            do {
                if try self.voice.fill(self.voice.buffers[0], maximum: requested) {
                    state.pointee = .haveData; return self.voice.buffers[0]
                }
                state.pointee = .endOfStream; return nil
            } catch { sourceError = error; state.pointee = .endOfStream; return nil }
        }
        if let sourceError { throw sourceError }
        if let conversionError { throw conversionError }
        frames += Int64(output.frameLength)
        switch status {
        case .haveData: guard output.frameLength > 0 else { throw AudioFailure("WAV conversion did not advance") }
        case .endOfStream:
            ended = true
            guard frames >= minimumFrames else { throw AudioFailure("WAV conversion ended before its source clock") }
        case .inputRanDry: throw AudioFailure("WAV conversion exhausted its admitted source")
        case .error: throw AudioFailure("WAV conversion failed")
        @unknown default: throw AudioFailure("unknown WAV conversion status")
        }
        return output
    }
}

func renderWaveArrangement(_ plan: Plan, output path: String) throws {
    try plan.validate()
    guard plan.loop == nil, plan.practice == nil, plan.midi == nil, plan.ump == nil, plan.umpRegions == nil else {
        throw AudioFailure("WAV export needs a linear prepared audio arrangement")
    }
    let rate = 44100.0
    let channels = max(1, max(plan.assets.map(\.channels).max() ?? 1, plan.regions.compactMap { $0.audioChannel?.output }.max() ?? 1))
    guard channels <= UInt32(UInt16.max) else { throw AudioFailure("WAV export channel count exceeds its format") }
    let tag = channels == 1 ? kAudioChannelLayoutTag_Mono : channels == 2 ? kAudioChannelLayoutTag_Stereo : kAudioChannelLayoutTag_DiscreteInOrder | channels
    guard let layout = AVAudioChannelLayout(layoutTag: tag) else { throw AudioFailure("WAV export channel layout is unavailable") }
    let format = AVAudioFormat(standardFormatWithSampleRate: rate, channelLayout: layout)
    let capacity = AVAudioFrameCount(64 * 1024 / MemoryLayout<Float>.size)
    for asset in plan.assets {
        let file = try FileHandle(forReadingFrom: URL(fileURLWithPath: asset.path)); defer { try? file.close() }
        var hash = SHA256()
        while try autoreleasepool(invoking: {
            guard let bytes = try file.read(upToCount: 64 * 1024), !bytes.isEmpty else { return false }
            hash.update(data: bytes); return true
        }) {}
        guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == asset.sha256 else {
            throw AudioFailure("WAV source changed before export admission")
        }
    }
    let voices = try plan.regions.map { region -> ExportVoice in
        guard let asset = plan.assets.first(where: { $0.id == region.asset }) else { throw AudioFailure("missing WAV export source") }
        return try ExportVoice(region: region, asset: asset, format: format, capacity: capacity)
    }
    let total = voices.map(\.end).max() ?? 0
    guard total > 0, UInt128(total) * UInt128(channels) * 4 <= UInt128(UInt32.max - 36) else { throw AudioFailure("WAV export exceeds the RIFF data size range or has no audio frames") }
    let destination = URL(fileURLWithPath: path)
    let stage = destination.deletingLastPathComponent().appendingPathComponent(".masc-wave-\(UUID().uuidString).wav")
    defer { try? FileManager.default.removeItem(at: stage) }
    var peak: Float = 0
    try autoreleasepool {
        let file = try AVAudioFile(forWriting: stage, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        var position: Int64 = 0
        while position < total {
            try autoreleasepool {
                let count = AVAudioFrameCount(min(Int64(capacity), total - position))
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count), let data = buffer.floatChannelData else { throw AudioFailure("cannot allocate WAV export buffer") }
                buffer.frameLength = count
                for channel in 0..<Int(channels) { memset(data[channel], 0, Int(count) * MemoryLayout<Float>.size) }
                for source in voices where !source.ended && source.start < position + Int64(count) && source.end > position {
                    let first = max(position, source.start), requested = AVAudioFrameCount(min(position + Int64(count), source.end) - first)
                    let converted = try source.read(requested, format: format)
                    guard let samples = converted.floatChannelData else { throw AudioFailure("WAV conversion is not planar float") }
                    for channel in 0..<Int(channels) {
                        for frame in 0..<Int(converted.frameLength) {
                            let value = samples[channel][frame], index = Int(first - position) + frame
                            guard value.isFinite else { throw AudioFailure("WAV source contains non-finite samples") }
                            data[channel][index] += value
                        }
                    }
                }
                for channel in 0..<Int(channels) {
                    for frame in 0..<Int(count) {
                        let value = data[channel][frame]
                        guard value.isFinite else { throw AudioFailure("WAV export exceeds finite PCM range") }
                        peak = max(peak, abs(value))
                    }
                }
                try file.write(from: buffer); position += Int64(count)
            }
        }
    }
    guard Darwin.link(stage.path, destination.path) == 0 else { throw AudioFailure("cannot publish WAV export without replacing a file: errno \(errno)") }
    try audioEmit(["kind": "rendered", "path": path, "frames": total, "sampleRate": rate, "channels": channels, "peak": peak])
}

struct Options {
    enum Operation: String { case play, render }
    let operation: Operation
    var file: String?
    var output: String?
    var loop = false
    init() throws {
        var args = Array(CommandLine.arguments.dropFirst())
        guard let first = args.first, let operation = Operation(rawValue: first) else { throw AudioFailure("usage: music-arrangement play|render --file PLAN [--output UID|PATH]") }
        self.operation = operation
        args.removeFirst()
        while !args.isEmpty {
            switch args.removeFirst() {
            case "--file": guard file == nil, !args.isEmpty else { throw AudioFailure("--file requires one plan") }; file = args.removeFirst()
            case "--output": guard output == nil, !args.isEmpty else { throw AudioFailure("--output requires one UID") }; output = args.removeFirst()
            case "--loop": guard !loop else { throw AudioFailure("duplicate loop selection") }; loop = true
            default: throw AudioFailure("unknown arrangement playback option")
            }
        }
        guard let file, !file.isEmpty else { throw AudioFailure("missing arrangement plan") }
        if let output, output.isEmpty { throw AudioFailure("missing output UID") }
        if operation == .render { guard output != nil, !loop else { throw AudioFailure("render requires --output PATH and no --loop") } }
    }
}
#if !ARRANGEMENT_LIBRARY
@main enum ArrangementCommandLine {
static func main() {
_ = signal(SIGPIPE, SIG_IGN)
do {
    let extraction = Array(CommandLine.arguments.dropFirst())
    if extraction.first == "extract-ump-region" {
        guard extraction.count == 3, extraction[1] == "--file" else { throw MidiFailure("extract-ump-region requires --file PLAN") }
        let plan = try JSONDecoder().decode(UmpRegionExtraction.self, from: Data(contentsOf: URL(fileURLWithPath: extraction[2])))
        try audioEmit(plan.extract()); return
    }
    let options = try Options()
    let plan = try JSONDecoder().decode(Plan.self, from: Data(contentsOf: URL(fileURLWithPath: options.file!)))
    if options.operation == .render {
        _ = umask(0o077)
        try renderWaveArrangement(plan, output: options.output!)
        return
    }
    let transport = try ArrangementTransport(plan: plan, output: options.output, loop: options.loop)
    do { try transport.start() } catch { transport.finish(reason: "start-failed", error: error) }
    DispatchQueue.global().async {
        while let line = readLine() { DispatchQueue.main.async { transport.receive(line) } }
        DispatchQueue.main.async { transport.finish(reason: "eof") }
    }
    withExtendedLifetime(transport) { RunLoop.main.run() }
} catch {
    report(String(describing: error))
    do { try audioEmit(["kind": "error", "message": String(describing: error)]) } catch { report("audio event output failed: \(error)") }
    exit(1)
}

}
}

#endif

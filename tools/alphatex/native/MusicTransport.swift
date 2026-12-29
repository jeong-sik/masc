// One AVAudioEngine/AVAudioPlayerNode owns the WAV and every loop iteration.
// Playback, completion handling and teardown run on the main lifecycle.
import Foundation
import AVFoundation
import CoreAudio

enum Command: Decodable {
    case pause, resume, seek(Double), status, stop, replaceLoop(file: String, request: String)
    enum Keys: String, CodingKey { case kind, seconds, file, request }
    enum Kind: String, Decodable { case pause, resume, seek, status, stop, replaceLoop }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Keys.self)
        let kind = try values.decode(Kind.self, forKey: .kind)
        if kind != .seek && values.contains(.seconds) { throw AudioFailure("seconds is only valid for seek") }
        switch kind {
        case .replaceLoop:
            self = .replaceLoop(file: try values.decode(String.self, forKey: .file),
                                request: try values.decode(String.self, forKey: .request))
        case .pause: self = .pause
        case .resume: self = .resume
        case .seek: self = .seek(try values.decode(Double.self, forKey: .seconds))
        case .status: self = .status
        case .stop: self = .stop
        }
    }
}

// Decode only the admitted source frame window. This retains the original VST
// render and lets pause/seek/loop positions remain local to that window.
func readAudioWindow(_ audio: AVAudioFile, offsetFrames: Int64 = 0, frameCount: Int64? = nil) throws -> AVAudioPCMBuffer {
    guard offsetFrames >= 0, offsetFrames <= audio.length else { throw AudioFailure("audio window starts outside its source") }
    let count = frameCount ?? (audio.length - offsetFrames)
    guard count > 0, count <= audio.length - offsetFrames,
          let capacity = AVAudioFrameCount(exactly: count),
          let decoded = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: capacity) else {
        throw AudioFailure("audio window exceeds its source or PCM buffer resource")
    }
    audio.framePosition = offsetFrames
    try audio.read(into: decoded, frameCount: capacity)
    guard decoded.frameLength == capacity else { throw AudioFailure("audio decode did not supply all declared window frames") }
    return decoded
}

final class Transport {
    enum State { case prepared, playing, paused, stopped }
    let engine = AVAudioEngine()
    let player = AVAudioPlayerNode()
    var buffer: AVAudioPCMBuffer
    let device: OutputDevice
    let loop: Bool
    let duration: Double
    let frameRange: [String: Int64]?
    var state = State.prepared
    var originFrame: AVAudioFramePosition = 0
    var pausedFrame: AVAudioFramePosition = 0
    var generation: UInt64 = 0
    let listeners = DeviceListeners()
    var signals: [DispatchSourceSignal] = []
    var configurationObserver: NSObjectProtocol?

    init(file: URL, output: String?, loop: Bool, offsetFrames: Int64 = 0, frameCount: Int64? = nil) throws {
        device = try OutputDevice(output)
        self.loop = loop
        self.frameRange = frameCount.map { ["offsetFrames": offsetFrames, "frameCount": $0] }
        let audio = try AVAudioFile(forReading: file, commonFormat: .pcmFormatFloat32, interleaved: false)
        let decoded = try readAudioWindow(audio, offsetFrames: offsetFrames, frameCount: frameCount)
        buffer = decoded
        duration = Double(decoded.frameLength) / decoded.format.sampleRate
        guard duration.isFinite, duration > 0 else { throw AudioFailure("audio file has no finite playable duration") }
        engine.attach(player)
        try setDevice(device.object, of: engine.outputNode)
        try connect(engine, player, to: engine.mainMixerNode, format: decoded.format)
    }
    func checkOutput() throws {
        guard try deviceNumber(device.object, kAudioDevicePropertyDeviceIsAlive) != 0,
              try deviceChannels(device.object, kAudioObjectPropertyScopeOutput) > 0,
              try deviceString(device.object, kAudioDevicePropertyDeviceUID) == device.uid else {
            throw AudioFailure("selected output device was removed or lost its audio stream")
        }
        guard deviceID(of: engine.outputNode) == device.object else {
            throw AudioFailure("engine did not retain the selected output device")
        }
        if state == .playing || state == .paused {
            guard engine.isRunning else { throw AudioFailure("audio engine stopped after an output configuration change") }
        }
    }
    func monitor(_ object: AudioObjectID, _ key: AudioObjectPropertyAddress) throws {
        try listeners.observe(object, key) { [weak self] in
            guard let self, self.state != .stopped else { return }
            do { try self.checkOutput() }
            catch { self.finish(reason: "output-unavailable", error: error) }
        }
    }
    func schedule(from frame: AVAudioFramePosition) throws {
        generation &+= 1
        let scheduledGeneration = generation
        player.stop() // invalidates old scheduling; its completion cannot finish the new generation
        originFrame = frame
        pausedFrame = frame
        if frame > 0 {
            let remaining = AVAudioFrameCount(AVAudioFramePosition(buffer.frameLength) - frame)
            guard let tail = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: remaining),
                  let source = buffer.floatChannelData, let target = tail.floatChannelData else {
                throw AudioFailure("cannot allocate the seek-tail PCM buffer")
            }
            tail.frameLength = remaining
            for channel in 0..<Int(buffer.format.channelCount) {
                memcpy(target[channel], source[channel].advanced(by: Int(frame)), Int(remaining) * MemoryLayout<Float>.size)
            }
            if loop {
                player.scheduleBuffer(tail)
            } else {
                scheduleEnd(tail, generation: scheduledGeneration)
                return
            }
        }
        if loop {
            // Native buffer loops occur on the render timeline, without process,
            // decoder, callback or main-queue work at an iteration boundary.
            player.scheduleBuffer(buffer, at: nil, options: [.loops])
        } else { scheduleEnd(buffer, generation: scheduledGeneration) }
    }
    func scheduleEnd(_ audio: AVAudioPCMBuffer, generation expected: UInt64) {
        player.scheduleBuffer(audio, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.generation == expected, self.state != .stopped else { return }
                self.pausedFrame = AVAudioFramePosition(self.buffer.frameLength)
                self.finish(reason: "finished")
            }
        }
    }
    func positionFrame() -> AVAudioFramePosition {
        guard state == .playing else { return pausedFrame }
        guard let render = player.lastRenderTime, let time = player.playerTime(forNodeTime: render) else { return originFrame }
        let elapsed = max(0, time.sampleTime)
        let position = originFrame + elapsed
        return loop ? position % AVAudioFramePosition(buffer.frameLength) : min(position, AVAudioFramePosition(buffer.frameLength))
    }
    func start() throws {
        try checkOutput()
        try monitor(device.object, address(kAudioDevicePropertyDeviceIsAlive))
        try monitor(device.object, address(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput))
        try monitor(AudioObjectID(kAudioObjectSystemObject), address(kAudioHardwarePropertyDevices))
        signals = onStopSignals { [weak self] in self?.finish(reason: "signal") }
        try schedule(from: 0)
        engine.prepare()
        try engine.start()
        configurationObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
            object: engine, queue: .main) { [weak self] _ in
                guard let self, self.state != .stopped else { return }
                do { try self.checkOutput() }
                catch { self.finish(reason: "output-configuration-changed", error: error) }
            }
        try play(player)
        guard player.isPlaying, engine.isRunning else { throw AudioFailure("audio engine could not start playback") }
        state = .playing
        try checkOutput()
        publish()
    }
    func snapshot(_ kind: String) -> [String: Any] {
        var value: [String: Any] = ["kind": kind, "currentTime": Double(positionFrame()) / buffer.format.sampleRate, "duration": duration,
                                  "device": device.json, "loop": loop]
        if let frameRange { value["frameRange"] = frameRange }
        return value
    }
    func publish() {
        guard state != .stopped else { return }
        do { try emit(snapshot(state == .playing ? "playing" : "paused")) }
        catch { finish(reason: "event-output-failed", error: error, publish: false) }
    }
    func receive(_ line: String) {
        guard state != .stopped else { return }
        do {
            let command = try JSONDecoder().decode(Command.self, from: Data(line.utf8))
            try checkOutput()
            switch command {
            case .pause:
                if state == .playing { pausedFrame = positionFrame(); player.pause(); state = .paused }
            case .resume:
                try play(player)
                guard player.isPlaying else { throw AudioFailure("audio engine could not resume playback") }
                state = .playing
            case .seek(let seconds):
                guard seconds.isFinite, seconds >= 0, seconds <= duration else {
                    throw AudioFailure("seek seconds must be inside the audio file duration")
                }
                if seconds == duration && !loop { pausedFrame = AVAudioFramePosition(buffer.frameLength); finish(reason: "finished"); return }
                let frame = seconds == duration ? 0 : min(AVAudioFramePosition(seconds * buffer.format.sampleRate), AVAudioFramePosition(buffer.frameLength) - 1)
                let playing = state == .playing
                try schedule(from: frame)
                if playing { try play(player) }
            case .replaceLoop(let file, let request):
                var receipt = snapshot(state == .playing ? "playing" : "paused")
                receipt["loopRequest"] = request
                do {
                    guard loop, let range = frameRange, let offset = range["offsetFrames"],
                          let count = range["frameCount"] else { throw AudioFailure("Select a PCM loop first") }
                    let audio = try AVAudioFile(forReading: URL(fileURLWithPath: file), commonFormat: .pcmFormatFloat32, interleaved: false)
                    let next = try readAudioWindow(audio, offsetFrames: offset, frameCount: count)
                    guard next.format == buffer.format && next.frameLength == buffer.frameLength else {
                        throw AudioFailure("The replacement must have the same sample format and loop length")
                    }
                    // Both buffers have identical frame windows. Preserve the native
                    // loop phase and let the audio node choose the sample boundary.
                    player.scheduleBuffer(next, at: nil, options: [.loops, .interruptsAtLoop])
                    buffer = next
                } catch { receipt["loopError"] = String(describing: error) }
                try emit(receipt)
                return
            case .status: break
            case .stop: finish(reason: "stop"); return
            }
            try checkOutput()
            publish()
        } catch { finish(reason: "command-failed", error: error) }
    }
    func finish(reason: String, error: Error? = nil, publish: Bool = true) {
        guard state != .stopped else { return }
        var stopped = snapshot("stopped")
        if reason == "finished" { stopped["currentTime"] = duration }
        state = .stopped
        generation &+= 1
        player.stop()
        engine.stop()
        if let observer = configurationObserver { NotificationCenter.default.removeObserver(observer); configurationObserver = nil }
        listeners.cancel()
        for source in signals { source.cancel() }
        signals.removeAll()
        var failed = error != nil
        stopped["reason"] = reason
        stopped["success"] = !failed
        if let error { report(String(describing: error)) }
        if publish {
            do {
                if let error { try emit(["kind": "error", "message": String(describing: error)]) }
                try emit(stopped)
            } catch { failed = true; report("transport event output failed: \(error)") }
        }
        exit(failed ? 1 : 0)
    }
}

struct Options {
    var file: String?
    var output: String?
    var loop = false
    var offsetFrames: Int64?
    var frameCount: Int64?
    init() throws {
        var args = Array(CommandLine.arguments.dropFirst())
        guard args.first == "play" else { throw AudioFailure("usage: music-transport play --file WAV [--output UID] [--loop]") }
        args.removeFirst()
        while !args.isEmpty {
            switch args.removeFirst() {
            case "--file":
                guard file == nil, !args.isEmpty else { throw AudioFailure("--file requires one WAV path") }
                file = args.removeFirst()
            case "--output":
                guard output == nil, !args.isEmpty else { throw AudioFailure("--output requires one device UID") }
                output = args.removeFirst()
            case "--loop":
                guard !loop else { throw AudioFailure("duplicate --loop option") }
                loop = true
            case "--offset-frames":
                guard offsetFrames == nil, !args.isEmpty, let value = Int64(args.removeFirst()), value >= 0 else { throw AudioFailure("--offset-frames requires a nonnegative frame position") }
                offsetFrames = value
            case "--frame-count":
                guard frameCount == nil, !args.isEmpty, let value = Int64(args.removeFirst()), value > 0 else { throw AudioFailure("--frame-count requires a positive frame count") }
                frameCount = value
            default: throw AudioFailure("unknown transport option")
            }
        }
        guard let file, !file.isEmpty else { throw AudioFailure("--file requires a WAV path") }
        if let output, output.isEmpty { throw AudioFailure("--output requires a device UID") }
        guard (offsetFrames == nil) == (frameCount == nil) else { throw AudioFailure("audio window requires both offset and frame count") }
    }
}

/// A warm SoundFont sampler for editor note entry. CoreAudio owns rendering;
/// the command stream only selects presets and starts or releases notes.
private func audition(_ args: [String]) throws {
    guard (args.count == 2 || args.count == 4), args[0] == "--font",
          args.count != 4 || args[2] == "--output" else {
        throw AudioFailure("audition --font SF2 [--output UID]")
    }
    let font = URL(fileURLWithPath: args[1])
    let device = try OutputDevice(args.count == 4 ? args[3] : nil)
    let engine = AVAudioEngine(), sampler = AVAudioUnitSampler()
    engine.attach(sampler)
    try setDevice(device.object, of: engine.outputNode)
    try connect(engine, sampler, to: engine.mainMixerNode, format: nil)
    try engine.start()
    defer { engine.stop() }
    struct Note: Decodable {
        enum Kind: String, Decodable { case on, off }
        let kind: Kind
        let id: Int
        let channel, program, pitch, velocity: UInt8?
    }
    var previous: (pitch: UInt8, channel: UInt8, id: Int)?
    var lastBank: UInt8?, lastProgram: UInt8?
    try emit(["kind": "ready", "device": device.json])
    while let line = readLine() {
        let note = try JSONDecoder().decode(Note.self, from: Data(line.utf8))
        switch note.kind {
        case .on:
            guard let channel = note.channel, channel < 16, let pitch = note.pitch, pitch < 128,
                  let velocity = note.velocity, velocity > 0 && velocity < 128,
                  let program = note.program, program < 128 else { throw AudioFailure("Invalid audition note") }
            if let prior = previous { sampler.stopNote(prior.pitch, onChannel: prior.channel) }
            let bank = UInt8(channel == 9 ? kAUSampler_DefaultPercussionBankMSB : kAUSampler_DefaultMelodicBankMSB)
            if bank != lastBank || program != lastProgram {
                try sampler.loadSoundBankInstrument(at: font, program: program, bankMSB: bank,
                                                    bankLSB: UInt8(kAUSampler_DefaultBankLSB))
                lastBank = bank; lastProgram = program
            }
            sampler.startNote(pitch, withVelocity: velocity, onChannel: channel)
            previous = (pitch, channel, note.id)
            try emit(["kind": "on", "id": note.id])
        case .off:
            if let prior = previous, note.id == prior.id {
                sampler.stopNote(prior.pitch, onChannel: prior.channel); previous = nil
            }
        }
    }
    if let prior = previous { sampler.stopNote(prior.pitch, onChannel: prior.channel) }
}

@main enum MusicTransportMain {
    static func main() {
        _ = signal(SIGPIPE, SIG_IGN)
        do {
            if CommandLine.arguments.dropFirst().first == "audition" {
                try audition(Array(CommandLine.arguments.dropFirst(2)))
                exit(0)
            }
            let options = try Options()
            let transport = try Transport(file: URL(fileURLWithPath: options.file!), output: options.output, loop: options.loop,
                                          offsetFrames: options.offsetFrames ?? 0, frameCount: options.frameCount)
            do { try transport.start() }
            catch { transport.finish(reason: "start-failed", error: error) }
            readCommands { transport.receive($0) } end: { transport.finish(reason: "eof") }
            withExtendedLifetime(transport) { RunLoop.main.run() }
        } catch {
            report(String(describing: error))
            do { try emit(["kind": "error", "message": String(describing: error)]) }
            catch { report("transport event output failed: \(error)") }
            exit(1)
        }
    }
}

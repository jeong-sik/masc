import CAlsa
import Foundation

struct AudioDevice {
    let uid: String
    let name: String
    let inputs: Int
    let outputs: Int
    var json: [String: Any] { ["id": uid, "name": name, "inputs": inputs, "outputs": outputs] }
}

// The default device, which a sound server usually provides, and every device
// of every card. A device that cannot be used now is reported instead: another
// program holds it, or its ID names two cards.
func audioDevices() throws -> [AudioDevice] {
    // Beyond stereo, the default device only repeats or invents channels.
    var devices = [AudioDevice(uid: OutputDevice.systemDefault, name: OutputDevice.systemDefault,
        inputs: min(2, (try? channels(OutputDevice.systemDefault, SND_PCM_STREAM_CAPTURE)) ?? 0),
        outputs: min(2, (try? channels(OutputDevice.systemDefault, SND_PCM_STREAM_PLAYBACK)) ?? 0))]
    let cards = try SoundCard.connected()
    for card in cards {
        guard cards.filter({ $0.uid(device: 0) == card.uid(device: 0) }).count == 1 else {
            report("several sound cards are named \(card.name) and nothing tells them apart; connect one of them at a time to use it")
            continue
        }
        let label = card.usb.title(card.name, shared: cards.filter { $0.name == card.name }.count > 1)
        var control: OpaquePointer?, info: OpaquePointer?
        try audioChecked(snd_ctl_open(&control, "hw:\(card.index)", 0), "open sound card \(card.index)")
        defer { snd_ctl_close(control) }
        try audioChecked(snd_pcm_info_malloc(&info), "allocate device description")
        defer { snd_pcm_info_free(info) }
        var device: Int32 = -1
        while case let status = snd_ctl_pcm_next_device(control, &device), try audioChecked(status, "list audio devices") >= 0, device >= 0 {
            var name = label, counts = [0, 0]
            for (index, direction) in [SND_PCM_STREAM_CAPTURE, SND_PCM_STREAM_PLAYBACK].enumerated() {
                snd_pcm_info_set_device(info, UInt32(device)); snd_pcm_info_set_subdevice(info, 0); snd_pcm_info_set_stream(info, direction)
                let described = snd_ctl_pcm_info(control, info)
                if described == -ENOENT { continue }
                try audioChecked(described, "describe audio device")
                name = "\(label) \(String(cString: snd_pcm_info_get_name(info)))"
                do { counts[index] = try channels("hw:CARD=\(card.id),DEV=\(device)", direction) }
                catch { report(String(describing: error)) }
            }
            if counts != [0, 0] {
                devices.append(AudioDevice(uid: card.uid(device: device), name: name, inputs: counts[0], outputs: counts[1]))
            }
        }
    }
    return devices.filter { $0.inputs > 0 || $0.outputs > 0 }
}
private func channels(_ name: String, _ direction: snd_pcm_stream_t) throws -> Int {
    var handle: OpaquePointer?, parameters: OpaquePointer?, count: UInt32 = 0
    try audioChecked(snd_pcm_open(&handle, name, direction, Int32(SND_PCM_NONBLOCK)), "open audio device \(name)")
    defer { snd_pcm_close(handle) }
    try audioChecked(snd_pcm_hw_params_malloc(&parameters), "allocate audio parameters")
    defer { snd_pcm_hw_params_free(parameters) }
    try audioChecked(snd_pcm_hw_params_any(handle, parameters), "read audio device parameters")
    try audioChecked(snd_pcm_hw_params_get_channels_max(parameters, &count), "read audio device channels")
    return Int(count)
}

func recordingFile(_ url: URL, format: AVAudioFormat) throws -> AVAudioFile {
    try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
}

// One input stream and the thread that reads it.
private final class AlsaInput {
    private static let period = 256, periods = 16
    private let stream: AlsaStream, lock = NSLock(), ended = DispatchSemaphore(value: 0)
    private var cancelled = false, failure: Error?, started = false
    let format: AVAudioFormat
    var period: Int { stream.period }
    var problem: Error? { lock.withLock { failure } }
    init(_ device: AudioDevice) throws {
        stream = try AlsaStream(device.uid, SND_PCM_STREAM_CAPTURE, channels: device.inputs, period: Self.period, periods: Self.periods)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: stream.rate, channels: UInt32(stream.channels)) else {
            throw AudioFailure("input device has no usable audio stream")
        }
        self.format = format
    }
    // `receive` gets each period with the time at which its first frame was
    // recorded; `failed` runs once, after the last one.
    func start(receive: @escaping (AVAudioPCMBuffer, UInt64) -> Void, failed: @escaping (Error) -> Void) throws {
        try audioChecked(snd_pcm_prepare(stream.handle), "prepare audio input")
        try audioChecked(snd_pcm_start(stream.handle), "start audio input")
        started = true
        let thread = Thread { [self] in
            do { try read(receive) } catch { lock.withLock { failure = error } }
            ended.signal()
            if let problem { failed(problem) }
        }
        thread.name = "audio-input"
        thread.start()
    }
    // Returns after the last period has been received.
    func stop() {
        guard started else { return }
        started = false
        lock.withLock { cancelled = true }
        ended.wait()
        snd_pcm_drop(stream.handle)
    }
    private func read(_ receive: (AVAudioPCMBuffer, UInt64) -> Void) throws {
        let frames = stream.period, channels = stream.channels
        guard let block = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(frames)), let samples = block.floatChannelData else {
            throw AudioFailure("cannot allocate audio input buffer")
        }
        var interleaved = [Float](repeating: 0, count: frames * channels)
        while !lock.withLock({ cancelled }) {
            switch try stream.waitForPeriod() {
            case .waiting: continue
            // Whatever the card recorded meanwhile is gone.
            case .broken: throw AudioFailure("audio input overran; sound was lost")
            case .ready: break
            }
            var delay: snd_pcm_sframes_t = 0
            try audioChecked(snd_pcm_delay(stream.handle, &delay), "read audio input position")
            let now = HostClock.now(), count = snd_pcm_readi(stream.handle, &interleaved, snd_pcm_uframes_t(frames))
            guard count != -Int(EPIPE), count != -Int(ESTRPIPE) else { throw AudioFailure("audio input overran; sound was lost") }
            if count == -Int(EAGAIN) || count == -Int(EINTR) || count == 0 { continue }
            try audioChecked(Int32(count), "read audio input")
            for channel in 0..<channels { for frame in 0..<Int(count) { samples[channel][frame] = interleaved[frame * channels + channel] } }
            block.frameLength = UInt32(count)
            receive(block, now - UInt64(Double(max(0, delay)) / stream.rate * 1e9))
        }
    }
}

// The route from the selected input to the recording and to a monitoring output.
final class CaptureRoute {
    let input: AudioDevice, output: AudioDevice?
    private(set) var format: AVAudioFormat?
    private let engine = AVAudioEngine()
    private var source: AlsaInput?, playback: AlsaPlayback?, monitor: MonitorNode?
    private var configurationObserver: NSObjectProtocol?
    private var record: ((AVAudioPCMBuffer, UInt64) -> Void)?, handOver: (() -> Void)?
    private var changed: () -> Void = {}, lost: (Error) -> Void = { _ in }
    // A shorter period than playback uses: a player hears this delay.
    private static let monitorPeriod = 256
    func monitorTiming() throws -> MonitorTiming {
        guard let source, let playback, source.period > 0, playback.bufferFrames > 0,
              playback.rate.isFinite, playback.rate > 0 else {
            throw AudioFailure("cannot read the selected monitoring streams")
        }
        return .buffers(inputPeriodFrames: source.period, outputBufferFrames: playback.bufferFrames,
                        outputSampleRate: playback.rate)
    }
    init(input: AudioDevice, output: AudioDevice?) { self.input = input; self.output = output }

    // Opens the devices and returns the format of the recorded blocks.
    func open() throws -> AVAudioFormat {
        let source = try AlsaInput(input), format = source.format
        self.source = source; self.format = format
        if let output {
            let playback = try AlsaPlayback(output.uid, channels: output.outputs, period: Self.monitorPeriod)
            let monitor = MonitorNode(format, outputRate: playback.rate)
            engine.outputNode.playback = playback
            engine.attach(monitor)
            try connect(engine, monitor, to: engine.mainMixerNode, format: format)
            self.playback = playback; self.monitor = monitor
        }
        return format
    }
    // Blocks of `frames` frames on the input's thread, and what is left of the
    // last one from `stop`.
    func record(frames: AVAudioFrameCount, _ receive: @escaping (AVAudioPCMBuffer, AVAudioTime) -> Void) throws {
        guard let source, let block = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: frames + UInt32(source.period)),
              let target = block.floatChannelData else { throw AudioFailure("cannot allocate the recording block") }
        let format = source.format
        var position: AVAudioFramePosition = 0, host: UInt64 = 0
        let handOver = {
            guard block.frameLength > 0 else { return }
            receive(block, AVAudioTime(hostTime: host, sampleTime: position, atRate: format.sampleRate))
            position += Int64(block.frameLength); block.frameLength = 0
        }
        self.handOver = handOver
        record = { period, periodHost in
            guard let samples = period.floatChannelData else { return }
            if block.frameLength == 0 { host = periodHost }
            for channel in 0..<Int(format.channelCount) {
                (target[channel] + Int(block.frameLength)).update(from: samples[channel], count: Int(period.frameLength))
            }
            block.frameLength += period.frameLength
            if block.frameLength >= frames { handOver() }
        }
    }
    // `changed` asks for a `check`; `lost` says why the input is gone.
    func observe(changed: @escaping () -> Void, lost: @escaping (Error) -> Void) throws {
        self.changed = changed; self.lost = lost
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { _ in changed() }
    }
    func start() throws {
        guard let source else { throw AudioFailure("the recording route is not open") }
        let record = record, monitor = monitor
        try source.start(receive: { block, host in
            record?(block, host)
            if let monitor, let samples = block.floatChannelData { monitor.append(samples, frames: Int(block.frameLength), host: host) }
        }, failed: lost)
        if output != nil { try engine.start() }
    }
    // The selected devices still play and record through this route.
    func check() throws {
        if let problem = source?.problem { throw problem }
        _ = try SoundCard.find(input.uid)
        guard let output else { return }
        _ = try SoundCard.find(output.uid)
        guard engine.isRunning else { throw AudioFailure("selected monitoring output is unavailable or changed") }
    }
    // No block arrives after this returns.
    func stop() {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        configurationObserver = nil
        source?.stop()
        handOver?()
        engine.stop()
    }
    func close() throws { source = nil; playback = nil }
}

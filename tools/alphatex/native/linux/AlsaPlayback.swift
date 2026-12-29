import CAlsa
import Foundation

@discardableResult
func audioChecked(_ status: Int32, _ operation: String) throws -> Int32 {
    guard status >= 0 else { throw AudioFailure("\(operation): \(String(cString: snd_strerror(status)))") }
    return status
}

extension SoundCard {
    static func connected() throws -> [SoundCard] {
        var found: [SoundCard] = [], index: Int32 = -1
        while try audioChecked(snd_card_next(&index), "list sound cards") >= 0, index >= 0 {
            var control: OpaquePointer?, info: OpaquePointer?
            // A card that cannot be opened cannot be used; it may just have left.
            do { try audioChecked(snd_ctl_open(&control, "hw:\(index)", 0), "open sound card \(index)") }
            catch { report(String(describing: error)); continue }
            defer { snd_ctl_close(control) }
            try audioChecked(snd_ctl_card_info_malloc(&info), "allocate card description")
            defer { snd_ctl_card_info_free(info) }
            try audioChecked(snd_ctl_card_info(control, info), "describe sound card \(index)")
            found.append(SoundCard(index: index, id: String(cString: snd_ctl_card_info_get_id(info)),
                                   name: String(cString: snd_ctl_card_info_get_name(info)), usb: UsbIdentity(card: index)))
        }
        return found
    }
    static func find(_ uid: String) throws -> (card: SoundCard?, pcm: String) { try find(uid, in: connected) }
}

// One open ALSA stream of interleaved Float32. ALSA's plug layer converts when
// the hardware has another format.
final class AlsaStream {
    static let preferredRate: UInt32 = 48000
    let handle: OpaquePointer
    let rate: Double, channels: Int, period: Int, bufferFrames: Int
    init(_ uid: String, _ direction: snd_pcm_stream_t, channels wanted: Int, period frames: Int, periods: Int) throws {
        let name = try SoundCard.find(uid).pcm
        let what = direction == SND_PCM_STREAM_PLAYBACK ? "audio output" : "audio input"
        var opened: OpaquePointer?
        try audioChecked(snd_pcm_open(&opened, name, direction, 0), "open \(what) \(name)")
        guard let handle = opened else { throw AudioFailure("\(what) \(name) did not open") }
        var rate = Self.preferredRate, channels = UInt32(wanted), period = snd_pcm_uframes_t(frames), buffer = snd_pcm_uframes_t(0)
        do {
            var hardware: OpaquePointer?, software: OpaquePointer?
            try audioChecked(snd_pcm_hw_params_malloc(&hardware), "allocate audio parameters")
            defer { snd_pcm_hw_params_free(hardware) }
            try audioChecked(snd_pcm_hw_params_any(handle, hardware), "read \(what) parameters")
            try audioChecked(snd_pcm_hw_params_set_access(handle, hardware, SND_PCM_ACCESS_RW_INTERLEAVED), "set \(what) access")
            try audioChecked(snd_pcm_hw_params_set_format(handle, hardware, SND_PCM_FORMAT_FLOAT_LE), "set \(what) format")
            try audioChecked(snd_pcm_hw_params_set_channels_near(handle, hardware, &channels), "set \(what) channels")
            try audioChecked(snd_pcm_hw_params_set_rate_near(handle, hardware, &rate, nil), "set \(what) rate")
            try audioChecked(snd_pcm_hw_params_set_period_size_near(handle, hardware, &period, nil), "set \(what) period")
            buffer = period * snd_pcm_uframes_t(periods)
            try audioChecked(snd_pcm_hw_params_set_buffer_size_near(handle, hardware, &buffer), "set \(what) buffer")
            try audioChecked(snd_pcm_hw_params(handle, hardware), "apply \(what) parameters")
            guard period > 0, buffer >= period * 2 else { throw AudioFailure("\(what) \(name) has no usable buffer") }
            // An output starts by itself once every whole period is filled.
            try audioChecked(snd_pcm_sw_params_malloc(&software), "allocate audio start parameters")
            defer { snd_pcm_sw_params_free(software) }
            try audioChecked(snd_pcm_sw_params_current(handle, software), "read audio start parameters")
            try audioChecked(snd_pcm_sw_params_set_start_threshold(handle, software, buffer / period * period), "set audio start threshold")
            try audioChecked(snd_pcm_sw_params_set_avail_min(handle, software, period), "set audio wake threshold")
            // What was played turns silent, or a device that runs dry plays the
            // oldest part of its buffer again until it has stopped.
            var boundary: snd_pcm_uframes_t = 0
            try audioChecked(snd_pcm_sw_params_get_boundary(software, &boundary), "read audio buffer boundary")
            try audioChecked(snd_pcm_sw_params_set_silence_threshold(handle, software, 0), "set audio silence threshold")
            try audioChecked(snd_pcm_sw_params_set_silence_size(handle, software, boundary), "set audio silence")
            try audioChecked(snd_pcm_sw_params(handle, software), "apply audio start parameters")
        } catch { snd_pcm_close(handle); throw error }
        self.handle = handle; self.rate = Double(rate); self.channels = Int(channels)
        self.period = Int(period); bufferFrames = Int(buffer)
    }
    deinit { snd_pcm_close(handle) }
    enum Progress { case ready, waiting, broken }
    // Waits for one period, but a bounded time, so that its thread can notice
    // a stop. `broken` means that the stream ran over or dry.
    func waitForPeriod() throws -> Progress {
        let available = snd_pcm_avail_update(handle)
        if available >= period { return .ready }
        let status = available < 0 ? Int32(available) : snd_pcm_wait(handle, 50)
        if status == -EPIPE || status == -ESTRPIPE { return .broken }
        try audioChecked(status, "wait for the audio device")
        return .waiting
    }
}

// A playback stream. Three periods are the shortest queue that still leaves
// two while one is being filled.
final class AlsaPlayback {
    private let stream: AlsaStream
    private var handle: OpaquePointer { stream.handle }
    var rate: Double { stream.rate }
    var channels: Int { stream.channels }
    var period: Int { stream.period }
    var latency: Double { Double(stream.bufferFrames) / rate }
    // About 11 ms at the preferred rate.
    init(_ uid: String, channels: Int = 2, period: Int = 512) throws {
        stream = try AlsaStream(uid, SND_PCM_STREAM_PLAYBACK, channels: channels, period: period, periods: 3)
    }
    // Queues silence for every period but the last, so the first one written
    // starts the device and the engine asks its sources for one period at a
    // time. A live source has no more than that when it begins.
    func prepare() throws {
        try audioChecked(snd_pcm_prepare(handle), "prepare audio output")
        let frames = (stream.bufferFrames / period - 1) * period
        guard try write([Float](repeating: 0, count: frames * channels), frames: frames) else { throw AudioFailure("audio output stopped before it started") }
    }
    // Starts the device before its queue is full.
    func start() throws {
        guard snd_pcm_state(handle) == SND_PCM_STATE_PREPARED else { return }
        try audioChecked(snd_pcm_start(handle), "start audio output")
    }
    // Discards what has not been heard.
    func drop() { snd_pcm_drop(handle) }
    func waitForPeriod() throws -> AlsaStream.Progress { try stream.waitForPeriod() }
    // When the next written frame is heard.
    func nextHostTime() -> UInt64 {
        var delay: snd_pcm_sframes_t = 0
        let queued = snd_pcm_delay(handle, &delay) >= 0 ? max(0, delay) : max(0, stream.bufferFrames - max(0, snd_pcm_avail_update(handle)))
        return HostClock.now() + UInt64(Double(queued) / rate * 1e9)
    }
    // False after an underrun: the frames were not played.
    func write(_ samples: UnsafePointer<Float>, frames: Int) throws -> Bool {
        var written = 0
        while written < frames {
            let count = snd_pcm_writei(handle, samples + written * channels, snd_pcm_uframes_t(frames - written))
            if count == -Int(EPIPE) || count == -Int(ESTRPIPE) { return false }
            if count == -Int(EAGAIN) || count == -Int(EINTR) { continue }
            guard count >= 0 else { throw AudioFailure("write audio output: \(String(cString: snd_strerror(Int32(count))))") }
            written += count
        }
        return true
    }
}

// The output chosen by its ID, or the system's default output.
struct OutputDevice {
    static let systemDefault = "default"
    let uid: String
    let name: String
    let playback: AlsaPlayback
    var channels: Int { playback.channels }
    var json: [String: Any] { ["id": uid, "name": name, "outputs": channels] }
    init(_ requested: String?) throws {
        uid = requested ?? Self.systemDefault
        playback = try AlsaPlayback(uid)
        name = try SoundCard.find(uid).card?.name ?? uid
    }
    func select(for engine: AVAudioEngine) throws { engine.outputNode.playback = playback }
    func check(_ engine: AVAudioEngine) throws {
        _ = try SoundCard.find(uid)
        guard engine.outputNode.playback === playback else { throw AudioFailure("audio engine did not retain the selected output") }
    }
    func currentChannels() throws -> Int { channels }
    func bufferFrames() throws -> UInt32 { UInt32(playback.period) }
}

// A device that goes away fails the engine's next write, and the engine then
// posts AVAudioEngineConfigurationChange. ALSA announces nothing else.
final class DeviceListeners {
    func observe(_ device: OutputDevice, _ changed: @escaping () -> Void) throws {}
    func cancel() {}
}

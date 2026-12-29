import Foundation

// The part of AVFAudio that the music programs use, for systems without it.
// Names and meanings are Apple's, so one program source serves both. Every
// buffer is planar Float32, the only format the programs ask for.
typealias AVAudioFramePosition = Int64
typealias AVAudioFrameCount = UInt32
typealias AVAudioChannelCount = UInt32
typealias AudioChannelLayoutTag = UInt32

let kAudioChannelLayoutTag_Mono: AudioChannelLayoutTag = 100 << 16 | 1
let kAudioChannelLayoutTag_Stereo: AudioChannelLayoutTag = 101 << 16 | 2
let kAudioChannelLayoutTag_DiscreteInOrder: AudioChannelLayoutTag = 147 << 16

enum AVAudioCommonFormat { case pcmFormatFloat32 }

// A tag holds its channel count in the low 16 bits.
final class AVAudioChannelLayout {
    let layoutTag: AudioChannelLayoutTag
    var channelCount: AVAudioChannelCount { layoutTag & 0xffff }
    init?(layoutTag: AudioChannelLayoutTag) {
        guard layoutTag & 0xffff > 0 else { return nil }
        self.layoutTag = layoutTag
    }
}

final class AVAudioFormat: Equatable {
    let sampleRate: Double
    let channelCount: AVAudioChannelCount
    let channelLayout: AVAudioChannelLayout?
    let commonFormat = AVAudioCommonFormat.pcmFormatFloat32, isInterleaved = false
    var settings: [String: Any] { ["AVSampleRateKey": sampleRate, "AVNumberOfChannelsKey": channelCount] }
    init(standardFormatWithSampleRate rate: Double, channelLayout layout: AVAudioChannelLayout) {
        sampleRate = rate; channelCount = layout.channelCount; channelLayout = layout
    }
    init?(standardFormatWithSampleRate rate: Double, channels: AVAudioChannelCount) {
        guard rate > 0, channels > 0 else { return nil }
        sampleRate = rate; channelCount = channels; channelLayout = nil
    }
    static func == (a: AVAudioFormat, b: AVAudioFormat) -> Bool { a.sampleRate == b.sampleRate && a.channelCount == b.channelCount }
}

final class AVAudioPCMBuffer {
    let format: AVAudioFormat
    let frameCapacity: AVAudioFrameCount
    var frameLength: AVAudioFrameCount = 0 { didSet { precondition(frameLength <= frameCapacity, "audio buffer length exceeds its capacity") } }
    private let samples: UnsafeMutablePointer<Float>
    private let channels: UnsafeMutablePointer<UnsafeMutablePointer<Float>>
    var floatChannelData: UnsafePointer<UnsafeMutablePointer<Float>>? { UnsafePointer(channels) }
    init?(pcmFormat: AVAudioFormat, frameCapacity: AVAudioFrameCount) {
        let count = Int(pcmFormat.channelCount), (total, overflow) = Int(frameCapacity).multipliedReportingOverflow(by: count)
        guard !overflow else { return nil }
        format = pcmFormat; self.frameCapacity = frameCapacity
        samples = .allocate(capacity: total); samples.initialize(repeating: 0, count: total)
        channels = .allocate(capacity: count)
        for channel in 0..<count { (channels + channel).initialize(to: samples + channel * Int(frameCapacity)) }
    }
    deinit { channels.deallocate(); samples.deallocate() }
}

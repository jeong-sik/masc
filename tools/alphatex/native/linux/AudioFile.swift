import Foundation

// WAV files as planar Float32. Reading takes the encodings the music projects
// admit: 8, 16, 24 and 32-bit PCM, and 32 and 64-bit float. Writing is Float32.
final class AVAudioFile {
    private struct Encoding { let float: Bool; let bytes: Int }
    private static let headerBytes = 44, pcmTag: UInt16 = 1, floatTag: UInt16 = 3, extensibleTag: UInt16 = 0xfffe
    private let handle: FileHandle
    private let encoding: Encoding
    private let dataOffset: UInt64
    private let writable: Bool
    let processingFormat: AVAudioFormat
    private(set) var length: AVAudioFramePosition
    var framePosition: AVAudioFramePosition = 0
    private var frameBytes: Int { encoding.bytes * Int(processingFormat.channelCount) }

    init(forReading url: URL, commonFormat: AVAudioCommonFormat, interleaved: Bool) throws {
        guard !interleaved else { throw AudioFailure("audio files are read as planar samples") }
        let handle = try FileHandle(forReadingFrom: url)
        func bytes(at offset: UInt64, _ count: Int) throws -> [UInt8]? {
            try handle.seek(toOffset: offset)
            let data = try handle.read(upToCount: count) ?? Data()
            return data.count == count ? [UInt8](data) : nil
        }
        guard let riff = try bytes(at: 0, 12), riff[0..<4].elementsEqual("RIFF".utf8), riff[8..<12].elementsEqual("WAVE".utf8) else {
            throw AudioFailure("\(url.lastPathComponent) is not a WAV file")
        }
        let end = try handle.seekToEnd()
        var offset: UInt64 = 12, format: (Encoding, AVAudioFormat)?, data: (offset: UInt64, bytes: UInt64)?
        while data == nil || format == nil, let chunk = try bytes(at: offset, 8) {
            let size = UInt64(Self.integer(chunk[4..<8])), body = offset + 8
            if chunk[0..<4].elementsEqual("fmt ".utf8) {
                guard size >= 16, let fields = try bytes(at: body, Int(min(size, 40))) else { throw AudioFailure("WAV format is truncated") }
                format = try Self.format(fields)
            } else if chunk[0..<4].elementsEqual("data".utf8) {
                guard body + size <= end else { throw AudioFailure("WAV data is truncated") }
                data = (body, size)
            }
            offset = body + size + size % 2
        }
        guard let (encoding, processing) = format, let data else { throw AudioFailure("WAV file has no format or no data") }
        let frame = UInt64(encoding.bytes) * UInt64(processing.channelCount)
        guard data.bytes % frame == 0 else { throw AudioFailure("WAV data ends inside a frame") }
        self.handle = handle; self.encoding = encoding; processingFormat = processing
        dataOffset = data.offset; length = AVAudioFramePosition(data.bytes / frame); writable = false
    }
    private static func integer(_ bytes: ArraySlice<UInt8>) -> UInt32 { bytes.reversed().reduce(0) { $0 << 8 | UInt32($1) } }
    private static func format(_ fields: [UInt8]) throws -> (Encoding, AVAudioFormat) {
        var tag = UInt16(integer(fields[0..<2]))
        let channels = integer(fields[2..<4]), rate = integer(fields[4..<8]), align = Int(integer(fields[12..<14])), bits = Int(integer(fields[14..<16]))
        if tag == extensibleTag {
            guard fields.count >= 40 else { throw AudioFailure("WAV extensible format is truncated") }
            tag = UInt16(integer(fields[24..<26]))
        }
        let supported = tag == pcmTag && [8, 16, 24, 32].contains(bits) || tag == floatTag && [32, 64].contains(bits)
        guard supported, align == bits / 8 * Int(channels), let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: channels) else {
            throw AudioFailure("unsupported WAV format: tag \(tag), \(bits) bits, \(channels) channels")
        }
        return (Encoding(float: tag == floatTag, bytes: bits / 8), format)
    }

    // Reads to the end of the buffer, of `frameCount` or of the file.
    func read(into buffer: AVAudioPCMBuffer, frameCount: AVAudioFrameCount) throws {
        guard buffer.format == processingFormat, let target = buffer.floatChannelData else { throw AudioFailure("audio buffer differs from its file format") }
        let frames = Int(min(Int64(min(frameCount, buffer.frameCapacity)), max(0, length - framePosition)))
        try handle.seek(toOffset: dataOffset + UInt64(framePosition) * UInt64(frameBytes))
        let data = frames > 0 ? try handle.read(upToCount: frames * frameBytes) ?? Data() : Data()
        guard data.count == frames * frameBytes else { throw AudioFailure("audio file became shorter while it was read") }
        let channels = Int(processingFormat.channelCount), encoding = encoding
        data.withUnsafeBytes { bytes in
            for channel in 0..<channels {
                let samples = target[channel]
                func each(_ value: (Int) -> Float) {
                    for frame in 0..<frames { samples[frame] = value((frame * channels + channel) * encoding.bytes) }
                }
                func load<T: FixedWidthInteger>(_ offset: Int, _: T.Type) -> T { T(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: T.self)) }
                switch (encoding.float, encoding.bytes) {
                case (true, 4): each { Float(bitPattern: load($0, UInt32.self)) }
                case (true, _): each { Float(Double(bitPattern: load($0, UInt64.self))) }
                case (false, 1): each { (Float(bytes[$0]) - 128) / 128 }
                case (false, 2): each { Float(load($0, Int16.self)) / 32768 }
                case (false, 3): each { Float(Int32(load($0, UInt16.self)) | Int32(Int8(bitPattern: bytes[$0 + 2])) << 16) / 8388608 }
                default: each { Float(Double(load($0, Int32.self)) / 2147483648) }
                }
            }
        }
        buffer.frameLength = AVAudioFrameCount(frames)
        framePosition += Int64(frames)
    }

    init(forWriting url: URL, settings: [String: Any], commonFormat: AVAudioCommonFormat, interleaved: Bool) throws {
        guard !interleaved, let rate = settings["AVSampleRateKey"] as? Double, rate == rate.rounded(), rate <= Double(UInt32.max),
              let channels = settings["AVNumberOfChannelsKey"] as? AVAudioChannelCount, channels <= UInt32(UInt16.max),
              let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels) else { throw AudioFailure("invalid WAV output format") }
        let descriptor = open(url.path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw AudioFailure("cannot create \(url.lastPathComponent): errno \(errno)") }
        handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        encoding = Encoding(float: true, bytes: 4); processingFormat = format
        dataOffset = UInt64(Self.headerBytes); length = 0; writable = true
        try writeHeader()
    }
    // The header always describes the frames before it, so a file whose writer
    // ends early can still be read up to its last whole block.
    private func writeHeader() throws {
        let rate = UInt32(processingFormat.sampleRate), channels = processingFormat.channelCount, dataBytes = UInt32(Int(length) * frameBytes)
        var header = Data()
        func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { header.append(contentsOf: $0) } }
        header += Data("RIFF".utf8); put(dataBytes + UInt32(Self.headerBytes - 8)); header += Data("WAVEfmt ".utf8); put(UInt32(16))
        put(Self.floatTag); put(UInt16(channels)); put(rate); put(rate * UInt32(frameBytes)); put(UInt16(frameBytes)); put(UInt16(32))
        header += Data("data".utf8); put(dataBytes)
        try handle.seek(toOffset: 0); try handle.write(contentsOf: header)
    }
    func write(from buffer: AVAudioPCMBuffer) throws {
        guard writable, buffer.format == processingFormat, let source = buffer.floatChannelData else { throw AudioFailure("audio buffer differs from its file format") }
        let frames = Int(buffer.frameLength), channels = Int(processingFormat.channelCount)
        guard (Int(length) + frames) * frameBytes <= Int(UInt32.max) - Self.headerBytes else { throw AudioFailure("WAV file exceeds the RIFF size range") }
        var data = Data(count: frames * frameBytes)
        data.withUnsafeMutableBytes { bytes in
            for frame in 0..<frames {
                for channel in 0..<channels {
                    bytes.storeBytes(of: source[channel][frame].bitPattern.littleEndian, toByteOffset: (frame * channels + channel) * 4, as: UInt32.self)
                }
            }
        }
        try handle.seek(toOffset: dataOffset + UInt64(length) * UInt64(frameBytes)); try handle.write(contentsOf: data)
        length += Int64(frames); framePosition = length
        try writeHeader()
    }
}

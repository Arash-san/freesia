import AudioToolbox
import Foundation

public struct AudioError: Error, LocalizedError, Equatable, Sendable {
    public let message: String
    public var errorDescription: String? { message }

    public init(message: String) { self.message = message }
}

/// Where the samples of a WAV file are, read from its chunk list.
public struct WavInfo: Equatable, Sendable {
    public let sampleRate: Int
    public let channels: Int
    public let bitsPerSample: Int
    public let dataOffset: Int
    public let dataBytes: Int

    public var durationSec: Double {
        let bytesPerSecond = sampleRate * channels * bitsPerSample / 8
        return bytesPerSecond > 0 ? Double(dataBytes) / Double(bytesPerSecond) : 0
    }
}

/// A take is recorded as WAV straight into app storage. If the app dies mid-take
/// the header still carries placeholder sizes; `repair` writes the real ones so the
/// recording can be transcribed after the next launch.
public enum Wav {
    private static func u32(_ d: Data, _ at: Int) -> Int {
        Int(d[d.startIndex + at]) | Int(d[d.startIndex + at + 1]) << 8 | Int(d[d.startIndex + at + 2]) << 16 | Int(d[d.startIndex + at + 3]) << 24
    }

    private static func u16(_ d: Data, _ at: Int) -> Int {
        Int(d[d.startIndex + at]) | Int(d[d.startIndex + at + 1]) << 8
    }

    private static func le32(_ value: Int) -> Data {
        let v = UInt32(clamping: value)
        return Data([UInt8(v & 0xff), UInt8((v >> 8) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 24) & 0xff)])
    }

    /// Reads the header. The data chunk runs to the end of the file when its size
    /// field is missing, zero or larger than the file (an unfinished recording).
    public static func info(_ url: URL) throws -> WavInfo {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let fileSize = Int(try handle.seekToEnd())
        try handle.seek(toOffset: 0)
        let head = try handle.read(upToCount: min(fileSize, 64 * 1024)) ?? Data()
        guard head.count >= 12, String(data: head.prefix(4), encoding: .ascii) == "RIFF",
              String(data: head.subdata(in: 8..<12), encoding: .ascii) == "WAVE" else {
            throw AudioError(message: "Not a WAV recording.")
        }
        var offset = 12
        var sampleRate = 0, channels = 0, bits = 0
        while offset + 8 <= head.count {
            let id = String(data: head.subdata(in: offset..<offset + 4), encoding: .ascii) ?? ""
            let size = u32(head, offset + 4)
            if id == "fmt ", offset + 24 <= head.count {
                channels = u16(head, offset + 10)
                sampleRate = u32(head, offset + 12)
                bits = u16(head, offset + 22)
            } else if id == "data" {
                let start = offset + 8
                let remaining = max(0, fileSize - start)
                let declared = (size == 0 || size > remaining) ? remaining : size
                guard sampleRate > 0, channels > 0, bits > 0 else { break }
                return WavInfo(sampleRate: sampleRate, channels: channels, bitsPerSample: bits, dataOffset: start, dataBytes: declared)
            }
            offset += 8 + size + (size & 1)
        }
        throw AudioError(message: "The recording has no audio data.")
    }

    /// Writes the real RIFF and data sizes. Returns the repaired header's info.
    @discardableResult
    public static func repair(_ url: URL) throws -> WavInfo {
        let before = try info(url)
        let fileSize = before.dataOffset + before.dataBytes
        // Whole frames only: a cut-off last sample would shift every channel after it
        let frame = max(1, before.channels * before.bitsPerSample / 8)
        let dataBytes = before.dataBytes - before.dataBytes % frame
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: 4)
        try handle.write(contentsOf: le32(fileSize - 8))
        try handle.seek(toOffset: UInt64(before.dataOffset - 4))
        try handle.write(contentsOf: le32(dataBytes))
        return WavInfo(sampleRate: before.sampleRate, channels: before.channels, bitsPerSample: before.bitsPerSample,
                       dataOffset: before.dataOffset, dataBytes: dataBytes)
    }
}

/// WAV → AAC-LC in an ADTS stream (`.aac`), the upload format the Android app uses.
/// Every ADTS frame carries its own header, so the server can decode it from a
/// pipe; an `.m4a` keeps its index at the end and cannot be read that way.
public enum AacEncoder {
    private static func check(_ status: OSStatus, _ what: String) throws {
        if status != noErr { throw AudioError(message: "Could not \(what) (\(status)).") }
    }

    public static func encode(wav: URL, to output: URL, bitRate: UInt32 = 32_000) throws {
        var inRef: ExtAudioFileRef?
        try check(ExtAudioFileOpenURL(wav as CFURL, &inRef), "open the recording")
        guard let input = inRef else { throw AudioError(message: "Could not open the recording.") }
        defer { ExtAudioFileDispose(input) }

        var source = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try check(ExtAudioFileGetProperty(input, kExtAudioFileProperty_FileDataFormat, &size, &source), "read the recording format")
        let channels = max(1, source.mChannelsPerFrame)

        var target = AudioStreamBasicDescription()
        target.mFormatID = kAudioFormatMPEG4AAC
        target.mSampleRate = source.mSampleRate
        target.mChannelsPerFrame = channels
        size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try check(AudioFormatGetProperty(kAudioFormatProperty_FormatInfo, 0, nil, &size, &target), "prepare the AAC format")

        var outRef: ExtAudioFileRef?
        try check(ExtAudioFileCreateWithURL(output as CFURL, kAudioFileAAC_ADTSType, &target, nil,
                                            AudioFileFlags.eraseFile.rawValue, &outRef), "create the compressed file")
        guard let out = outRef else { throw AudioError(message: "Could not create the compressed file.") }
        var disposed = false
        defer { if !disposed { ExtAudioFileDispose(out) } }

        // The hardware encoder is refused while the app is in the background or another
        // app holds it; the software one always works. This must be set before the client format.
        var codec: UInt32 = 0x6170_706C // 'appl', kAppleSoftwareAudioCodecManufacturer
        ExtAudioFileSetProperty(out, kExtAudioFileProperty_CodecManufacturer, UInt32(MemoryLayout<UInt32>.size), &codec)

        // Both files exchange 16-bit PCM at the recording's own rate
        var client = AudioStreamBasicDescription(
            mSampleRate: source.mSampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2 * channels, mFramesPerPacket: 1, mBytesPerFrame: 2 * channels,
            mChannelsPerFrame: channels, mBitsPerChannel: 16, mReserved: 0)
        size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try check(ExtAudioFileSetProperty(input, kExtAudioFileProperty_ClientDataFormat, size, &client), "read the recording")
        try check(ExtAudioFileSetProperty(out, kExtAudioFileProperty_ClientDataFormat, size, &client), "start the encoder")

        // Best effort: the encoder keeps its default bit rate if it refuses this one
        var converter: AudioConverterRef?
        size = UInt32(MemoryLayout<AudioConverterRef?>.size)
        if ExtAudioFileGetProperty(out, kExtAudioFileProperty_AudioConverter, &size, &converter) == noErr, let converter {
            var rate = bitRate
            if AudioConverterSetProperty(converter, kAudioConverterEncodeBitRate, UInt32(MemoryLayout<UInt32>.size), &rate) == noErr {
                // A null config makes the file pick up the converter's new settings
                var config: Unmanaged<CFArray>?
                ExtAudioFileSetProperty(out, kExtAudioFileProperty_ConverterConfig, UInt32(MemoryLayout<Unmanaged<CFArray>?>.size), &config)
            }
        }

        let framesPerRead: UInt32 = 8192
        let capacity = Int(framesPerRead * client.mBytesPerFrame)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 16)
        defer { buffer.deallocate() }
        while true {
            var list = AudioBufferList(mNumberBuffers: 1,
                                       mBuffers: AudioBuffer(mNumberChannels: channels, mDataByteSize: UInt32(capacity), mData: buffer))
            var frames = framesPerRead
            try check(ExtAudioFileRead(input, &frames, &list), "read the recording")
            if frames == 0 { break }
            list.mBuffers.mDataByteSize = frames * client.mBytesPerFrame
            try check(ExtAudioFileWrite(out, frames, &list), "compress the recording")
        }
        disposed = true
        try check(ExtAudioFileDispose(out), "finish the compressed file")
    }

    /// True when the file starts with an ADTS frame header (sync word 0xFFF, layer 0).
    public static func isADTS(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 2), head.count == 2 else { return false }
        return head[0] == 0xFF && (head[1] & 0xF6) == 0xF0
    }
}

import AudioToolbox
import Foundation
import Testing
@testable import FreesiaKit

private func tempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("freesia-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func le32(_ v: Int) -> [UInt8] { [UInt8(v & 0xff), UInt8((v >> 8) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 24) & 0xff)] }
private func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xff), UInt8((v >> 8) & 0xff)] }

/// 16 kHz mono 16-bit WAV with a 440 Hz tone. `declaredData` overrides the size in
/// the header, as an unfinished recording has; `filler` adds the chunk iOS writes
/// in front of the samples.
private func wavBytes(seconds: Double, declaredData: Int? = nil, filler: Int = 0) -> Data {
    let rate = 16_000
    let count = Int(seconds * Double(rate))
    var samples = [UInt8]()
    samples.reserveCapacity(count * 2)
    for i in 0..<count {
        let s = Int16(sin(Double(i) * 2 * .pi * 440 / Double(rate)) * 12_000)
        samples += le16(Int(UInt16(bitPattern: s)))
    }
    var out = [UInt8]()
    let extra = filler > 0 ? 8 + filler : 0
    out += Array("RIFF".utf8) + le32(declaredData == nil ? 36 + extra + samples.count : 0) + Array("WAVE".utf8)
    out += Array("fmt ".utf8) + le32(16) + le16(1) + le16(1) + le32(rate) + le32(rate * 2) + le16(2) + le16(16)
    if filler > 0 { out += Array("FLLR".utf8) + le32(filler) + [UInt8](repeating: 0, count: filler) }
    out += Array("data".utf8) + le32(declaredData ?? samples.count) + samples
    return Data(out)
}

@Suite struct AudioTests {
    @Test func wavInfoFindsTheSamplesBehindAFillerChunk() throws {
        let url = try tempDir().appendingPathComponent("take.wav")
        try wavBytes(seconds: 1.5, filler: 4044).write(to: url)
        let info = try Wav.info(url)
        #expect(info == WavInfo(sampleRate: 16_000, channels: 1, bitsPerSample: 16, dataOffset: 12 + 24 + 8 + 4044 + 8, dataBytes: 48_000))
        #expect(info.durationSec == 1.5)
    }

    @Test func anUnfinishedRecordingIsRepaired() throws {
        let url = try tempDir().appendingPathComponent("take.wav")
        // Header sizes never written, and the last sample cut in half
        var bytes = wavBytes(seconds: 1, declaredData: 0)
        bytes.append(0x12)
        try bytes.write(to: url)
        #expect(try Wav.info(url).dataBytes == 32_001)

        let repaired = try Wav.repair(url)
        #expect(repaired.dataBytes == 32_000)
        let fixed = try Data(contentsOf: url)
        #expect(Array(fixed[4..<8]) == le32(fixed.count - 8))
        #expect(Array(fixed[40..<44]) == le32(32_000))
        #expect(try Wav.info(url).durationSec == 1)
    }

    @Test func otherFilesAreNotMistakenForRecordings() throws {
        let url = try tempDir().appendingPathComponent("note.wav")
        try Data("hello, not audio".utf8).write(to: url)
        #expect(throws: AudioError.self) { try Wav.info(url) }
    }

    @Test func wavIsCompressedToAnAdtsStreamThatDecodesToTheSameLength() throws {
        let dir = try tempDir()
        let wav = dir.appendingPathComponent("take.wav")
        let aac = dir.appendingPathComponent("take.aac")
        try wavBytes(seconds: 3).write(to: wav)
        try AacEncoder.encode(wav: wav, to: aac)

        #expect(AacEncoder.isADTS(aac))
        #expect(!AacEncoder.isADTS(wav))
        let size = try #require(try FileManager.default.attributesOfItem(atPath: aac.path)[.size] as? Int)
        // 32 kbps is 4 KB a second; the WAV is 32 KB a second
        #expect(size > 3_000 && size < 30_000, "\(size) bytes")

        var ref: ExtAudioFileRef?
        #expect(ExtAudioFileOpenURL(aac as CFURL, &ref) == noErr)
        let file = try #require(ref)
        defer { ExtAudioFileDispose(file) }
        var format = AudioStreamBasicDescription()
        var formatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        #expect(ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileDataFormat, &formatSize, &format) == noErr)
        #expect(format.mFormatID == kAudioFormatMPEG4AAC)
        #expect(format.mSampleRate == 16_000)
        #expect(format.mChannelsPerFrame == 1)
        var frames: Int64 = 0
        var framesSize = UInt32(MemoryLayout<Int64>.size)
        #expect(ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileLengthFrames, &framesSize, &frames) == noErr)
        #expect(abs(Double(frames) / 16_000 - 3) < 0.3, "\(frames) frames")
    }
}

@Suite struct StorageTests {
    @Test func settingsSurviveARoundTripAndOlderFilesKeepDefaults() throws {
        let storage = LocalStore(root: try tempDir())
        #expect(storage.loadSettings() == AppSettings())
        var s = AppSettings()
        s.engine = "gemini"; s.styleId = "email"; s.dictionary = ["PyTorch"]; s.corrections = [Correction(from: "a b", to: "AB")]; s.autoCopy = false
        storage.save(s)
        #expect(storage.loadSettings() == s)

        try Data(#"{"styleId":"notes"}"#.utf8).write(to: storage.root.appendingPathComponent("settings.json"))
        var expected = AppSettings()
        expected.styleId = "notes"
        #expect(storage.loadSettings() == expected)
    }

    @Test func historyIsCappedAndDroppedEntriesLoseTheirAudio() throws {
        let storage = LocalStore(root: try tempDir())
        let old = storage.newRecordingName()
        try Data([1]).write(to: storage.recordingURL(old))
        var items = (0..<LocalStore.historyLimit).map { HistoryItem(status: .done, text: "t\($0)", styleId: "normal", engine: "cloud", durationSec: 1) }
        items.append(HistoryItem(status: .failed, styleId: "normal", engine: "cloud", durationSec: 1, audioFile: old))
        storage.save(items)
        let loaded = storage.loadHistory()
        #expect(loaded.count == LocalStore.historyLimit)
        #expect(loaded.first?.text == "t0")
        #expect(!FileManager.default.fileExists(atPath: storage.recordingURL(old).path))
    }

    @Test func recordingsWithoutAHistoryEntryAreFound() throws {
        let storage = LocalStore(root: try tempDir())
        let kept = storage.newRecordingName(), lost = storage.newRecordingName()
        for name in [kept, lost, "take-x.aac"] { try Data([1]).write(to: storage.recordingURL(name)) }
        let history = [HistoryItem(status: .failed, styleId: "normal", engine: "cloud", durationSec: 1, audioFile: kept)]
        #expect(storage.orphanRecordings(known: history) == [lost])
    }

    @Test func secretsAreSeparateEntries() {
        let secrets = MemorySecretStore()
        secrets.set(SecretName.cloudToken, "tok")
        secrets.set(SecretName.geminiKey, "key")
        secrets.set(SecretName.cloudToken, nil)
        #expect(secrets.get(SecretName.cloudToken) == nil)
        #expect(secrets.get(SecretName.geminiKey) == "key")
    }

    @Test func wordsAreCountedForTheHomeScreen() {
        #expect(HistoryItem(status: .done, text: "Hello there,\n  world", styleId: "normal", engine: "cloud", durationSec: 1).words == 3)
    }
}

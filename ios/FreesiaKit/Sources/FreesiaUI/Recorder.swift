#if canImport(UIKit)
import AVFoundation
import FreesiaKit

/// Records one take as 16 kHz mono 16-bit WAV straight into app storage, the
/// same format the Android app records. The file is on disk from the first
/// second, so a take survives the app being closed.
@MainActor
final class Recorder: NSObject {
    private var recorder: AVAudioRecorder?
    private var observer: NSObjectProtocol?
    /// iOS took the microphone away (a phone call, Siri, another recording app).
    var onInterrupted: (() -> Void)?

    static func requestPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { granted in continuation.resume(returning: granted) }
        }
    }

    static var permissionDenied: Bool { AVAudioApplication.shared.recordPermission == .denied }

    var isRecording: Bool { recorder?.isRecording ?? false }

    var currentTime: TimeInterval { recorder?.currentTime ?? 0 }

    /// 0...1 from the recorder's meter, with quiet speech still visibly moving the orb.
    func level() -> Double {
        guard let recorder, recorder.isRecording else { return 0 }
        recorder.updateMeters()
        let db = Double(recorder.averagePower(forChannel: 0))
        return max(0, min(1, (db + 52) / 42))
    }

    func start(url: URL) throws {
        let session = AVAudioSession.sharedInstance()
        // Raw value 4 is the hands-free Bluetooth option (AirPods microphones); its name changed in the iOS 26 SDK
        try session.setCategory(.playAndRecord, mode: .default, options: [AVAudioSession.CategoryOptions(rawValue: 0x4), .defaultToSpeaker])
        try session.setActive(true)

        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        let recorder = try AVAudioRecorder(url: url, settings: settings)
        recorder.isMeteringEnabled = true
        guard recorder.prepareToRecord(), recorder.record() else {
            throw AudioError(message: "The microphone could not start. Close other apps that are recording and try again.")
        }
        self.recorder = recorder
        observer = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard raw == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor in self?.onInterrupted?() }
        }
    }

    /// Ends the take and closes the file. Returns its length in seconds.
    @discardableResult
    func stop() -> TimeInterval {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        guard let recorder else { return 0 }
        let length = recorder.currentTime
        recorder.stop()
        self.recorder = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        return length
    }
}
#endif

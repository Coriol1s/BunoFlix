#if os(iOS)
import AVFoundation
import Observation
import Speech

/// On-device speech-to-text input for Ask Buno's microphone button.
@MainActor
@Observable
final class BunoVoiceInput {
    private(set) var isListening = false
    private(set) var errorMessage: String?

    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    @ObservationIgnored private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-IN"))
        ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))

    func toggle(onText: @escaping @MainActor (String, Bool) -> Void) {
        if isListening {
            stop()
        } else {
            start(onText: onText)
        }
    }

    func start(onText: @escaping @MainActor (String, Bool) -> Void) {
        errorMessage = nil
        SFSpeechRecognizer.requestAuthorization { status in
            guard status == .authorized else {
                Task { @MainActor [weak self] in
                    self?.errorMessage = "Speech recognition permission denied."
                    self?.isListening = false
                }
                return
            }
            AVAudioApplication.requestRecordPermission { granted in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    guard granted else {
                        self.errorMessage = "Microphone permission denied."
                        self.isListening = false
                        return
                    }
                    self.begin(onText: onText)
                }
            }
        }
    }

    private func begin(onText: @escaping @MainActor (String, Bool) -> Void) {
        stop()
        guard let recognizer, recognizer.isAvailable else {
            errorMessage = "Speech recognition is unavailable."
            return
        }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            req.requiresOnDeviceRecognition = true
        }
        let audioEngine = AVAudioEngine()
        request = req
        engine = audioEngine

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            let input = audioEngine.inputNode
            let format = input.outputFormat(forBus: 0)
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                req.append(buffer)
            }
            audioEngine.prepare()
            try audioEngine.start()
            isListening = true
        } catch {
            errorMessage = "Could not start microphone."
            stop()
            return
        }

        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            if let result {
                let text = result.bestTranscription.formattedString
                let isFinal = result.isFinal
                Task { @MainActor [weak self] in
                    onText(text, isFinal)
                    if isFinal { self?.stop() }
                }
            } else if error != nil {
                Task { @MainActor [weak self] in
                    self?.stop()
                }
            }
        }
    }

    func stop() {
        if let engine, engine.isRunning {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        engine = nil
        request?.endAudio()
        request = nil
        task?.cancel()
        task = nil
        if isListening {
            isListening = false
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        }
    }
}
#endif

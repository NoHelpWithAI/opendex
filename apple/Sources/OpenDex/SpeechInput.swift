import AVFoundation
import Foundation
import Speech

/// Push-to-talk dictation with Apple's Speech framework (on-device when the
/// locale supports it). Replaces the renderer's Web Speech / Vosk / Whisper
/// engines for the native app: no model download, no key.
///
/// Ends on its own after `silenceTimeout` without new words, or when `finish()`
/// is called (second press of the hotkey / mic button).
@MainActor
final class SpeechInput {
    var silenceTimeout: TimeInterval = 1.4
    /// Live partial transcript.
    var onPartial: ((String) -> Void)?

    private let recognizer = SFSpeechRecognizer()
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var silenceTimer: Timer?
    private var latest = ""
    private var completion: CheckedContinuation<String, Error>?

    enum InputError: LocalizedError {
        case notAuthorized(String)
        case unavailable

        var errorDescription: String? {
            switch self {
            case .notAuthorized(let what): return "OpenDex needs \(what) access. Allow it in System Settings → Privacy & Security."
            case .unavailable: return "Speech recognition isn't available right now."
            }
        }
    }

    var isListening: Bool { completion != nil }

    /// Ask for microphone + speech recognition permission (prompts once).
    func authorize() async throws {
        let speech = await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0) }
        }
        guard speech == .authorized else { throw InputError.notAuthorized("Speech Recognition") }
        let mic = await AVCaptureDevice.requestAccess(for: .audio)
        guard mic else { throw InputError.notAuthorized("Microphone") }
    }

    /// Listen until silence (or `finish()`); returns the final transcript.
    func listen() async throws -> String {
        try await authorize()
        guard let recognizer, recognizer.isAvailable else { throw InputError.unavailable }
        cancel()

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        request = req
        latest = ""

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            req.append(buffer)
        }
        engine.prepare()
        try engine.start()

        return try await withCheckedThrowingContinuation { cont in
            completion = cont
            task = recognizer.recognitionTask(with: req) { [weak self] result, error in
                Task { @MainActor in
                    guard let self else { return }
                    if let result {
                        self.latest = result.bestTranscription.formattedString
                        self.onPartial?(self.latest)
                        self.armSilenceTimer()
                        if result.isFinal { self.complete(.success(self.latest)) }
                    } else if error != nil {
                        // Errors after we already heard words just end the capture.
                        self.complete(self.latest.isEmpty ? .failure(error!) : .success(self.latest))
                    }
                }
            }
            armSilenceTimer()
        }
    }

    /// Stop listening now and return what was heard.
    func finish() {
        complete(.success(latest))
    }

    /// Abort without a result.
    func cancel() {
        complete(.failure(CancellationError()))
    }

    private func armSilenceTimer() {
        silenceTimer?.invalidate()
        silenceTimer = Timer.scheduledTimer(withTimeInterval: silenceTimeout, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.finish() }
        }
    }

    private func complete(_ result: Result<String, Error>) {
        silenceTimer?.invalidate()
        silenceTimer = nil
        if engine.isRunning {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        let cont = completion
        completion = nil
        cont?.resume(with: result)
    }
}

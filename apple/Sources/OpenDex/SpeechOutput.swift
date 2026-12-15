import AVFoundation
import Foundation

/// Speaks the reply sentence by sentence, in order, while it is still
/// streaming. Two engines: the system voice (AVSpeechSynthesizer, free, offline)
/// and ElevenLabs (MP3 from the host's `tts.synthesize`). ElevenLabs clips are
/// fetched as soon as each sentence arrives and played back in order, so
/// synthesis of sentence N+1 overlaps playback of sentence N.
@MainActor
final class SpeechOutput: NSObject {
    enum Engine: String { case system, elevenlabs }

    var engine: Engine = .system
    /// Fetches MP3 bytes for one sentence (wired to the host).
    var synthesize: ((String) async throws -> Data)?
    /// Reports a TTS failure once per reply (falls back to the system voice).
    var onError: ((String) -> Void)?

    private let synth = AVSpeechSynthesizer()
    private var player: AVAudioPlayer?
    private var chain: Task<Void, Never>?
    private var generation = 0
    private var finish: CheckedContinuation<Void, Never>?
    private var reportedError = false

    override init() {
        super.init()
        synth.delegate = self
    }

    var isSpeaking: Bool { chain != nil }

    /// Queue one sentence behind everything already queued.
    func enqueue(_ sentence: String) {
        let text = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let gen = generation
        let engine = self.engine
        // Start fetching now (ElevenLabs) so it overlaps earlier playback.
        let fetch: Task<Data?, Never>? = engine == .elevenlabs
            ? Task { [synthesize] in try? await synthesize?(text) }
            : nil
        let previous = chain
        chain = Task { [weak self] in
            await previous?.value
            guard let self, gen == self.generation else { return }
            if let fetch {
                if let data = await fetch.value, gen == self.generation {
                    await self.play(mp3: data)
                } else if gen == self.generation {
                    self.reportOnce("ElevenLabs voice failed; using the system voice.")
                    await self.speakSystem(text)
                }
            } else {
                await self.speakSystem(text)
            }
        }
    }

    /// Resolves once everything queued so far has been spoken (or stopped).
    func waitUntilDone() async {
        while let current = chain {
            await current.value
            if chain == current { chain = nil }
        }
        reportedError = false
    }

    /// Stop immediately and drop the queue.
    func stop() {
        generation += 1
        chain = nil
        player?.stop()
        player = nil
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        resumeFinish()
        reportedError = false
    }

    // MARK: Engines

    private func speakSystem(_ text: String) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            finish = cont
            let utterance = AVSpeechUtterance(string: text)
            utterance.rate = AVSpeechUtteranceDefaultSpeechRate
            synth.speak(utterance)
        }
    }

    private func play(mp3 data: Data) async {
        guard let p = try? AVAudioPlayer(data: data) else { return }
        player = p
        p.delegate = self
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            finish = cont
            if !p.play() { resumeFinish() }
        }
        player = nil
    }

    private func resumeFinish() {
        let c = finish
        finish = nil
        c?.resume()
    }

    private func reportOnce(_ message: String) {
        guard !reportedError else { return }
        reportedError = true
        onError?(message)
    }
}

extension SpeechOutput: AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.resumeFinish() }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.resumeFinish() }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.resumeFinish() }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor in self.resumeFinish() }
    }
}

/// Splits a token stream into speakable sentences.
struct SentenceBuffer {
    private var pending = ""

    /// Feed a delta; returns any sentences it completed.
    mutating func push(_ delta: String) -> [String] {
        pending += delta
        var out: [String] = []
        while let range = pending.range(of: #"[.!?…](["')\]]*)(\s+)|\n+"#, options: .regularExpression) {
            let sentence = String(pending[..<range.upperBound])
            pending.removeSubrange(..<range.upperBound)
            out.append(sentence)
        }
        return out
    }

    /// Whatever is left when the stream ends.
    mutating func flush() -> String? {
        defer { pending = "" }
        let rest = pending.trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.isEmpty ? nil : rest
    }
}

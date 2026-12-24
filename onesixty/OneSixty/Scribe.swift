import AVFoundation
import Speech

/// Somebody who writes down what is said. The sound comes in from any thread, as 16-bit samples (`Tape.format`); the pieces go out on the main thread.
protocol Scribe: AnyObject, Sendable {
    func add(_ buffer: AVAudioPCMBuffer)
    /// No more sound. Waits a moment for the last words.
    @MainActor func finish() async
    @MainActor func cancel()
}

// MARK: - The older service

/// Works on every iPhone, needs the learner's permission, and asks Apple's servers when the iPhone cannot do it alone. Apple ends every request after
/// about a minute there, and after an error too: then the next one goes on with the same answer.
final class RecognizerScribe: Scribe, @unchecked Sendable {
    private let recognizer: SFSpeechRecognizer
    private let say: @MainActor @Sendable (Piece) -> Void
    /// Stands between the audio thread, which adds sound, and the main thread, which changes the request.
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var turn = 0
    private var began = Date()
    private var quick = 0
    private var closing: (() -> Void)?
    private var over = false

    @MainActor
    init?(say: @escaping @MainActor @Sendable (Piece) -> Void) {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized, let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")), recognizer.isAvailable else { return nil }
        self.recognizer = recognizer
        self.say = say
        begin()
    }

    func add(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let request = self.request
        lock.unlock()
        request?.append(buffer)
    }

    @MainActor
    private func begin() {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.addsPunctuation = false
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        lock.lock()
        self.request = request
        lock.unlock()
        began = Date()
        task = Self.listen(recognizer, request, turn) { [weak self] piece, ended in self?.heard(piece, ended) }
    }

    /// Stands apart from the main thread on purpose: the service may answer from any thread.
    nonisolated private static func listen(_ recognizer: SFSpeechRecognizer, _ request: SFSpeechAudioBufferRecognitionRequest, _ turn: Int, _ then: @escaping @MainActor @Sendable (Piece?, Bool) -> Void) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            var piece: Piece?
            if let result {
                let parts = result.bestTranscription.segments.map { Double($0.confidence) }.filter { $0 > 0 }
                // After a pause the service may begin again with an empty line. It says so with these facts about the part that ended.
                piece = Piece(turn: turn, text: result.bestTranscription.formattedString, end: result.isFinal || result.speechRecognitionMetadata != nil, sure: parts.isEmpty ? 0 : parts.reduce(0, +) / Double(parts.count))
            }
            let ended = error != nil || result?.isFinal == true
            DispatchQueue.main.async { MainActor.assumeIsolated { then(piece, ended) } }
        }
    }

    @MainActor
    private func heard(_ piece: Piece?, _ ended: Bool) {
        guard !over, piece == nil || piece?.turn == turn else { return }
        if let piece, !piece.text.isEmpty { say(piece) }
        guard ended else { return }
        if let closing { closing(); return }
        // Ended by itself: go on, but not for ever if it ends at once each time.
        quick = Date().timeIntervalSince(began) < 1 ? quick + 1 : 0
        guard quick < 5 else { quiet(); return }
        turn += 1
        begin()
    }

    private func quiet() {
        lock.lock()
        request = nil
        lock.unlock()
    }

    @MainActor
    func finish() async {
        lock.lock()
        let request = self.request
        lock.unlock()
        guard let request, !over else { return }
        let once = Once()
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            closing = { once.run { done.resume() } }
            request.endAudio()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { once.run { done.resume() } }
        }
        cancel()
    }

    @MainActor
    func cancel() {
        over = true
        quiet()
        task?.cancel()
        task = nil
    }
}

// MARK: - The iPhone by itself, from iOS 26

/// The two ways iOS 26 can turn speech into text. Both work on the iPhone alone: no server hears the learner, and no permission is needed beyond the microphone.
@available(iOS 26.0, *)
enum Ear {
    case speech(SpeechTranscriber)
    case dictation(DictationTranscriber)

    var module: any SpeechModule {
        switch self {
        case .speech(let ear): return ear
        case .dictation(let ear): return ear
        }
    }

    /// The better one that this iPhone can run.
    static func find() async -> Ear? {
        let english = Locale(identifier: "en-US")
        if SpeechTranscriber.isAvailable, let locale = await SpeechTranscriber.supportedLocale(equivalentTo: english) {
            return .speech(SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: []))
        }
        if let locale = await DictationTranscriber.supportedLocale(equivalentTo: english) {
            return .dictation(DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: []))
        }
        return nil
    }

    /// Is English on this iPhone?
    var isReady: Bool { get async { await AssetInventory.status(forModules: [module]) == .installed } }

    /// Loads English, once. iOS keeps it for all apps, so it is often there already and this takes a moment only. It goes on after the wait.
    /// True when the iPhone can listen by itself now.
    func fetch(waiting seconds: Double) async -> Bool {
        if await isReady { return true }
        let module = self.module
        let loading = Task.detached(priority: .userInitiated) {
            guard let request = try? await AssetInventory.assetInstallationRequest(supporting: [module]) else { return }
            try? await request.downloadAndInstall()
        }
        await within(seconds) { await loading.value }
        return await isReady
    }

    /// Reads the pieces until the end: each part is said again and again until it is right, then the next part begins.
    func read(_ say: @MainActor @Sendable (Piece) -> Void) async {
        var turn = 0
        func told(_ text: AttributedString, _ end: Bool) async {
            let words = String(text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
            // An empty end takes back what was only a breath.
            if end || !words.isEmpty { await say(Piece(turn: turn, text: words, end: end, sure: 0, firm: true)) }
            if end { turn += 1 }
        }
        do {
            switch self {
            case .speech(let ear): for try await result in ear.results { await told(result.text, result.isFinal) }
            case .dictation(let ear): for try await result in ear.results { await told(result.text, result.isFinal) }
            }
        } catch { /* The recording goes on without words. */ }
    }
}

@available(iOS 26.0, *)
final class AnalyzerScribe: Scribe, @unchecked Sendable {
    private let analyzer: SpeechAnalyzer
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let reading: Task<Void, Never>
    /// Only when the iPhone wants the sound in another form than the tape has it. Used by one thread at a time: the tape calls behind its lock.
    private let converter: AVAudioConverter?

    static func make(say: @escaping @MainActor @Sendable (Piece) -> Void) async -> AnalyzerScribe? {
        // What is said meanwhile waits on the tape.
        guard let ear = await Ear.find(), await ear.fetch(waiting: 2) else { return nil }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [ear.module]) else { return nil }
        var converter: AVAudioConverter?
        if format != Tape.format {
            converter = AVAudioConverter(from: Tape.format, to: format)
            if converter == nil { return nil }
        }
        let analyzer = SpeechAnalyzer(modules: [ear.module])
        let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
        let reading = Task { await ear.read(say) }
        do {
            try await analyzer.start(inputSequence: stream)
        } catch {
            reading.cancel()
            return nil
        }
        return AnalyzerScribe(analyzer, input, reading, converter)
    }

    private init(_ analyzer: SpeechAnalyzer, _ input: AsyncStream<AnalyzerInput>.Continuation, _ reading: Task<Void, Never>, _ converter: AVAudioConverter?) {
        self.analyzer = analyzer
        self.input = input
        self.reading = reading
        self.converter = converter
    }

    func add(_ buffer: AVAudioPCMBuffer) {
        guard let converter else { input.yield(AnalyzerInput(buffer: buffer)); return }
        if let fit = converter.next(buffer) { input.yield(AnalyzerInput(buffer: fit)) }
    }

    @MainActor
    func finish() async {
        input.finish()
        let analyzer = self.analyzer
        let reading = self.reading
        // An older iPhone may still be a few seconds behind. The page waits for eight in all.
        await within(5) {
            try? await analyzer.finalizeAndFinishThroughEndOfInput()
            await reading.value
        }
        cancel()
    }

    @MainActor
    func cancel() {
        input.finish()
        reading.cancel()
        let analyzer = self.analyzer
        Task { await analyzer.cancelAndFinishNow() }
    }
}

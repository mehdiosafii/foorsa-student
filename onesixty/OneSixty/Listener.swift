import AVFoundation
import Speech
import UIKit

/// A piece of what the learner said. The line grows and corrects itself; `end` says that this part is finished. The page puts the pieces
/// together (`piece` in the web app's `src/lib/engine/mic.ts`).
struct Piece: Sendable {
    /// The older service: how often it had to start. The newer one: how many parts are finished.
    var turn: Int
    var text: String
    var end: Bool
    var sure: Double
    /// From the newer service, whose numbers can be trusted.
    var firm = false

    var json: [String: Any] { ["n": turn, "text": text, "end": end, "sure": sure, "firm": firm] }
}

/// One answer out loud: its sound and its words at the same time, which no page can have on an iPhone.
///
/// The sound always comes first. If the words fail for any reason, the learner still has a full recording.
@MainActor
final class Listener {
    var onLevel: (Float) -> Void = { _ in }
    var onPiece: (Piece) -> Void = { _ in }

    private var engine: AVAudioEngine?
    private var tape: Tape?
    private var scribe: (any Scribe)?
    private var coming: Task<Void, Never>?
    private var last: Piece?
    private var run = 0
    private var watchers: [any NSObjectProtocol] = []
    private var pulse: Task<Void, Never>?
    /// How the sound of the app was set before we listened.
    private var before: (category: AVAudioSession.Category, mode: AVAudioSession.Mode, options: AVAudioSession.CategoryOptions)?

    // MARK: Permission

    /// "yes", "no" or "ask", for the microphone and for the words.
    func leave() async -> [String: String] { ["sound": Self.sound, "words": await Self.words()] }

    /// Shows the iPhone's own questions, if they were not answered yet.
    func ask(words: Bool) async -> [String: String] {
        if Self.sound == "ask" { await Self.askSound() }
        if words, Self.sound == "yes" { await Self.askWords() }
        return await leave()
    }

    private static var sound: String {
        if #available(iOS 17.0, *) {
            switch AVAudioApplication.shared.recordPermission {
            case .granted: return "yes"
            case .denied: return "no"
            default: return "ask"
            }
        }
        switch AVAudioSession.sharedInstance().recordPermission {
        case .granted: return "yes"
        case .denied: return "no"
        default: return "ask"
        }
    }

    nonisolated private static func askSound() async {
        if #available(iOS 17.0, *) {
            _ = await AVAudioApplication.requestRecordPermission()
        } else {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                AVAudioSession.sharedInstance().requestRecordPermission { _ in done.resume() }
            }
        }
    }

    private static func words() async -> String {
        // From iOS 26 on the iPhone does it by itself, and there is nothing to ask for.
        if #available(iOS 26.0, *), await Ear.find() != nil { return "yes" }
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return "yes"
        case .notDetermined: return "ask"
        default: return "no"
        }
    }

    private static func askWords() async {
        // If English is not on this iPhone yet, it loads now. Until it is here the older service helps out, and that one needs a yes.
        if #available(iOS 26.0, *), let ear = await Ear.find(), await ear.fetch(waiting: 2) { return }
        if SFSpeechRecognizer.authorizationStatus() == .notDetermined { await askRecognizer() }
    }

    nonisolated private static func askRecognizer() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            SFSpeechRecognizer.requestAuthorization { _ in done.resume() }
        }
    }

    // MARK: One answer

    /// "ok", "denied" or "failed". After "failed" the page records by itself, as it does in Safari.
    func start(words: Bool) async -> String {
        cancel()
        guard Self.sound == "yes" else { return "denied" }
        run += 1
        let me = run
        last = nil
        let tape = Tape { [weak self] level in
            guard let self, self.run == me, self.tape != nil else { return }
            self.onLevel(level)
        }
        self.tape = tape
        guard open(tape) else { cancel(); return "failed" }
        watch()
        if words {
            // The recording runs already. What is said before the scribe is ready waits on the tape.
            coming = Task { [weak self] in
                let scribe = await self?.scribe(for: me)
                guard let self, self.run == me, self.tape != nil else { scribe?.cancel(); tape.give(to: nil); return }
                self.scribe = scribe
                tape.give(to: scribe)
            }
        } else {
            tape.give(to: nil)
        }
        return "ok"
    }

    private func scribe(for me: Int) async -> (any Scribe)? {
        let say: @MainActor @Sendable (Piece) -> Void = { [weak self] piece in
            guard let self, self.run == me else { return }
            self.last = piece
            self.onPiece(piece)
        }
        #if DEBUG
        if FakeVoice.isOn { return FakeScribe(say: say) }
        #endif
        if #available(iOS 26.0, *), let scribe = await AnalyzerScribe.make(say: say) { return scribe }
        return RecognizerScribe(say: say)
    }

    /// Opens the microphone and puts the tape behind it.
    private func open(_ tape: Tape) -> Bool {
        #if DEBUG
        if FakeVoice.isOn { FakeVoice.play(into: tape); return true }
        #endif
        let session = AVAudioSession.sharedInstance()
        do {
            if before == nil { before = (session.category, session.mode, session.categoryOptions) }
            // Mixing leaves the sounds of the page alone. Headphones may play, but the iPhone itself listens: their microphones sound worse.
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP, .mixWithOthers])
            try session.setActive(true)
            let engine = AVAudioEngine()
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { close(); return false }
            try Catch.run { Self.tap(input, format, tape) }
            self.engine = engine
            engine.prepare()
            try engine.start()
            return true
        } catch {
            close()
            return false
        }
    }

    /// Stands apart from the main thread on purpose: the block runs on a thread of the audio system.
    nonisolated private static func tap(_ input: AVAudioInputNode, _ format: AVAudioFormat, _ tape: Tape) {
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in tape.add(buffer) }
    }

    /// `soon`: it opens again at once, so everything around the microphone stays as it is.
    private func close(soon: Bool = false) {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        #if DEBUG
        FakeVoice.stop()
        #endif
        guard !soon else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        // While the app looks like a recorder, its pages sound much quieter (seen on iOS 26). The learner wants to hear the answer now.
        if let before { try? session.setCategory(before.category, mode: before.mode, options: before.options) }
        before = nil
    }

    /// A phone call, other headphones or a look at another app stop the microphone. When it is free again, the same answer goes on.
    private func watch() {
        #if DEBUG
        if FakeVoice.isOn { return }
        #endif
        let center = NotificationCenter.default
        let again: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.engine?.isRunning != true else { return }
                self.reopen()
            }
        }
        let names: [Notification.Name] = [.AVAudioEngineConfigurationChange, AVAudioSession.interruptionNotification, UIApplication.didBecomeActiveNotification]
        watchers = names.map { center.addObserver(forName: $0, object: nil, queue: .main, using: again) }
        // An open microphone sends sound all the time, also when nobody speaks. When nothing comes any more, somebody has taken it without a word.
        pulse = Task { [weak self] in
            var last = -1
            while true {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled, let self, let tape = self.tape, !tape.isFull else { return }
                let now = tape.length
                if now == last { self.reopen() }
                last = now
            }
        }
    }

    private func reopen() {
        guard let tape else { return }
        close(soon: true)
        _ = open(tape)
    }

    private func unwatch() {
        watchers.forEach { NotificationCenter.default.removeObserver($0) }
        watchers = []
        pulse?.cancel()
        pulse = nil
    }

    /// The samples as text, and the last piece of what was said. Nil when nothing was running.
    func stop() async -> [String: Any]? {
        guard let tape else { return nil }
        let me = run
        unwatch()
        close()
        if let coming { await within(1.5) { await coming.value } }
        await scribe?.finish()
        guard run == me else { return nil }
        let pcm = tape.sound()
        let answer: [String: Any] = ["pcm": pcm.base64EncodedString(), "rate": Tape.rate, "last": last?.json ?? NSNull()]
        forget()
        return answer
    }

    func cancel() {
        guard tape != nil else { return }
        unwatch()
        close()
        scribe?.cancel()
        forget()
    }

    private func forget() {
        run += 1
        coming = nil
        scribe = nil
        tape = nil
    }
}

/// The sound of one answer: 16,000 samples a second, 16 bits. `add` runs on a thread of the audio system, everything else on the main thread; the lock stands between them.
final class Tape: @unchecked Sendable {
    static let rate = 16_000
    static let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(rate), channels: 1, interleaved: true)!
    /// Nobody speaks for longer than this in one task. A tape that was forgotten ends here.
    private static let longest = rate * 2 * 60 * 6

    private let lock = NSLock()
    private let level: @MainActor @Sendable (Float) -> Void
    private var data = Data()
    private var converter: AVAudioConverter?
    private var scribe: (any Scribe)?
    /// What was said before the scribe came. Nil once it is known whether one comes.
    private var waiting: [AVAudioPCMBuffer]? = []

    init(level: @escaping @MainActor @Sendable (Float) -> Void) { self.level = level }

    func add(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard data.count < Self.longest, let out = convert(buffer), let samples = out.int16ChannelData?[0] else { return }
        let count = Int(out.frameLength)
        data.append(UnsafeBufferPointer(start: samples, count: count))
        if waiting != nil { waiting?.append(out) } else { scribe?.add(out) }
        measure(samples, count)
    }

    /// Hands over to whoever writes the words down, first what has waited.
    func give(to scribe: (any Scribe)?) {
        lock.lock()
        defer { lock.unlock() }
        self.scribe = scribe
        if let scribe { waiting?.forEach(scribe.add) }
        waiting = nil
    }

    func sound() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }

    /// It grows as long as the microphone is open.
    var length: Int {
        lock.lock()
        defer { lock.unlock() }
        return data.count
    }

    var isFull: Bool { length >= Self.longest }

    private func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: Self.format)
            converter?.downmix = true
        }
        return converter?.next(buffer)
    }

    /// How loud it is, twenty times a second, so that the dot on the screen moves with the voice.
    private func measure(_ samples: UnsafePointer<Int16>, _ count: Int) {
        let step = Self.rate / 20
        let level = self.level
        for from in stride(from: 0, to: count, by: step) {
            let to = min(count, from + step)
            var sum: Float = 0
            for i in from..<to { let x = Float(samples[i]) / 32_768; sum += x * x }
            let value = (sum / Float(to - from)).squareRoot()
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(from) / Double(Self.rate)) { MainActor.assumeIsolated { level(value) } }
        }
    }
}

extension AVAudioConverter {
    /// One buffer in, one buffer out. The converter remembers the end of the last one, so there is no click between them.
    func next(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let room = AVAudioFrameCount((Double(buffer.frameLength) * outputFormat.sampleRate / inputFormat.sampleRate).rounded(.up)) + 64
        guard buffer.frameLength > 0, let out = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: room) else { return nil }
        let once = Once()
        var problem: NSError?
        convert(to: out, error: &problem) { _, status in
            var mine: AVAudioPCMBuffer?
            once.run { mine = buffer }
            status.pointee = mine == nil ? .noDataNow : .haveData
            return mine
        }
        return problem == nil && out.frameLength > 0 ? out : nil
    }
}

/// Does something the first time only, from whichever thread.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func run(_ work: () -> Void) {
        lock.lock()
        let first = !done
        done = true
        lock.unlock()
        if first { work() }
    }
}

/// Waits for the work, but not longer than this.
func within(_ seconds: Double, _ work: @escaping @Sendable () async -> Void) async {
    let once = Once()
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
        Task { await work(); once.run { done.resume() } }
        Task { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)); once.run { done.resume() } }
    }
}

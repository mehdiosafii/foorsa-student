#if DEBUG
import AVFoundation

/// The machine that runs the tests has no microphone. With ONESIXTY_VOICE set, this hums into the tape instead, in the form a real microphone sends, and a made-up scribe says what it "heard".
@MainActor
enum FakeVoice {
    static let isOn = ProcessInfo.processInfo.environment["ONESIXTY_VOICE"] != nil
    private static var timer: Timer?
    private static var at = 0

    static func play(into tape: Tape) {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        at = 0
        let tick = Timer(timeInterval: 0.1, repeats: true) { _ in MainActor.assumeIsolated {
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800)!
            buffer.frameLength = 4_800
            let samples = buffer.floatChannelData![0]
            for i in 0..<4_800 {
                let t = Float(at + i) / 48_000
                // Syllables: a hum that opens and closes four times a second, with a breath every three seconds.
                let open = max(0, sin(t * 2 * .pi * 4)) * (t.truncatingRemainder(dividingBy: 3) < 2.6 ? 1 : 0)
                samples[i] = 0.22 * open * (sin(t * 2 * .pi * 150) + 0.5 * sin(t * 2 * .pi * 300) + 0.3 * sin(t * 2 * .pi * 450))
            }
            at += 4_800
            tape.add(buffer)
        } }
        RunLoop.main.add(tick, forMode: .common)
        timer = tick
    }

    static func stop() {
        timer?.invalidate()
        timer = nil
    }
}

final class FakeScribe: Scribe, @unchecked Sendable {
    private static let parts = ["In this picture I can see two people who are working outside", "one of them is holding something because he wants to finish before the evening", "the weather looks warm so I think it is summer"]
    private let say: @MainActor @Sendable (Piece) -> Void
    private var samples = 0
    private var part = 0
    private var words = 0

    init(say: @escaping @MainActor @Sendable (Piece) -> Void) { self.say = say }

    func add(_ buffer: AVAudioPCMBuffer) {
        samples += Int(buffer.frameLength)
        guard samples >= 3_200, part < Self.parts.count else { return }
        samples = 0
        words += 1
        let all = Self.parts[part].split(separator: " ")
        let piece = Piece(turn: part, text: all.prefix(words).joined(separator: " "), end: words >= all.count, sure: 0)
        if piece.end { part += 1; words = 0 }
        DispatchQueue.main.async { MainActor.assumeIsolated { self.say(piece) } }
    }

    @MainActor func finish() async { try? await Task.sleep(nanoseconds: 100_000_000) }
    @MainActor func cancel() {}
}
#endif

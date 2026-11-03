// Copyright © 2026 nithisak (ScreenZT). All rights reserved. See LICENSE.
import AVFoundation
import Foundation

/// Spoken turn-by-turn prompts, like a car navigator: an early heads-up on fast roads, a
/// prompt with the instruction about 15 seconds before the turn, and a short call at the
/// turn. Uses the phone's own Thai (or English) voice, so it works offline and with the
/// phone locked (UIBackgroundModes: audio), and ducks Spotify / Apple Music while speaking.
final class VoiceGuide: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published var enabled = UserDefaults.standard.object(forKey: "voiceEnabled") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "voiceEnabled")
            if !enabled { synth.stopSpeaking(at: .immediate) }
        }
    }
    @Published var duckMusic = UserDefaults.standard.object(forKey: "voiceDuck") as? Bool ?? true {
        didSet { UserDefaults.standard.set(duckMusic, forKey: "voiceDuck") }
    }
    @Published var volume = UserDefaults.standard.object(forKey: "voiceVolume") as? Float ?? 1 {
        didSet { UserDefaults.standard.set(volume, forKey: "voiceVolume") }
    }
    /// Chosen voice; empty means the best installed voice for the language.
    @Published var voiceID = UserDefaults.standard.string(forKey: "voiceID") ?? "" {
        didSet { UserDefaults.standard.set(voiceID, forKey: "voiceID") }
    }
    var onLog: ((String) -> Void)?

    static let thai = Locale.preferredLanguages.first?.hasPrefix("th") ?? false
    private static let language = thai ? "th-TH" : "en-US"

    private let synth = AVSpeechSynthesizer()
    private let sessionQueue = DispatchQueue(label: "screenzt.voice.session")

    // Which prompts have been spoken for the current maneuver.
    private enum Stage: Int { case none, far, near, now }
    private var stepKey = ""
    private var spoken = Stage.none
    private var arrived = false

    override init() {
        super.init()
        synth.delegate = self
    }

    // MARK: - Voices

    /// Installed voices for the app's language, best quality first.
    static var voices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix(String(language.prefix(2))) }
            .sorted { $0.quality.rawValue > $1.quality.rawValue }
    }

    private var voice: AVSpeechSynthesisVoice? {
        AVSpeechSynthesisVoice(identifier: voiceID) ?? Self.voices.first ?? AVSpeechSynthesisVoice(language: Self.language)
    }

    // MARK: - Prompts

    /// Called on every navigation update with the next maneuver. `key` changes whenever the
    /// maneuver does (new step or new route), which re-arms the prompts.
    func update(key: String, maneuver: DashManeuver, instruction: String, distance: Double,
                speed: Double, then: DashManeuver?) {
        guard enabled else { return }
        if key != stepKey { stepKey = key; spoken = .none }
        if maneuver == .arrive {
            if !arrived, distance < 40 {
                arrived = true
                speak(Self.thai ? "ถึงจุดหมายแล้ว" : "You have arrived")
            } else if distance >= 40 {
                arrived = false
            }
        }
        let v = max(speed, 5)   // m/s; parked or crawling still gets the near prompt
        let nowAt = max(25, v * 3)
        let nearAt = min(500, max(150, v * 15))
        let farAt = 1_000.0

        if distance <= nowAt {
            guard spoken.rawValue < Stage.now.rawValue else { return }
            spoken = .now
            // "Continue" steps and arrival don't need a call at the point itself.
            guard maneuver != .straight, maneuver != .arrive else { return }
            var text = Self.word(maneuver)
            if let then, then != .straight { text += Self.thai ? " แล้ว\(Self.word(then))" : ", then \(Self.word(then))" }
            speak(text)
        } else if distance <= nearAt {
            guard spoken.rawValue < Stage.near.rawValue else { return }
            spoken = .near
            // Arrival's "instruction" is the destination's name; say what happens instead.
            // Say "U-turn" even when Apple's text reads "turn right" (see NavigationEngine).
            let what = maneuver == .arrive || maneuver == .uTurn ? Self.word(maneuver) : instruction
            speak("\(Self.inDistance(distance)) \(what)")
        } else if distance <= farAt, v > 50 / 3.6 {
            guard spoken.rawValue < Stage.far.rawValue else { return }
            spoken = .far
            speak("\(Self.inDistance(distance)) \(Self.word(maneuver))")
        }
    }

    func rerouting() { speak(Self.thai ? "กำลังหาเส้นทางใหม่" : "Rerouting") }

    func started(distance: Double) {
        arrived = false
        speak(Self.thai ? "เริ่มนำทาง ระยะทาง \(Self.spokenDistance(distance))"
                        : "Starting route, \(Self.spokenDistance(distance))")
    }

    func stop() {
        synth.stopSpeaking(at: .immediate)
        stepKey = ""
        spoken = .none
        arrived = false
    }

    /// Plays a sample with the current settings (Settings → Voice → Test).
    func test() {
        speak(Self.thai ? "อีก 300 เมตร เลี้ยวซ้าย เข้าถนนกาญจนวนิช" : "In 300 meters, turn left onto Main Street",
              force: true)
    }

    private func speak(_ text: String, force: Bool = false) {
        guard enabled || force else { return }
        onLog?("Voice: \(text)")
        // Activate before speaking so the music is already lowered for the first word.
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .voicePrompt,
                                 options: duckMusic ? [.duckOthers, .interruptSpokenAudioAndMixWithOthers] : [.mixWithOthers])
        try? session.setActive(true)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.volume = volume
        utterance.prefersAssistiveTechnologySettings = false
        // Prompts are short, so they queue rather than cut each other off.
        synth.speak(utterance)
    }

    // MARK: - AVSpeechSynthesizerDelegate

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { release() }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) { release() }

    /// Gives the music its volume back once nothing is queued.
    private func release() {
        sessionQueue.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, !self.synth.isSpeaking else { return }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    // MARK: - Wording

    static func word(_ m: DashManeuver) -> String {
        switch m {
        case .straight: return thai ? "ตรงไป" : "continue straight"
        case .slightLeft: return thai ? "เบี่ยงซ้าย" : "bear left"
        case .left: return thai ? "เลี้ยวซ้าย" : "turn left"
        case .sharpLeft: return thai ? "หักซ้าย" : "turn sharp left"
        case .slightRight: return thai ? "เบี่ยงขวา" : "bear right"
        case .right: return thai ? "เลี้ยวขวา" : "turn right"
        case .sharpRight: return thai ? "หักขวา" : "turn sharp right"
        case .uTurn: return thai ? "กลับรถ" : "make a U-turn"
        case .arrive: return thai ? "ถึงจุดหมาย" : "arrive at your destination"
        }
    }

    /// "อีก 300 เมตร" / "In 300 meters", rounded the way navigators say it.
    static func inDistance(_ meters: Double) -> String {
        thai ? "อีก \(spokenDistance(meters))" : "In \(spokenDistance(meters)),"
    }

    static func spokenDistance(_ meters: Double) -> String {
        if meters >= 950 {
            let km = (meters / 500).rounded() / 2   // nearest half kilometre
            let text = km == km.rounded() ? String(Int(km)) : String(format: "%.1f", km)
            return thai ? "\(text) กิโลเมตร" : "\(text) kilometer\(km == 1 ? "" : "s")"
        }
        let step: Double = meters > 300 ? 100 : 50
        let m = max(step, (meters / step).rounded() * step)
        return thai ? "\(Int(m)) เมตร" : "\(Int(m)) meters"
    }
}

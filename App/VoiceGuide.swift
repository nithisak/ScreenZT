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
    /// A "continue for …" prompt is owed after the last turn.
    private var continueDue = false
    private var lastManeuver: DashManeuver?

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
    /// maneuver does (new step or new route), which re-arms the prompts:
    /// 1. right after a turn, when the next one is far: "ตรงไปอีก 3 กิโลเมตร"
    /// 2. a heads-up with the full instruction: 2 km out on fast roads, 1 km at normal
    ///    speed, 500 m in town — "อีก 1 กิโลเมตร เลี้ยวซ้าย เข้าถนน…"
    /// 3. about 10 seconds before, short: "อีก 200 เมตร เลี้ยวซ้าย แล้วเลี้ยวขวา"
    /// 4. at the turn: "เลี้ยวซ้าย"
    func update(key: String, maneuver: DashManeuver, instruction: String, distance: Double,
                speed: Double, then: DashManeuver?) {
        guard enabled else { return }
        if key != stepKey {
            stepKey = key
            // Apple's "destination is on your left" step is followed by the arrival point a
            // few metres on: the first one's prompts cover both.
            spoken = lastManeuver == .arrive && maneuver == .arrive ? .now : .none
            continueDue = true
        }
        lastManeuver = maneuver
        // Once per route: Apple's "destination on your right" point and the pin a few metres
        // on both count as arriving, and the ride log had it said twice.
        if maneuver == .arrive, !arrived, distance < 40 {
            arrived = true
            speak(Self.thai ? "ถึงจุดหมายแล้ว" : "You have arrived")
        }
        let v = max(speed, 5)   // m/s; parked or crawling still gets the prompts
        let nowAt = max(25, v * 3)
        let nearAt = min(400, max(120, v * 10))
        let farAt: Double = v > 70 / 3.6 ? 2_000 : v > 35 / 3.6 ? 1_000 : 500
        // Arrival's "instruction" is the destination's name, and Apple's text for a U-turn
        // slot may read "turn right": say what happens instead.
        // Apple's own arrival line ("ปลายทางอยู่ทางซ้ายมือของคุณ") is more useful than ours.
        let says = instruction.contains("ปลายทาง") || instruction.contains("จุดหมาย")
            || instruction.lowercased().contains("destination")
        let full = maneuver == .uTurn || (maneuver == .arrive && !says) ? Self.word(maneuver) : Self.sayable(instruction)
        var short = Self.word(maneuver)
        if let then, then != .straight { short += Self.thai ? " แล้ว\(Self.word(then))" : ", then \(Self.word(then))" }

        if distance <= nowAt {
            guard spoken.rawValue < Stage.now.rawValue else { return }
            spoken = .now
            // "Continue" steps and arrival don't need a call at the point itself.
            guard maneuver != .straight, maneuver != .arrive else { return }
            speak(short)
        } else if distance <= nearAt {
            guard spoken.rawValue < Stage.near.rawValue else { return }
            // Straight-on steps only get one prompt, and the heads-up already said it.
            if maneuver == .straight, spoken == .far { spoken = .near; return }
            let first = spoken == .none
            spoken = .near
            continueDue = false
            // No heads-up was given (short step): the full instruction now if there is time to
            // say it, else the short one.
            speak("\(Self.inDistance(distance)) \(first && distance > 150 ? full : short)")
        } else if distance <= farAt {
            guard spoken.rawValue < Stage.far.rawValue else { return }
            spoken = .far
            continueDue = false
            speak("\(Self.inDistance(distance)) \(full)")
        } else if continueDue, spoken == .none, distance > 1_500, distance > farAt + 300 {
            // Just past a turn with a long way to the next: say how far to keep going.
            continueDue = false
            speak(Self.thai ? "ตรงไปอีก \(Self.spokenDistance(distance))"
                            : "Continue for \(Self.spokenDistance(distance))")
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
        continueDue = false
        lastManeuver = nil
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

    /// Apple's instruction as said aloud: the signpost tail ("มุ่งหน้าตามป้ายบอกทาง นครศรีธรรมราช",
    /// "toward …") makes a prompt too long to finish before the turn.
    static func sayable(_ instruction: String) -> String {
        var text = instruction
        for marker in [" มุ่งหน้า", " toward ", " towards "] {
            if let r = text.range(of: marker) { text = String(text[..<r.lowerBound]) }
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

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
            // Nearest half kilometre; whole kilometres from 10 km.
            let km = meters >= 9_750 ? (meters / 1000).rounded() : (meters / 500).rounded() / 2
            let text = km == km.rounded() ? String(Int(km)) : String(format: "%.1f", km)
            return thai ? "\(text) กิโลเมตร" : "\(text) kilometer\(km == 1 ? "" : "s")"
        }
        let step: Double = meters > 300 ? 100 : 50
        let m = max(step, (meters / step).rounded() * step)
        return thai ? "\(Int(m)) เมตร" : "\(Int(m)) meters"
    }
}

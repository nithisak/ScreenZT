// SPDX-License-Identifier: AGPL-3.0-or-later
import UIKit

enum DashManeuver {
    case straight, slightLeft, left, sharpLeft, slightRight, right, sharpRight, uTurn, arrive

    var symbol: String {
        switch self {
        case .straight: return "arrow.up"
        case .slightLeft: return "arrow.up.left"
        case .left, .sharpLeft: return "arrow.turn.up.left"
        case .slightRight: return "arrow.up.right"
        case .right, .sharpRight: return "arrow.turn.up.right"
        case .uTurn: return "arrow.uturn.down"
        case .arrive: return "flag.checkered"
        }
    }
}

struct DashNav {
    var instruction: String
    var distanceToTurn: Double
    var remaining: Double
    var remainingTime: TimeInterval
    var eta: Date
    var maneuver: DashManeuver
    /// The maneuver after this one, when it follows closely ("then ↰").
    var then: DashManeuver?
}

struct DashMusic {
    var title: String
    var artist: String
    var artwork: CGImage?
    var isPlaying: Bool
    var duration: TimeInterval
    /// Playback position as of `positionAt`; the renderer extrapolates so lyrics stay in sync.
    var position: TimeInterval
    var positionAt: Date
    var lyrics: [LyricLine]?

    func elapsed(at now: Date) -> TimeInterval {
        isPlaying ? position + now.timeIntervalSince(positionAt) : position
    }
    func progress(at now: Date) -> Double? {
        duration > 0 ? min(1, max(0, elapsed(at: now) / duration)) : nil
    }
}

/// User-tuned placement of the picture on the dash; offsets are fractions of the frame.
struct DashLayout: Codable, Equatable {
    var offsetX: CGFloat = 0
    var offsetY: CGFloat = 0
    var scale: CGFloat = 1

    private static let key = "dashLayout"
    static func load() -> DashLayout {
        UserDefaults.standard.data(forKey: key)
            .flatMap { try? JSONDecoder().decode(DashLayout.self, from: $0) } ?? DashLayout()
    }
    func save() { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key) }
}

struct DashSnapshot {
    var frameSize = CGSize(width: 800, height: 384)
    var layout = DashLayout.load()
    var showFitGuide = false
    var map: CGImage?
    /// Rider position within the map image, normalised 0...1 (the camera looks ahead of the rider).
    var mapAnchor = CGPoint(x: 0.5, y: 0.5)
    var speedKmh: Double?
    var nav: DashNav?
    var music: DashMusic?
}

/// Everything the dash frame shows. Written from the main thread, read by the encoder queue.
final class DashState {
    private let lock = NSLock()
    private var value = DashSnapshot()
    var snapshot: DashSnapshot { lock.withLock { value } }
    func update(_ change: (inout DashSnapshot) -> Void) { lock.withLock { change(&value) } }
}

// Copyright © 2026 nithisak (ScreenZT). All rights reserved. See LICENSE.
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

enum DashViewMode: String, Codable {
    /// Music panel + map; `dashboard` is map + a stacked turn card and music card.
    case split, mapOnly, musicOnly, dashboard, lyricsOnly
    /// Black screen, white text, no map: the least work for the phone.
    case eco
}

/// Ready-made dash layouts; each one is tuned so text and badges never collide.
enum DashPreset: String, CaseIterable, Identifiable {
    case classic, dashboard, balanced, mirrored, mapOnly, musicOnly, lyrics, eco

    /// Presets offered in the UI (no lyrics screen in App Store builds).
    static var available: [DashPreset] { LyricsService.isAvailable ? allCases : allCases.filter { $0 != .lyrics } }
    var id: String { rawValue }
    var label: String {
        switch self {
        case .classic: return String(localized: "Classic")
        case .dashboard: return String(localized: "Dashboard")
        case .balanced: return String(localized: "Balanced")
        case .mirrored: return String(localized: "Mirrored")
        case .mapOnly: return String(localized: "Map")
        case .musicOnly: return String(localized: "Music")
        case .lyrics: return String(localized: "Lyrics")
        case .eco: return String(localized: "Eco")
        }
    }
    var icon: String {
        switch self {
        case .classic, .balanced, .mirrored: return "rectangle.split.2x1.fill"
        case .dashboard: return "square.grid.3x1.below.line.grid.1x2.fill"
        case .mapOnly: return "map.fill"
        case .musicOnly: return "music.note"
        case .lyrics: return "quote.bubble.fill"
        case .eco: return "leaf.fill"
        }
    }
    var mode: DashViewMode {
        switch self {
        case .mapOnly: return .mapOnly
        case .musicOnly: return .musicOnly
        case .dashboard: return .dashboard
        case .lyrics: return .lyricsOnly
        case .eco: return .eco
        default: return .split
        }
    }
    var split: CGFloat {
        switch self {
        case .balanced: return 0.5
        case .dashboard: return 0.46
        default: return 0.3
        }
    }
    var musicOnRight: Bool { self == .mirrored || self == .dashboard }
    var next: DashPreset {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }
}

/// User-tuned placement of the picture on the dash; offsets are fractions of the frame.
struct DashLayout: Codable, Equatable {
    var offsetX: CGFloat = 0
    var offsetY: CGFloat = 0
    var scale: CGFloat = 1
    var mode: DashViewMode = .split
    /// Width of the music panel in split mode, as a fraction of the picture.
    var split: CGFloat = 0.3
    var musicOnRight = false

    init() {}

    var preset: DashPreset {
        get {
            switch mode {
            case .mapOnly: return .mapOnly
            case .musicOnly: return .musicOnly
            case .dashboard: return .dashboard
            case .lyricsOnly: return .lyrics
            case .eco: return .eco
            case .split: return musicOnRight ? .mirrored : (split > 0.4 ? .balanced : .classic)
            }
        }
        set {
            mode = newValue.mode
            split = newValue.split
            musicOnRight = newValue.musicOnRight
        }
    }

    // Tolerant decoding so layouts saved by older builds keep their offsets.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        offsetX = try c.decodeIfPresent(CGFloat.self, forKey: .offsetX) ?? 0
        offsetY = try c.decodeIfPresent(CGFloat.self, forKey: .offsetY) ?? 0
        scale = try c.decodeIfPresent(CGFloat.self, forKey: .scale) ?? 1
        mode = try c.decodeIfPresent(DashViewMode.self, forKey: .mode) ?? .split
        split = try c.decodeIfPresent(CGFloat.self, forKey: .split) ?? 0.3
        musicOnRight = try c.decodeIfPresent(Bool.self, forKey: .musicOnRight) ?? false
    }

    private static let key = "dashLayout"
    static func load() -> DashLayout {
        UserDefaults.standard.data(forKey: key)
            .flatMap { try? JSONDecoder().decode(DashLayout.self, from: $0) } ?? DashLayout()
    }
    func save() { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key) }
}

/// North-up map image around `center` (MKMapPoint units), drawn a few times a minute to a
/// few times a second; the renderer moves it to the rider's pose every video frame.
struct MapCanvas {
    var image: CGImage
    var center: CGPoint
    /// Map points per canvas pixel.
    var pointsPerPixel: Double
}

/// The map camera as of `at`, with what it is heading towards. The renderer evaluates it at
/// each frame's own time, so motion is smooth at any frame rate.
struct MapPose {
    /// Rider position in MKMapPoint units, and its velocity in points per second.
    var point: CGPoint
    var velocity: CGVector
    var at: Date
    /// Degrees clockwise from north that point up the screen; eases towards the target.
    var heading: Double
    var headingTarget: Double
    /// Map points from the top of the map to the bottom (the zoom); eases towards the target.
    var pointsTall: Double
    var pointsTallTarget: Double
    /// Rider position within the map, as fractions of its size.
    var anchor: CGPoint

    func point(at t: Date) -> CGPoint {
        let dt = min(1.5, max(0, t.timeIntervalSince(at)))
        return CGPoint(x: point.x + velocity.dx * dt, y: point.y + velocity.dy * dt)
    }

    func heading(at t: Date) -> Double {
        var turn = (headingTarget - heading).truncatingRemainder(dividingBy: 360)
        if turn > 180 { turn -= 360 } else if turn < -180 { turn += 360 }
        let k = 1 - exp(-3 * max(0, t.timeIntervalSince(at)))
        return heading + turn * k
    }

    func pointsTall(at t: Date) -> Double {
        let k = 1 - exp(-2 * max(0, t.timeIntervalSince(at)))
        return pointsTall + (pointsTallTarget - pointsTall) * k
    }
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
    /// Phone hot or battery low: fewer frames and a 2D tile map (no 3D snapshots).
    var powerSaver = false
    /// 2D / locked map: drawn from these each frame instead of `map` (see MapPose).
    var mapCanvas: MapCanvas?
    var mapPose: MapPose?
    /// Route ahead of the rider, in MKMapPoint units.
    var mapRoute: [CGPoint] = []
    /// The next turn's position (MKMapPoint units), marked on the map.
    var mapTurn: CGPoint?
    /// App on screen; locked, the stream runs at a lower rate.
    var foreground = true
    /// The dash is receiving video, or the phone's dash preview is open: the map is drawn
    /// only then.
    var streaming = false
    var previewing = false
}

/// Everything the dash frame shows. Written from the main thread, read by the encoder queue.
final class DashState {
    private let lock = NSLock()
    private var value = DashSnapshot()
    var snapshot: DashSnapshot { lock.withLock { value } }
    func update(_ change: (inout DashSnapshot) -> Void) { lock.withLock { change(&value) } }
}

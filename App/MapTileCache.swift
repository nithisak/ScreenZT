// Copyright © 2026 nithisak (ScreenZT). All rights reserved. See LICENSE.
import ImageIO
import MapKit
import UIKit

/// Map imagery that keeps moving while the iPhone is locked. MKMapSnapshotter renders on the
/// GPU, which iOS denies to background apps, so north-up tiles are snapshotted ahead of time
/// while the app is in the foreground (around the rider and along the route), kept on disk,
/// and composed heading-up on the CPU when the app is in the background.
final class MapTileCache {
    struct Key: Hashable {
        let x: Int, y: Int, dark: Bool
        var file: String { "v4-z\(MapTileCache.zoom)-\(x)-\(y)-\(dark ? "d" : "l").jpg" }
    }

    /// The dash map look, shared by live snapshots and cached tiles: muted colours so the
    /// route stands out on the small TFT, no POIs, flat buildings unless 3D.
    static func style(_ options: MKMapSnapshotter.Options, dark: Bool, realistic: Bool = false) {
        let config = MKStandardMapConfiguration(elevationStyle: realistic ? .realistic : .flat, emphasisStyle: .muted)
        config.pointOfInterestFilter = .excludingAll
        options.preferredConfiguration = config
        options.traitCollection = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
    }

    /// Zoom 16 at 512 px gives about 1.2 m per pixel, close to the dash's own scale.
    static let zoom = 16
    static let tilePixels = 512
    /// Extra pixels rendered on every side and cropped off (wider than the logo is tall).
    private static let tileMargin = 72
    /// Tile edge in MKMapPoints (about 600 m in Thailand).
    static let tileSize = MKMapSize.world.width / Double(1 << zoom)
    private static let maxFiles = 3000
    private static let maxDecoded = 16
    private static let maxInFlight = 2
    private static let maxAttempts = 3

    var onLog: ((String) -> Void)?
    /// Download progress on the main thread: (done, total) for the current batch, then nil when idle.
    var onProgress: (((done: Int, total: Int)?) -> Void)?
    private var batchTotal = 0
    private let dir: URL
    private let lock = NSLock()
    private var decoded: [Key: CGImage] = [:]
    private var decodedOrder: [Key] = []
    private var onDisk = Set<String>()
    // Main thread only.
    private var queue: [Key] = []
    private var queued = Set<Key>()
    private var attempts: [Key: Int] = [:]
    private var inFlight = 0
    private var fetched = 0
    private var reportedFailure = false
    private var reportedOffset = false

    init() {
        dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MapTiles", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        prune()
    }

    // MARK: - Prefetch (foreground)

    /// Queues the tiles within `radius` metres of the path (in path order), or of a single
    /// point (nearest first). Already cached or queued tiles are skipped.
    func prefetch(_ coordinates: [CLLocationCoordinate2D], radius: CLLocationDistance, dark: Bool) {
        var keys = Self.keys(along: coordinates, radius: radius, dark: dark)
        if coordinates.count == 1, let c = coordinates.first {
            let p = MKMapPoint(c), t = Self.tileSize
            keys.sort { hypot((Double($0.x) + 0.5) * t - p.x, (Double($0.y) + 0.5) * t - p.y)
                      < hypot((Double($1.x) + 0.5) * t - p.x, (Double($1.y) + 0.5) * t - p.y) }
        }
        var added = 0
        for key in keys where !queued.contains(key) && !has(key) && attempts[key, default: 0] < Self.maxAttempts {
            queue.append(key)
            queued.insert(key)
            added += 1
        }
        if added > 0 {
            batchTotal += added
            onProgress?((fetched, batchTotal))
            pump()
        }
    }

    /// Snapshots a couple of queued tiles at a time; stops quietly while the app is not active
    /// (the snapshotter needs the GPU) and resumes on the next call.
    func pump() {
        while inFlight < Self.maxInFlight, !queue.isEmpty, UIApplication.shared.applicationState == .active {
            let key = queue.removeFirst()
            queued.remove(key)
            attempts[key, default: 0] += 1
            inFlight += 1
            render(key)
        }
    }

    private func render(_ key: Key) {
        let options = MKMapSnapshotter.Options()
        // Snapshots carry the Apple Maps logo and "Legal" link in their bottom corners; on a
        // map built from many tiles they showed up all over it. Render a margin around the
        // tile and keep only the middle.
        let t = Self.tileSize
        let margin = Self.tileMargin
        let edge = t * Double(margin) / Double(Self.tilePixels)
        options.mapRect = MKMapRect(x: Double(key.x) * t - edge, y: Double(key.y) * t - edge,
                                    width: t + edge * 2, height: t + edge * 2)
        options.size = CGSize(width: Self.tilePixels + margin * 2, height: Self.tilePixels + margin * 2)
        options.scale = 1
        Self.style(options, dark: key.dark)
        let url = dir.appendingPathComponent(key.file)
        let corners = (MKMapPoint(x: Double(key.x) * t, y: Double(key.y) * t).coordinate,
                       MKMapPoint(x: Double(key.x + 1) * t, y: Double(key.y + 1) * t).coordinate)
        MKMapSnapshotter(options: options).start(with: .global(qos: .utility)) { [weak self] snapshot, error in
            // Where the tile really landed in the snapshot vs. where the margin maths put it,
            // logged once so a misplaced cut shows up in the log instead of on the dash.
            if let snapshot, let self, !self.reportedOffset {
                let a = snapshot.point(for: corners.0), b = snapshot.point(for: corners.1)
                let off = max(abs(a.x - CGFloat(margin)), abs(a.y - CGFloat(margin)),
                              abs(b.x - CGFloat(margin + Self.tilePixels)), abs(b.y - CGFloat(margin + Self.tilePixels)))
                self.reportedOffset = true
                let text = "Map tile check: corners \(Int(a.x)),\(Int(a.y)) – \(Int(b.x)),\(Int(b.y)) (expected \(margin) – \(margin + Self.tilePixels), off by \(Int(off.rounded())) px)"
                DispatchQueue.main.async { self.onLog?(text) }
            }
            let ok = snapshot.flatMap { Self.tileImage(from: $0, nw: corners.0, se: corners.1) }
                .flatMap { $0.jpegData(compressionQuality: 0.75) }
                .map { (try? $0.write(to: url)) != nil } ?? false
            DispatchQueue.main.async {
                guard let self else { return }
                self.inFlight -= 1
                if ok {
                    self.lock.withLock { _ = self.onDisk.insert(key.file) }
                    self.attempts[key] = nil
                    self.fetched += 1
                    if self.queue.isEmpty, self.inFlight == 0 {
                        self.onLog?("Offline map ready (\(self.fetched) new tiles)")
                        self.fetched = 0
                        self.batchTotal = 0
                        self.reportedFailure = false
                        self.onProgress?(nil)
                    } else {
                        self.onProgress?((self.fetched, self.batchTotal))
                    }
                } else {
                    // Retry later (at the back of the queue); tiles snapshotted while the app
                    // was going to sleep fail, as do ones with no network.
                    if self.attempts[key, default: 0] < Self.maxAttempts, self.queued.insert(key).inserted {
                        self.queue.append(key)
                    } else {
                        // Given up on this tile; don't leave the progress stuck short of the total.
                        self.batchTotal = max(0, self.batchTotal - 1)
                        if !self.reportedFailure {
                            self.reportedFailure = true
                            self.onLog?("Map tile failed: \(error?.localizedDescription ?? "?")")
                        }
                        if self.queue.isEmpty, self.inFlight == 0 {
                            self.fetched = 0
                            self.batchTotal = 0
                            self.onProgress?(nil)
                        }
                    }
                }
                self.pump()
            }
        }
    }

    /// The tile's own square cut out of a snapshot rendered with a margin. The snapshotter
    /// may not place the requested area exactly where the margin arithmetic says (build 22's
    /// tiles came out shifted, so the map pieces didn't line up), so the cut is located from
    /// the snapshot's own coordinate mapping and redrawn at exactly tilePixels square.
    private static func tileImage(from snapshot: MKMapSnapshotter.Snapshot,
                                  nw: CLLocationCoordinate2D, se: CLLocationCoordinate2D) -> UIImage? {
        let a = snapshot.point(for: nw), b = snapshot.point(for: se)
        let cut = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
        let image = snapshot.image
        guard cut.width > 8, cut.height > 8, CGRect(origin: .zero, size: image.size).insetBy(dx: -1, dy: -1).contains(cut)
        else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: tilePixels, height: tilePixels)
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            // Place the snapshot so that `cut` fills the output exactly.
            let sx = size.width / cut.width, sy = size.height / cut.height
            image.draw(in: CGRect(x: -cut.minX * sx, y: -cut.minY * sy,
                                  width: image.size.width * sx, height: image.size.height * sy))
        }
    }

    // MARK: - Lookup (any thread)

    private func has(_ key: Key) -> Bool { lock.withLock { onDisk.contains(key.file) } }

    /// The tile in the requested style, or the other style if only that one is cached.
    func image(x: Int, y: Int, dark: Bool) -> CGImage? {
        image(Key(x: x, y: y, dark: dark)) ?? image(Key(x: x, y: y, dark: !dark))
    }

    private func image(_ key: Key) -> CGImage? {
        lock.lock()
        defer { lock.unlock() }
        if let image = decoded[key] {
            decodedOrder.removeAll { $0 == key }
            decodedOrder.append(key)
            return image
        }
        guard onDisk.contains(key.file),
              let source = CGImageSourceCreateWithURL(dir.appendingPathComponent(key.file) as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0,
                    [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
        decoded[key] = image
        decodedOrder.append(key)
        if decodedOrder.count > Self.maxDecoded { decoded[decodedOrder.removeFirst()] = nil }
        return image
    }

    // MARK: - Compose (CPU only, any thread)

    /// Draws a heading-up map of `size` with the rider at `anchor` (fractions of the size)
    /// and `metersTall` of ground from top to bottom, plus the route on top. `missing` counts
    /// visible tiles that aren't cached yet (drawn as plain background).
    func compose(size: CGSize, rider: CLLocationCoordinate2D, heading: CLLocationDirection,
                 metersTall: Double, anchor: CGPoint, route: [CLLocationCoordinate2D],
                 dark: Bool) -> (image: CGImage, missing: Int)? {
        guard size.width > 1, size.height > 1 else { return nil }
        let r = MKMapPoint(rider)
        let scale = size.height / (metersTall / MKMetersPerMapPointAtLatitude(rider.latitude))
        let angle = -heading * .pi / 180
        let origin = CGPoint(x: size.width * anchor.x, y: size.height * anchor.y)
        // Map-point offsets from the rider -> pixels, and the visible area back in map points.
        let toPixels = CGAffineTransform(translationX: origin.x, y: origin.y).rotated(by: angle).scaledBy(x: scale, y: scale)
        let visible = CGRect(origin: .zero, size: size).applying(toPixels.inverted())
        let t = Self.tileSize
        let x0 = Int(floor((r.x + visible.minX) / t)), x1 = Int(floor((r.x + visible.maxX) / t))
        let y0 = Int(floor((r.y + visible.minY) / t)), y1 = Int(floor((r.y + visible.maxY) / t))
        guard x1 - x0 < 12, y1 - y0 < 12 else { return nil }

        // One style for the whole picture: around dusk only some tiles may exist in the wanted
        // style, and mixing dark and light ones looked like a broken patchwork.
        var have = 0, haveOther = 0
        for y in y0...y1 {
            for x in x0...x1 {
                if has(Key(x: x, y: y, dark: dark)) { have += 1 }
                if has(Key(x: x, y: y, dark: !dark)) { haveOther += 1 }
            }
        }
        let style = haveOther > have ? !dark : dark
        var missing = 0
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let rendered = UIGraphicsImageRenderer(size: size, format: format).image { context in
            let ctx = context.cgContext
            (style ? UIColor(white: 0.13, alpha: 1) : UIColor(red: 0.96, green: 0.95, blue: 0.92, alpha: 1)).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            ctx.concatenate(toPixels)
            ctx.interpolationQuality = .medium
            for y in y0...y1 {
                for x in x0...x1 {
                    guard let tile = self.image(Key(x: x, y: y, dark: style)) else { missing += 1; continue }
                    // 0.5 px overlap hides seams between tiles.
                    let pad = 0.5 / scale
                    UIImage(cgImage: tile).draw(in: CGRect(x: Double(x) * t - r.x - pad, y: Double(y) * t - r.y - pad,
                                                           width: t + pad * 2, height: t + pad * 2))
                }
            }
            guard route.count > 1 else { return }
            let path = UIBezierPath()
            for (i, c) in route.enumerated() {
                let p = MKMapPoint(c)
                let point = CGPoint(x: p.x - r.x, y: p.y - r.y)
                if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            path.lineJoinStyle = .round
            path.lineCapStyle = .round
            path.lineWidth = 16 / scale
            UIColor.white.withAlphaComponent(0.9).setStroke()
            path.stroke()
            path.lineWidth = 11 / scale
            UIColor(red: 0, green: 229 / 255, blue: 229 / 255, alpha: 1).setStroke()   // ScreenZT cyan
            path.stroke()
        }
        return rendered.cgImage.map { ($0, missing) }
    }

    // MARK: - Helpers

    /// Tiles within `radius` of the polyline, sampled every ~300 m, in path order.
    private static func keys(along coordinates: [CLLocationCoordinate2D], radius: CLLocationDistance,
                             dark: Bool) -> [Key] {
        guard let first = coordinates.first else { return [] }
        let perMeter = 1 / MKMetersPerMapPointAtLatitude(first.latitude)
        let reach = radius * perMeter, step = 300 * perMeter
        var keys: [Key] = [], seen = Set<Key>()
        func add(_ p: MKMapPoint) {
            for y in Int(floor((p.y - reach) / tileSize))...Int(floor((p.y + reach) / tileSize)) {
                for x in Int(floor((p.x - reach) / tileSize))...Int(floor((p.x + reach) / tileSize)) {
                    let key = Key(x: x, y: y, dark: dark)
                    if seen.insert(key).inserted { keys.append(key) }
                }
            }
        }
        var previous = MKMapPoint(first)
        add(previous)
        for c in coordinates.dropFirst() {
            let p = MKMapPoint(c)
            let length = hypot(p.x - previous.x, p.y - previous.y)
            let parts = max(1, Int(ceil(length / step)))
            for i in 1...parts {
                let f = Double(i) / Double(parts)
                add(MKMapPoint(x: previous.x + (p.x - previous.x) * f, y: previous.y + (p.y - previous.y) * f))
            }
            previous = p
        }
        return keys
    }

    /// Lists cached tiles, deletes ones from older tile versions (v3's were misaligned), and
    /// drops the oldest beyond `maxFiles` (about 50 KB each).
    private func prune() {
        let fm = FileManager.default
        let current = String(Key(x: 0, y: 0, dark: false).file.prefix(while: { $0 != "-" })) + "-"
        var files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for url in files where !url.lastPathComponent.hasPrefix(current) { try? fm.removeItem(at: url) }
        files.removeAll { !$0.lastPathComponent.hasPrefix(current) }
        var kept = files
        if files.count > Self.maxFiles {
            let dated = files.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) }
                .sorted { $0.1 < $1.1 }
            for (url, _) in dated.prefix(files.count - Self.maxFiles) { try? fm.removeItem(at: url) }
            kept = dated.suffix(Self.maxFiles).map(\.0)
        }
        onDisk = Set(kept.map(\.lastPathComponent))
    }
}

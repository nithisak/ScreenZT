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
        var file: String { "z\(MapTileCache.zoom)-\(x)-\(y)-\(dark ? "d" : "l").jpg" }
    }

    static let zoom = 15
    static let tilePixels = 512
    /// Tile edge in MKMapPoints (about 1.2 km in Thailand).
    static let tileSize = MKMapSize.world.width / Double(1 << zoom)
    private static let maxFiles = 2000
    private static let maxDecoded = 16

    var onLog: ((String) -> Void)?
    private let dir: URL
    private let lock = NSLock()
    private var decoded: [Key: CGImage] = [:]
    private var decodedOrder: [Key] = []
    private var onDisk = Set<String>()
    // Main thread only.
    private var queue: [Key] = []
    private var queued = Set<Key>()
    private var rendering = false
    private var fetched = 0

    init() {
        dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MapTiles", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        prune()
    }

    // MARK: - Prefetch (foreground)

    /// Queues the tiles within `radius` metres of each coordinate, nearest first.
    func prefetch(_ coordinates: [CLLocationCoordinate2D], radius: CLLocationDistance, dark: Bool) {
        var added = 0
        for key in Self.keys(along: coordinates, radius: radius, dark: dark)
        where !queued.contains(key) && !has(key) {
            queue.append(key)
            queued.insert(key)
            added += 1
        }
        if added > 0 { pump() }
    }

    /// Snapshots queued tiles one at a time; stops quietly while the app is in the background.
    func pump() {
        guard !rendering, !queue.isEmpty, UIApplication.shared.applicationState == .active else { return }
        let key = queue.removeFirst()
        queued.remove(key)
        rendering = true
        let options = MKMapSnapshotter.Options()
        let t = Self.tileSize
        options.mapRect = MKMapRect(x: Double(key.x) * t, y: Double(key.y) * t, width: t, height: t)
        options.size = CGSize(width: Self.tilePixels, height: Self.tilePixels)
        options.scale = 1
        options.traitCollection = UITraitCollection(userInterfaceStyle: key.dark ? .dark : .light)
        options.pointOfInterestFilter = .excludingAll
        let url = dir.appendingPathComponent(key.file)
        MKMapSnapshotter(options: options).start(with: .global(qos: .utility)) { [weak self] snapshot, _ in
            let ok = snapshot?.image.jpegData(compressionQuality: 0.75).map { (try? $0.write(to: url)) != nil } ?? false
            DispatchQueue.main.async {
                guard let self else { return }
                self.rendering = false
                if ok {
                    self.lock.withLock { _ = self.onDisk.insert(key.file) }
                    self.fetched += 1
                    if self.queue.isEmpty {
                        self.onLog?("Offline map ready (\(self.fetched) new tiles)")
                        self.fetched = 0
                    }
                } else if self.queued.insert(key).inserted {
                    self.queue.insert(key, at: 0)   // retry when back in the foreground
                    return
                }
                self.pump()
            }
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

    // MARK: - Compose (background, CPU only)

    /// Draws a heading-up map of `size` with the rider at `anchor` (fractions of the size)
    /// and `metersTall` of ground from top to bottom, plus the route on top.
    func compose(size: CGSize, rider: CLLocationCoordinate2D, heading: CLLocationDirection,
                 metersTall: Double, anchor: CGPoint, route: [CLLocationCoordinate2D], dark: Bool) -> CGImage? {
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

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let rendered = UIGraphicsImageRenderer(size: size, format: format).image { context in
            let ctx = context.cgContext
            (dark ? UIColor(white: 0.13, alpha: 1) : UIColor(red: 0.96, green: 0.95, blue: 0.92, alpha: 1)).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            ctx.concatenate(toPixels)
            ctx.interpolationQuality = .medium
            for y in y0...y1 {
                for x in x0...x1 {
                    guard let tile = self.image(x: x, y: y, dark: dark) else { continue }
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
            path.lineWidth = 11 / scale
            UIColor.white.withAlphaComponent(0.9).setStroke()
            path.stroke()
            path.lineWidth = 7 / scale
            UIColor(red: 0, green: 229 / 255, blue: 229 / 255, alpha: 1).setStroke()   // ScreenZT cyan
            path.stroke()
        }
        return rendered.cgImage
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

    /// Lists cached tiles and drops the oldest beyond `maxFiles` (about 60 KB each).
    private func prune() {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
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

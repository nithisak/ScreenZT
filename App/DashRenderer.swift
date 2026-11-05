// Copyright © 2026 nithisak (ScreenZT). All rights reserved. See LICENSE.
import UIKit
import CoreImage.CIFilterBuiltins

/// Draws the dash screen into each encoder frame: a music card on the left and a large
/// map on the right with a floating turn banner and a trip pill.
///
/// Zontes/EasyConn dashes paint their own rpm/fuel/speed bar over the bottom ~12% of the
/// video, so all cards stay inside `safe` and the band below is left black to blend in.
enum DashRenderer {
    struct Rects { var content: CGRect; var safe: CGRect; var map: CGRect; var side: CGRect }

    /// Fraction of the picture hidden behind the dash's own bottom bar (measured on a ZT dash).
    static let bottomUnsafe: CGFloat = 0.09

    private static let card = UIColor(red: 0.12, green: 0.13, blue: 0.15, alpha: 1)
    private static let raised = UIColor(red: 0.20, green: 0.21, blue: 0.24, alpha: 1)
    private static let turnGreen = UIColor(red: 0.05, green: 0.47, blue: 0.30, alpha: 1)
    private static let thenGreen = UIColor(red: 0.03, green: 0.33, blue: 0.21, alpha: 1)
    private static let turnGreenBright = UIColor(red: 0.15, green: 0.72, blue: 0.42, alpha: 1)
    private static let good = UIColor(red: 0.30, green: 0.85, blue: 0.45, alpha: 1)
    private static let routeBlue = UIColor(red: 0, green: 229 / 255, blue: 229 / 255, alpha: 1)   // ScreenZT cyan
    private static let dim = UIColor(white: 0.66, alpha: 1)
    private static let thai = Locale.preferredLanguages.first?.hasPrefix("th") ?? false
    private static let clock: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f
    }()
    /// "HH:mm" for arrival times, shared with the phone UI.
    static var etaFormatter: DateFormatter { clock }
    private static let dayFormat: DateFormatter = {
        let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("EEEdMMM"); return f
    }()

    /// Renders the dash exactly as streamed, for the on-phone preview / review demo.
    static func previewImage(_ s: DashSnapshot) -> UIImage? {
        let w = Int(s.frameSize.width), h = Int(s.frameSize.height)
        guard w > 0, h > 0,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue |
                                      CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
        draw(s, in: ctx, width: w, height: h)
        return ctx.makeImage().map { UIImage(cgImage: $0) }
    }

    /// Shared with NavigationEngine so map snapshots match the drawn map card.
    static func rects(frame: CGSize, layout: DashLayout) -> Rects {
        let w = frame.width * layout.scale, h = frame.height * layout.scale
        let content = CGRect(x: (frame.width - w) / 2 + layout.offsetX * frame.width,
                             y: (frame.height - h) / 2 + layout.offsetY * frame.height,
                             width: w, height: h).integral
        let safe = CGRect(x: content.minX, y: content.minY,
                          width: content.width, height: (content.height * (1 - bottomUnsafe)).rounded())
        let gap = (safe.height * 0.035).rounded()
        let inner = safe.insetBy(dx: gap, dy: gap)
        switch layout.mode {
        case .mapOnly: return Rects(content: content, safe: safe, map: inner, side: .zero)
        case .musicOnly, .lyricsOnly, .eco: return Rects(content: content, safe: safe, map: .zero, side: inner)
        case .split, .dashboard: break
        }
        if inner.width >= inner.height {
            let sideW = (inner.width * min(0.5, max(0.2, layout.split))).rounded()
            let mapW = inner.width - sideW - gap
            let sideX = layout.musicOnRight ? inner.maxX - sideW : inner.minX
            let mapX = layout.musicOnRight ? inner.minX : inner.minX + sideW + gap
            return Rects(content: content, safe: safe,
                         map: CGRect(x: mapX, y: inner.minY, width: mapW, height: inner.height),
                         side: CGRect(x: sideX, y: inner.minY, width: sideW, height: inner.height))
        }
        let mapH = (inner.height * 0.6).rounded()
        return Rects(content: content, safe: safe,
                     map: CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: mapH),
                     side: CGRect(x: inner.minX, y: inner.minY + mapH + gap,
                                  width: inner.width, height: inner.height - mapH - gap))
    }

    static func draw(_ s: DashSnapshot, in ctx: CGContext, width: Int, height: Int) {
        let size = CGSize(width: width, height: height)
        ctx.setFillColor(UIColor.black.cgColor)
        ctx.fill(CGRect(origin: .zero, size: size))
        // Pixel-buffer contexts have a bottom-left origin; flip for UIKit drawing.
        ctx.saveGState()
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(ctx)
        defer { UIGraphicsPopContext(); ctx.restoreGState() }

        let r = rects(frame: size, layout: s.layout)
        if s.layout.mode == .eco {
            drawEco(s, in: r.side)
        } else if s.layout.mode == .lyricsOnly {
            drawLyricsOnly(s, in: r.side)
            if let nav = s.nav { drawMiniTurn(nav, in: r.side) }
        } else if s.layout.mode == .dashboard {
            drawDashboard(s, r)
        } else if r.side.width > 0 {
            if let music = s.music {
                // Wide music-only layout gets the full "now playing + lyrics" screen.
                if r.map.width == 0, r.side.width > r.side.height * 1.4 {
                    drawMusicFull(music, in: r.side)
                    if let nav = s.nav { drawMiniTurn(nav, in: r.side) }
                } else {
                    drawMusic(music, in: r.side)
                }
            } else {
                drawClock(in: r.side)
            }
        }
        if r.map.width > 0, s.layout.mode != .dashboard {
            drawMap(s, in: r.map)
            if let nav = s.nav {
                drawTurnBanner(nav, in: r.map)
                drawTripPill(nav, in: r.map)
            }
            if r.side.width == 0, let music = s.music { drawMiniMusic(music, in: r.map, navigating: s.nav != nil) }
        }

        if s.showFitGuide {
            UIColor.systemYellow.setStroke()
            let guide = UIBezierPath(rect: r.content.insetBy(dx: 2, dy: 2))
            guide.lineWidth = 4
            guide.stroke()
            let line = UIBezierPath()
            line.move(to: CGPoint(x: r.content.minX, y: r.safe.maxY))
            line.addLine(to: CGPoint(x: r.content.maxX, y: r.safe.maxY))
            line.lineWidth = 2
            line.setLineDash([10, 8], count: 2, phase: 0)
            line.stroke()
        }
    }

    // MARK: - Map and overlays

    private static func drawMap(_ s: DashSnapshot, in rect: CGRect) {
        let shape = UIBezierPath(roundedRect: rect, cornerRadius: rect.height * 0.07)
        card.setFill(); shape.fill()
        let moving = s.mapCanvas.flatMap { c in s.mapPose.map { (c, $0) } }
        guard moving != nil || s.map != nil else {
            text(s.speedKmh == nil ? (thai ? "กำลังรอ GPS…" : "Waiting for GPS…") : (thai ? "กำลังโหลดแผนที่…" : "Loading map…"),
                 CGRect(x: rect.minX, y: rect.midY - 14, width: rect.width, height: 30),
                 font: font(20, .medium), color: dim, align: .center)
            return
        }
        UIGraphicsGetCurrentContext()?.saveGState()
        shape.addClip()
        if let moving {
            drawCanvas(moving.0, moving.1, route: s.mapRoute, turn: s.nav == nil ? nil : s.mapTurn, in: rect)
        } else if let map = s.map {
            UIImage(cgImage: map).draw(in: rect)
        }
        UIGraphicsGetCurrentContext()?.restoreGState()
        let anchor = moving?.1.anchor ?? s.mapAnchor

        // Rider puck: the map is heading-up, so the arrow always points up.
        let a = min(rect.width, rect.height) * 0.055
        let c = CGPoint(x: rect.minX + rect.width * min(0.95, max(0.05, anchor.x)),
                        y: rect.minY + rect.height * min(0.95, max(0.05, anchor.y)))
        let halo = UIBezierPath(ovalIn: CGRect(x: c.x - a * 1.6, y: c.y - a * 1.5, width: a * 3.2, height: a * 3.2))
        routeBlue.withAlphaComponent(0.22).setFill(); halo.fill()
        let arrow = UIBezierPath()
        arrow.move(to: CGPoint(x: c.x, y: c.y - a))
        arrow.addLine(to: CGPoint(x: c.x + a * 0.78, y: c.y + a * 0.85))
        arrow.addLine(to: CGPoint(x: c.x, y: c.y + a * 0.42))
        arrow.addLine(to: CGPoint(x: c.x - a * 0.78, y: c.y + a * 0.85))
        arrow.close()
        arrow.lineJoinStyle = .round
        arrow.lineWidth = a * 0.28
        UIColor.white.setStroke(); arrow.stroke()
        routeBlue.setFill(); arrow.fill()
    }

    /// The moving map: the canvas placed for the pose at this very moment, the route on top.
    private static func drawCanvas(_ canvas: MapCanvas, _ pose: MapPose, route: [CGPoint], turn: CGPoint?,
                                   in rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let now = Date()
        let rider = pose.point(at: now)
        let scale = rect.height / pose.pointsTall(at: now)   // pixels per map point
        ctx.saveGState()
        ctx.translateBy(x: rect.minX + rect.width * pose.anchor.x, y: rect.minY + rect.height * pose.anchor.y)
        ctx.rotate(by: -pose.heading(at: now) * .pi / 180)
        ctx.scaleBy(x: scale, y: scale)
        ctx.interpolationQuality = .medium
        // Everything relative to the rider, keeping the numbers small.
        let w = Double(canvas.image.width) * canvas.pointsPerPixel
        let h = Double(canvas.image.height) * canvas.pointsPerPixel
        UIImage(cgImage: canvas.image).draw(in: CGRect(x: canvas.center.x - rider.x - w / 2,
                                                       y: canvas.center.y - rider.y - h / 2, width: w, height: h))
        if route.count > 1 {
            let path = UIBezierPath()
            path.move(to: CGPoint(x: route[0].x - rider.x, y: route[0].y - rider.y))
            for p in route.dropFirst() { path.addLine(to: CGPoint(x: p.x - rider.x, y: p.y - rider.y)) }
            path.lineJoinStyle = .round
            path.lineCapStyle = .round
            path.lineWidth = 16 / scale
            UIColor.white.withAlphaComponent(0.9).setStroke()
            path.stroke()
            path.lineWidth = 11 / scale
            routeBlue.setStroke()
            path.stroke()
        }
        if let turn {
            // Where to turn, like the maneuver dot in a car navigator.
            let r = 9 / scale
            let c = CGPoint(x: turn.x - rider.x, y: turn.y - rider.y)
            let dot = UIBezierPath(ovalIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
            UIColor.white.setFill(); dot.fill()
            dot.lineWidth = 4 / scale
            turnGreen.setStroke(); dot.stroke()
        }
        ctx.restoreGState()
    }

    /// Compact next-turn badge: arrow and distance only (the street name stays on the phone),
    /// so it covers as little of the map as possible. A following turn soon after shows as a
    /// small second arrow inside the badge. Within `approach` metres a bar along the bottom
    /// empties as the turn nears, and at the turn itself the badge flashes "Now".
    private static let approach: Double = 400
    private static func drawTurnBanner(_ nav: DashNav, in map: CGRect) {
        let pad = map.height * 0.04
        let h = map.height * 0.2
        let now = nav.distanceToTurn < 30 && nav.maneuver != .arrive
        let distance = now ? (thai ? "ตอนนี้" : "Now") : distanceText(nav.distanceToTurn)
        let distanceFont = font(h * 0.46, .bold)
        let distanceW = (distance as NSString).size(withAttributes: [.font: distanceFont]).width
        let icon = h * 0.66
        let thenW = nav.then == nil ? 0 : h * 0.7
        let banner = CGRect(x: map.minX + pad, y: map.minY + pad,
                            width: h * 0.18 + icon + h * 0.14 + distanceW + h * 0.24 + thenW, height: h)
        // Flash twice a second at the turn so it's caught in peripheral vision.
        let flash = now && Int(Date().timeIntervalSince1970 * 2) % 2 == 0
        (flash ? turnGreenBright : turnGreen).setFill()
        UIBezierPath(roundedRect: banner, cornerRadius: h * 0.24).fill()

        let iconRect = CGRect(x: banner.minX + h * 0.18, y: banner.midY - icon / 2, width: icon, height: icon)
        symbol(nav.maneuver.symbol, in: iconRect, color: .white, weight: .bold)
        text(distance, CGRect(x: iconRect.maxX + h * 0.14, y: banner.midY - distanceFont.lineHeight / 2,
                              width: distanceW + 2, height: distanceFont.lineHeight + 2), font: distanceFont)

        if !now, nav.distanceToTurn < approach {
            let inset = h * 0.24, barH = max(3, h * 0.07)
            let track = CGRect(x: banner.minX + inset, y: banner.maxY - barH - h * 0.08,
                               width: banner.width - inset * 2 - thenW, height: barH)
            UIColor(white: 1, alpha: 0.25).setFill()
            UIBezierPath(roundedRect: track, cornerRadius: barH / 2).fill()
            var left = track
            left.size.width = track.width * CGFloat(max(0, min(1, nav.distanceToTurn / approach)))
            UIColor.white.setFill()
            UIBezierPath(roundedRect: left, cornerRadius: barH / 2).fill()
        }

        guard let then = nav.then else { return }
        let chip = CGRect(x: banner.maxX - thenW, y: banner.minY + h * 0.14, width: thenW - h * 0.14, height: h * 0.72)
        thenGreen.setFill()
        UIBezierPath(roundedRect: chip, cornerRadius: h * 0.18).fill()
        let t = h * 0.42
        symbol(then.symbol, in: CGRect(x: chip.midX - t / 2, y: chip.midY - t / 2, width: t, height: t),
               color: .white, weight: .bold)
    }

    private static func drawTripPill(_ nav: DashNav, in map: CGRect) {
        let h = map.height * 0.13
        let minutes = max(1, Int((nav.remainingTime / 60).rounded()))
        let time: String
        if minutes >= 60 {
            time = thai ? "\(minutes / 60) ชม. \(minutes % 60) นาที" : "\(minutes / 60) h \(minutes % 60) min"
        } else {
            time = thai ? "\(minutes) นาที" : "\(minutes) min"
        }
        let rest = " · \(distanceText(nav.remaining)) · \(clock.string(from: nav.eta))"
        let bold = font(h * 0.46, .bold), regular = font(h * 0.46, .medium)
        let timeW = (time as NSString).size(withAttributes: [.font: bold]).width
        let restW = (rest as NSString).size(withAttributes: [.font: regular]).width
        let width = min(map.width - h, timeW + restW + h * 0.9)
        // Bottom-right: keeps clear of the rider puck above and Apple's Maps logo bottom-left.
        let pad = map.height * 0.04
        let pill = CGRect(x: map.maxX - width - pad, y: map.maxY - h - pad, width: width, height: h)
        UIColor(red: 0.10, green: 0.11, blue: 0.13, alpha: 0.92).setFill()
        UIBezierPath(roundedRect: pill, cornerRadius: h / 2).fill()
        let y = pill.midY - bold.lineHeight / 2
        text(time, CGRect(x: pill.minX + h * 0.45, y: y, width: timeW + 2, height: bold.lineHeight + 2),
             font: bold, color: good)
        text(rest, CGRect(x: pill.minX + h * 0.45 + timeW, y: y, width: pill.width - h * 0.9 - timeW,
                          height: bold.lineHeight + 2), font: regular)
    }

    // MARK: - Dashboard layout (map + stacked turn and music cards)

    private static func drawDashboard(_ s: DashSnapshot, _ r: Rects) {
        drawMap(s, in: r.map)
        if let nav = s.nav { drawArrivalPill(nav, in: r.map) }
        let gap = (r.safe.height * 0.035).rounded()
        let side = r.side
        guard let music = s.music else {
            if let nav = s.nav { drawTurnCard(nav, in: side) } else { drawClock(in: side) }
            return
        }
        let topH = ((side.height - gap) * 0.52).rounded()
        let top = CGRect(x: side.minX, y: side.minY, width: side.width, height: topH)
        let bottom = CGRect(x: side.minX, y: top.maxY + gap, width: side.width, height: side.height - topH - gap)
        if let nav = s.nav { drawTurnCard(nav, in: top) } else { drawClock(in: top) }
        drawMusicCompact(music, in: bottom)
    }

    private static func drawTurnCard(_ nav: DashNav, in rect: CGRect) {
        let shape = UIBezierPath(roundedRect: rect, cornerRadius: min(rect.width, rect.height) * 0.14)
        UIColor(red: 21 / 255, green: 26 / 255, blue: 32 / 255, alpha: 1).setFill(); shape.fill()
        shape.lineWidth = 3
        UIColor(red: 1, green: 210 / 255, blue: 0, alpha: 1).setStroke(); shape.stroke()
        let pad = rect.height * 0.14
        let icon = min(rect.height - pad * 2, rect.width * 0.3)
        let iconRect = CGRect(x: rect.minX + pad, y: rect.midY - icon / 2, width: icon, height: icon)
        symbol(nav.maneuver.symbol, in: iconRect.insetBy(dx: icon * 0.08, dy: icon * 0.08), color: .white, weight: .semibold)
        let x = iconRect.maxX + pad * 0.8
        let w = rect.maxX - x - pad
        let distanceFont = font(rect.height * 0.2, .bold)
        let instructionFont = font(rect.height * 0.15, .medium)
        let instructionH = instructionFont.lineHeight * 2 + 2
        let blockH = distanceFont.lineHeight + instructionH
        let y = rect.midY - blockH / 2
        text(distanceText(nav.distanceToTurn), CGRect(x: x, y: y, width: w, height: distanceFont.lineHeight + 2),
             font: distanceFont)
        text(nav.instruction, CGRect(x: x, y: y + distanceFont.lineHeight, width: w, height: instructionH),
             font: instructionFont, color: UIColor(white: 1, alpha: 0.85), lines: 2)
    }

    /// Compact now playing: thumbnail, title, artist and progress over blurred artwork.
    private static func drawMusicCompact(_ m: DashMusic, in rect: CGRect) {
        let shape = UIBezierPath(roundedRect: rect, cornerRadius: min(rect.width, rect.height) * 0.14)
        UIGraphicsGetCurrentContext()?.saveGState()
        shape.addClip()
        UIColor(red: 0.14, green: 0.15, blue: 0.18, alpha: 1).setFill(); UIRectFill(rect)
        if let artwork = m.artwork, let blurred = blurredArtwork(artwork) {
            let image = UIImage(cgImage: blurred)
            image.draw(in: fill(image.size, in: rect))
            UIColor(white: 0, alpha: 0.5).setFill()
            UIRectFillUsingBlendMode(rect, .normal)
        }
        UIGraphicsGetCurrentContext()?.restoreGState()

        let pad = rect.height * 0.14
        let barY = rect.maxY - pad - 3
        let thumb = barY - rect.minY - pad * 1.8
        let thumbRect = CGRect(x: rect.minX + pad, y: rect.minY + pad, width: thumb, height: thumb)
        drawArtwork(m.artwork, in: thumbRect, radius: thumb * 0.12)
        let x = thumbRect.maxX + pad * 0.8
        let w = rect.maxX - x - pad
        let titleFont = font(rect.height * 0.17, .bold)
        let artistFont = font(rect.height * 0.14, .medium)
        let y = thumbRect.midY - (titleFont.lineHeight + artistFont.lineHeight) / 2
        text(m.title, CGRect(x: x, y: y, width: w, height: titleFont.lineHeight + 2), font: titleFont)
        text(m.artist, CGRect(x: x, y: y + titleFont.lineHeight, width: w, height: artistFont.lineHeight + 2),
             font: artistFont, color: UIColor(white: 1, alpha: 0.7))
        let bar = CGRect(x: rect.minX + pad, y: barY, width: rect.width - pad * 2, height: 3)
        UIColor(white: 1, alpha: 0.25).setFill()
        UIBezierPath(roundedRect: bar, cornerRadius: 1.5).fill()
        if let progress = m.progress(at: Date()) {
            UIColor.white.setFill()
            UIBezierPath(roundedRect: CGRect(x: bar.minX, y: bar.minY, width: max(3, bar.width * CGFloat(progress)), height: 3),
                         cornerRadius: 1.5).fill()
        }
    }

    /// Dashboard map: full-width "arrival" bar along the bottom of the map.
    private static func drawArrivalPill(_ nav: DashNav, in map: CGRect) {
        let h = map.height * 0.14
        let pad = map.height * 0.04
        let pill = CGRect(x: map.minX + pad, y: map.maxY - h - pad, width: map.width - pad * 2, height: h)
        UIColor(red: 0.10, green: 0.11, blue: 0.13, alpha: 0.92).setFill()
        UIBezierPath(roundedRect: pill, cornerRadius: h * 0.3).fill()
        let minutes = max(1, Int((nav.remainingTime / 60).rounded()))
        let label = thai ? "ถึง \(clock.string(from: nav.eta)) · \(minutes) นาที" : "\(clock.string(from: nav.eta)) arrival · \(minutes) min"
        let f = font(h * 0.44, .bold)
        text(label, CGRect(x: pill.minX, y: pill.midY - f.lineHeight / 2, width: pill.width, height: f.lineHeight + 2),
             font: f, align: .center)
    }

    /// Full-screen now playing in the style of Apple Music's lyrics view: vivid blurred artwork,
    /// a vertically centred artwork/title block on the left and a few airy lyric lines on the right.
    private static func drawMusicFull(_ m: DashMusic, in rect: CGRect) {
        let now = Date()
        let h = rect.height
        let shape = UIBezierPath(roundedRect: rect, cornerRadius: h * 0.06)
        UIGraphicsGetCurrentContext()?.saveGState()
        shape.addClip()
        card.setFill(); UIRectFill(rect)
        if let artwork = m.artwork, let blurred = blurredArtwork(artwork) {
            let image = UIImage(cgImage: blurred)
            image.draw(in: fill(image.size, in: rect))
            UIColor(white: 0, alpha: 0.28).setFill()
            UIRectFillUsingBlendMode(rect, .normal)
        }
        UIGraphicsGetCurrentContext()?.restoreGState()

        let pad = h * 0.08
        let titleFont = font(h * 0.06, .bold)
        let artistFont = font(h * 0.048, .medium)
        let timeFont = font(h * 0.038, .medium)
        let soft = UIColor(white: 1, alpha: 0.72)

        // Left block, centred vertically: artwork, title, artist, progress, times.
        let side = min(h * 0.56, rect.width * 0.3)
        let blockH = side + h * 0.04 + titleFont.lineHeight + artistFont.lineHeight + h * 0.045 + 3 + h * 0.02 + timeFont.lineHeight
        let x = rect.minX + pad * 1.2
        let art = CGRect(x: x, y: rect.midY - blockH / 2, width: side, height: side)
        drawArtwork(m.artwork, in: art, radius: side * 0.06)
        var y = art.maxY + h * 0.04
        text(m.title, CGRect(x: x, y: y, width: side, height: titleFont.lineHeight + 2), font: titleFont)
        y += titleFont.lineHeight
        text(m.artist, CGRect(x: x, y: y, width: side, height: artistFont.lineHeight + 2), font: artistFont, color: soft)
        y += artistFont.lineHeight + h * 0.045
        UIColor(white: 1, alpha: 0.3).setFill()
        UIBezierPath(roundedRect: CGRect(x: x, y: y, width: side, height: 3), cornerRadius: 1.5).fill()
        let elapsed = m.elapsed(at: now)
        if let progress = m.progress(at: now) {
            UIColor.white.setFill()
            UIBezierPath(roundedRect: CGRect(x: x, y: y, width: max(3, side * CGFloat(progress)), height: 3),
                         cornerRadius: 1.5).fill()
        }
        y += 3 + h * 0.02
        text(timeText(elapsed), CGRect(x: x, y: y, width: side / 2, height: timeFont.lineHeight + 2), font: timeFont, color: soft)
        if m.duration > 0 {
            text("-" + timeText(max(0, m.duration - elapsed)),
                 CGRect(x: x + side / 2, y: y, width: side / 2, height: timeFont.lineHeight + 2),
                 font: timeFont, color: soft, align: .right)
        }

        // Right column.
        let colX = art.maxX + pad * 1.6
        let col = CGRect(x: colX, y: rect.minY + pad * 0.5, width: rect.maxX - colX - pad * 1.2, height: h - pad)
        guard let lines = m.lyrics, !lines.isEmpty else {
            let big = font(h * 0.1, .bold)
            let bigH = measured(m.title, font: big, width: col.width, maxHeight: big.lineHeight * 2 + 2)
            text(m.title, CGRect(x: col.minX, y: col.midY - bigH / 2 - artistFont.lineHeight / 2, width: col.width,
                                 height: bigH), font: big, lines: 2)
            text(m.artist, CGRect(x: col.minX, y: col.midY + bigH / 2 - artistFont.lineHeight / 2 + h * 0.02,
                                  width: col.width, height: artistFont.lineHeight * 1.5),
                 font: font(h * 0.062, .medium), color: soft)
            return
        }
        let index = lines.lastIndex(where: { $0.time <= elapsed + 0.3 })
        let currentFont = font(h * 0.095, .bold)
        let otherFont = font(h * 0.078, .bold)
        let gap = h * 0.07
        func lineText(_ i: Int) -> String { lines[i].text.isEmpty ? "♪" : lines[i].text }

        UIGraphicsGetCurrentContext()?.saveGState()
        UIBezierPath(rect: col).addClip()
        // The sung line is centred a little above the middle; one line above, up to three below.
        let current = index.map(lineText) ?? "♪"
        let currentH = measured(current, font: currentFont, width: col.width, maxHeight: currentFont.lineHeight * 2 + 2)
        let currentY = col.minY + col.height * 0.42 - currentH / 2
        text(current, CGRect(x: col.minX, y: currentY, width: col.width, height: currentH), font: currentFont, lines: 2)

        if let index, index > 0 {
            let prev = lineText(index - 1)
            let ph = measured(prev, font: otherFont, width: col.width, maxHeight: otherFont.lineHeight * 2 + 2)
            let py = currentY - gap - ph
            if py > col.minY - ph * 0.3 {
                text(prev, CGRect(x: col.minX, y: py, width: col.width, height: ph), font: otherFont,
                     color: UIColor(white: 1, alpha: 0.3), lines: 2)
            }
        }
        var down = currentY + currentH + gap
        let fades: [CGFloat] = [0.55, 0.4, 0.28]
        var i = (index ?? -1) + 1
        for fade in fades where i < lines.count && down < col.maxY {
            let next = lineText(i)
            let nh = measured(next, font: otherFont, width: col.width, maxHeight: otherFont.lineHeight * 2 + 2)
            text(next, CGRect(x: col.minX, y: down, width: col.width, height: nh), font: otherFont,
                 color: UIColor(white: 1, alpha: fade), lines: 2)
            down += nh + gap
            i += 1
        }
        UIGraphicsGetCurrentContext()?.restoreGState()
    }

    /// Eco: black screen, white text, no map or artwork. Nothing to snapshot or blur, and the
    /// stream drops to a few frames a second (see CarbitBridge), so it's the cheapest view.
    private static func drawEco(_ s: DashSnapshot, in rect: CGRect) {
        UIColor.black.setFill(); UIRectFill(rect)
        let h = rect.height
        var bottom = rect.maxY
        if let m = s.music, !m.title.isEmpty {
            let f = font(h * 0.075, .medium)
            bottom = rect.maxY - h * 0.05 - f.lineHeight
            text("♪ " + (m.artist.isEmpty ? m.title : "\(m.title) · \(m.artist)"),
                 CGRect(x: rect.minX + h * 0.1, y: bottom, width: rect.width - h * 0.2, height: f.lineHeight + 2),
                 font: f, color: dim, align: .center)
        }
        let area = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: bottom - rect.minY)
        guard let nav = s.nav else {
            let big = font(area.height * 0.36, .bold)
            text(clock.string(from: Date()), CGRect(x: area.minX, y: area.midY - big.lineHeight / 2,
                                                   width: area.width, height: big.lineHeight + 2), font: big, align: .center)
            return
        }
        let now = nav.distanceToTurn < 30 && nav.maneuver != .arrive
        let distance = now ? (thai ? "ตอนนี้" : "Now") : distanceText(nav.distanceToTurn)
        let big = font(area.height * 0.3, .bold)
        let distanceW = (distance as NSString).size(withAttributes: [.font: big]).width
        let icon = area.height * 0.42
        let gap = icon * 0.25
        let total = icon + gap + distanceW
        let x0 = area.midX - total / 2
        let top = area.minY + area.height * 0.12
        symbol(nav.maneuver.symbol, in: CGRect(x: x0, y: top, width: icon, height: icon), color: .white, weight: .bold)
        text(distance, CGRect(x: x0 + icon + gap, y: top + icon / 2 - big.lineHeight / 2,
                              width: distanceW + 2, height: big.lineHeight + 2), font: big)
        if !now, nav.distanceToTurn < approach {
            let barH = max(3, area.height * 0.022)
            let track = CGRect(x: x0, y: top + icon + area.height * 0.06, width: total, height: barH)
            UIColor(white: 1, alpha: 0.2).setFill()
            UIBezierPath(roundedRect: track, cornerRadius: barH / 2).fill()
            var left = track
            left.size.width = track.width * CGFloat(max(0, min(1, nav.distanceToTurn / approach)))
            UIColor.white.setFill()
            UIBezierPath(roundedRect: left, cornerRadius: barH / 2).fill()
        }
        let minutes = max(1, Int((nav.remainingTime / 60).rounded()))
        let time = minutes >= 60
            ? (thai ? "\(minutes / 60) ชม. \(minutes % 60) นาที" : "\(minutes / 60) h \(minutes % 60) min")
            : (thai ? "\(minutes) นาที" : "\(minutes) min")
        let small = font(area.height * 0.1, .medium)
        text("\(time) · \(distanceText(nav.remaining)) · \(clock.string(from: nav.eta))",
             CGRect(x: area.minX, y: area.maxY - small.lineHeight - area.height * 0.06,
                    width: area.width, height: small.lineHeight + 2), font: small, color: dim, align: .center)
    }


    /// Lyrics only: black screen, the line being sung in white, centred, sized to fit one line,
    /// with the song at the bottom.
    private static func drawLyricsOnly(_ s: DashSnapshot, in rect: CGRect) {
        UIColor.black.setFill(); UIRectFill(rect)
        let h = rect.height
        var area = rect.insetBy(dx: h * 0.1, dy: h * 0.08)
        guard let m = s.music else {
            centered("♪", in: area, font: font(h * 0.14, .bold), color: UIColor(white: 1, alpha: 0.3))
            return
        }
        guard let lines = m.lyrics, !lines.isEmpty else {
            // No synced lyrics: show the song instead.
            let big = font(h * 0.11, .bold)
            let title = CGRect(x: area.minX, y: area.midY - big.lineHeight, width: area.width, height: big.lineHeight + 2)
            text(m.title, title, font: big, align: .center)
            text(m.artist, CGRect(x: area.minX, y: title.maxY + h * 0.02, width: area.width, height: big.lineHeight),
                 font: font(h * 0.07, .medium), color: UIColor(white: 1, alpha: 0.5), align: .center)
            return
        }
        // Song name along the bottom, so it is clear what is playing between lines.
        let foot = font(h * 0.045, .medium)
        let footY = rect.maxY - h * 0.04 - foot.lineHeight
        text(m.artist.isEmpty ? m.title : "\(m.title) · \(m.artist)",
             CGRect(x: area.minX, y: footY, width: area.width, height: foot.lineHeight + 2),
             font: foot, color: UIColor(white: 1, alpha: 0.35), align: .center)
        area.size.height = footY - h * 0.03 - area.minY
        let t = m.elapsed(at: Date()) + 0.3
        let line = lines.last(where: { $0.time <= t })?.text ?? ""
        if line.isEmpty {
            centered("♪", in: area, font: font(h * 0.14, .bold), color: UIColor(white: 1, alpha: 0.3))
            return
        }
        // Largest size that fits on one line; very long lines wrap to two at the minimum size.
        var size = h * 0.17
        while size > h * 0.085,
              (line as NSString).size(withAttributes: [.font: font(size, .bold)]).width > area.width {
            size -= h * 0.005
        }
        centered(line, in: area, font: font(size, .bold), color: .white)
    }

    private static func centered(_ string: String, in area: CGRect, font: UIFont, color: UIColor) {
        let height = measured(string, font: font, width: area.width, maxHeight: font.lineHeight * 2 + 2)
        text(string, CGRect(x: area.minX, y: area.midY - height / 2, width: area.width, height: height),
             font: font, color: color, align: .center, lines: 2)
    }

    /// Music-only layout while navigating: a compact next-turn pill so turns aren't missed.
    private static func drawMiniTurn(_ nav: DashNav, in rect: CGRect) {
        let h = rect.height * 0.13
        let pad = rect.height * 0.04
        let distanceFont = font(h * 0.5, .bold)
        let label = distanceText(nav.distanceToTurn)
        let textW = (label as NSString).size(withAttributes: [.font: distanceFont]).width + 2
        let pill = CGRect(x: rect.maxX - pad - (h * 1.2 + textW + h * 0.4), y: rect.minY + pad,
                          width: h * 1.2 + textW + h * 0.4, height: h)
        turnGreen.setFill()
        UIBezierPath(roundedRect: pill, cornerRadius: h * 0.3).fill()
        symbol(nav.maneuver.symbol, in: CGRect(x: pill.minX + h * 0.2, y: pill.minY + h * 0.18, width: h * 0.7, height: h * 0.64),
               color: .white, weight: .bold)
        text(label, CGRect(x: pill.minX + h * 1.1, y: pill.midY - distanceFont.lineHeight / 2, width: textW,
                           height: distanceFont.lineHeight + 2), font: distanceFont)
    }

    private static func timeText(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    /// Map-only layout: a small now-playing pill — top-right, or above the trip pill while
    /// navigating so it never collides with the turn banner.
    private static func drawMiniMusic(_ m: DashMusic, in map: CGRect, navigating: Bool) {
        let h = map.height * 0.12
        let pad = map.height * 0.04
        let titleFont = font(h * 0.4, .semibold)
        let label = m.artist.isEmpty ? m.title : "\(m.title) · \(m.artist)"
        let textW = min(map.width * 0.4, (label as NSString).size(withAttributes: [.font: titleFont]).width + 2)
        let width = h + textW + h * 0.5
        let y = navigating ? map.maxY - pad - map.height * 0.13 - pad * 0.6 - h : map.minY + pad
        let pill = CGRect(x: map.maxX - pad - width, y: y, width: width, height: h)
        UIColor(red: 0.10, green: 0.11, blue: 0.13, alpha: 0.9).setFill()
        UIBezierPath(roundedRect: pill, cornerRadius: h / 2).fill()
        drawArtwork(m.artwork, in: CGRect(x: pill.minX + h * 0.12, y: pill.minY + h * 0.12, width: h * 0.76, height: h * 0.76),
                    radius: h * 0.38)
        text(label, CGRect(x: pill.minX + h, y: pill.midY - titleFont.lineHeight / 2, width: textW,
                           height: titleFont.lineHeight + 2), font: titleFont)
    }

    // MARK: - Side card

    /// CarPlay-style Now Playing: blurred artwork fills the card, no (untappable) controls.
    /// With lyrics: small artwork + title on top, the sung line large. Without: big artwork.
    private static func drawMusic(_ m: DashMusic, in rect: CGRect) {
        let radius = min(rect.width, rect.height) * 0.09
        let shape = UIBezierPath(roundedRect: rect, cornerRadius: radius)
        let now = Date()
        let lyric = currentLyric(m, at: now)

        // Background: blurred, darkened artwork (or the plain card colour).
        UIGraphicsGetCurrentContext()?.saveGState()
        shape.addClip()
        card.setFill(); UIRectFill(rect)
        if let artwork = m.artwork, let blurred = blurredArtwork(artwork) {
            let image = UIImage(cgImage: blurred)
            image.draw(in: fill(image.size, in: rect))
            if let ctx = UIGraphicsGetCurrentContext(),
               let shade = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                      colors: [UIColor(white: 0, alpha: 0.30).cgColor,
                                               UIColor(white: 0, alpha: 0.72).cgColor] as CFArray,
                                      locations: [0, 1]) {
                ctx.drawLinearGradient(shade, start: CGPoint(x: rect.midX, y: rect.minY),
                                       end: CGPoint(x: rect.midX, y: rect.maxY), options: [])
            }
        }
        UIGraphicsGetCurrentContext()?.restoreGState()
        UIColor(white: 1, alpha: 0.08).setStroke()
        shape.lineWidth = 1
        shape.stroke()

        let pad = rect.width * 0.08
        let inner = rect.insetBy(dx: pad, dy: pad)

        // Thin progress line along the bottom.
        let barY = inner.maxY - 3
        UIColor(white: 1, alpha: 0.22).setFill()
        UIBezierPath(roundedRect: CGRect(x: inner.minX, y: barY, width: inner.width, height: 3), cornerRadius: 1.5).fill()
        if let progress = m.progress(at: now) {
            UIColor.white.setFill()
            UIBezierPath(roundedRect: CGRect(x: inner.minX, y: barY, width: max(3, inner.width * CGFloat(progress)),
                                             height: 3), cornerRadius: 1.5).fill()
        }

        let titleFont = font(rect.height * 0.062, .bold)
        let artistFont = font(rect.height * 0.05, .medium)
        let soft = UIColor(white: 1, alpha: 0.72)

        if let lyric {
            // Header: thumbnail + title/artist.
            let thumb = titleFont.lineHeight + artistFont.lineHeight
            let thumbRect = CGRect(x: inner.minX, y: inner.minY, width: thumb, height: thumb)
            drawArtwork(m.artwork, in: thumbRect, radius: thumb * 0.18)
            let x = thumbRect.maxX + pad * 0.6
            let w = inner.maxX - x
            text(m.title, CGRect(x: x, y: inner.minY, width: w, height: titleFont.lineHeight + 2), font: titleFont)
            text(m.artist, CGRect(x: x, y: inner.minY + titleFont.lineHeight, width: w, height: artistFont.lineHeight + 2),
                 font: artistFont, color: soft)

            // Lyrics: the whole sung line, shrinking the type until it fits (never truncated);
            // the next line dim beneath it only if it fits completely too.
            let top = thumbRect.maxY + inner.height * 0.08
            let bottom = barY - inner.height * 0.05
            let current = lyric.current.isEmpty ? "♪" : lyric.current
            let lineFont = fitting(current, width: inner.width, maxHeight: (bottom - top) * 0.72,
                                   from: rect.height * 0.085, to: rect.height * 0.05, weight: .bold)
            let currentH = measured(current, font: lineFont, width: inner.width, maxHeight: .greatestFiniteMagnitude)
            text(current, CGRect(x: inner.minX, y: top, width: inner.width, height: currentH + 2), font: lineFont, lines: 0)
            if let next = lyric.next, !next.isEmpty {
                let nextTop = top + currentH + inner.height * 0.04
                let nextFont = fitting(next, width: inner.width, maxHeight: bottom - nextTop,
                                       from: rect.height * 0.06, to: rect.height * 0.042, weight: .semibold)
                let nextH = measured(next, font: nextFont, width: inner.width, maxHeight: .greatestFiniteMagnitude)
                if nextTop + nextH <= bottom + 1 {
                    text(next, CGRect(x: inner.minX, y: nextTop, width: inner.width, height: nextH + 2),
                         font: nextFont, color: UIColor(white: 1, alpha: 0.45), lines: 0)
                }
            }
        } else {
            // Big centred artwork with title and artist under it.
            let textH = titleFont.lineHeight + artistFont.lineHeight + inner.height * 0.06
            let side = min(inner.width, barY - inner.minY - textH - inner.height * 0.06)
            let artRect = CGRect(x: inner.midX - side / 2, y: inner.minY, width: side, height: side)
            drawArtwork(m.artwork, in: artRect, radius: side * 0.08)
            let titleY = artRect.maxY + inner.height * 0.05
            text(m.title, CGRect(x: inner.minX, y: titleY, width: inner.width, height: titleFont.lineHeight + 2),
                 font: titleFont, align: .center)
            text(m.artist, CGRect(x: inner.minX, y: titleY + titleFont.lineHeight, width: inner.width,
                                  height: artistFont.lineHeight + 2), font: artistFont, color: soft, align: .center)
        }
    }

    private static func drawArtwork(_ artwork: CGImage?, in rect: CGRect, radius: CGFloat) {
        let shape = UIBezierPath(roundedRect: rect, cornerRadius: radius)
        UIGraphicsGetCurrentContext()?.saveGState()
        shape.addClip()
        if let artwork {
            let image = UIImage(cgImage: artwork)
            image.draw(in: fill(image.size, in: rect))
        } else {
            raised.setFill(); UIRectFill(rect)
            symbol("music.note", in: rect.insetBy(dx: rect.width * 0.28, dy: rect.height * 0.28), color: dim, weight: .regular)
        }
        UIGraphicsGetCurrentContext()?.restoreGState()
    }

    /// Largest font between `from` and `to` whose wrapped text fits `maxHeight`.
    private static func fitting(_ string: String, width: CGFloat, maxHeight: CGFloat,
                                from: CGFloat, to: CGFloat, weight: UIFont.Weight) -> UIFont {
        var size = from
        while size > to,
              measured(string, font: font(size, weight), width: width, maxHeight: .greatestFiniteMagnitude) > maxHeight {
            size -= 1
        }
        return font(max(size, to), weight)
    }

    /// Height the text actually takes when wrapped into `width`.
    private static func measured(_ string: String, font: UIFont, width: CGFloat, maxHeight: CGFloat) -> CGFloat {
        let box = (string as NSString).boundingRect(with: CGSize(width: width, height: maxHeight),
                                                    options: [.usesLineFragmentOrigin], attributes: [.font: font],
                                                    context: nil)
        return min(maxHeight, ceil(box.height))
    }

    // Blur is computed once per artwork; renderer calls all come from the encoder queue.
    private static var blurSource: CGImage?
    private static var blurResult: CGImage?
    private static let blurContext = CIContext(options: [.useSoftwareRenderer: true])

    // The encoder queue and the phone's dash preview both render, so guard the cache.
    private static let blurLock = NSLock()

    private static func blurredArtwork(_ image: CGImage) -> CGImage? {
        blurLock.lock(); defer { blurLock.unlock() }
        if image === blurSource { return blurResult }
        blurSource = image
        let source = CIImage(cgImage: image)
        let filter = CIFilter.gaussianBlur()
        filter.inputImage = source.clampedToExtent()
        filter.radius = Float(max(image.width, image.height)) * 0.08
        let saturate = CIFilter.colorControls()
        saturate.inputImage = filter.outputImage
        saturate.saturation = 1.3
        blurResult = saturate.outputImage.flatMap { blurContext.createCGImage($0, from: source.extent) }
        return blurResult
    }

    private static func currentLyric(_ m: DashMusic, at now: Date) -> (current: String, next: String?)? {
        guard let lines = m.lyrics, !lines.isEmpty else { return nil }
        let t = m.elapsed(at: now) + 0.3
        guard let index = lines.lastIndex(where: { $0.time <= t }) else {
            return ("♪", lines.first?.text)
        }
        return (lines[index].text, index + 1 < lines.count ? lines[index + 1].text : nil)
    }

    private static func drawClock(in rect: CGRect) {
        let shape = UIBezierPath(roundedRect: rect, cornerRadius: min(rect.width, rect.height) * 0.09)
        card.setFill(); shape.fill()
        let now = Date()
        let big = font(rect.width * 0.27, .bold)
        text(clock.string(from: now),
             CGRect(x: rect.minX, y: rect.midY - big.lineHeight * 0.75, width: rect.width, height: big.lineHeight + 2),
             font: big, align: .center)
        text(dayFormat.string(from: now),
             CGRect(x: rect.minX, y: rect.midY + big.lineHeight * 0.3, width: rect.width, height: rect.height * 0.15),
             font: font(rect.width * 0.09, .medium), color: dim, align: .center)
    }

    // MARK: - Helpers

    private static func symbol(_ name: String, in rect: CGRect, color: UIColor, weight: UIImage.SymbolWeight) {
        guard let img = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(weight: weight))?
            .withTintColor(color, renderingMode: .alwaysOriginal) else { return }
        img.draw(in: fit(img.size, in: rect))
    }

    private static func font(_ size: CGFloat, _ weight: UIFont.Weight) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        guard let rounded = base.fontDescriptor.withDesign(.rounded) else { return base }
        return UIFont(descriptor: rounded, size: size)
    }

    private static func text(_ string: String, _ rect: CGRect, font: UIFont, color: UIColor = .white,
                             align: NSTextAlignment = .left, lines: Int = 1) {
        // lines: 1 = single line with "…", 2+ = wrap then "…", 0 = wrap with no truncation.
        let style = NSMutableParagraphStyle()
        style.alignment = align
        style.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
        let options: NSStringDrawingOptions = lines == 0 ? [.usesLineFragmentOrigin]
            : [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        (string as NSString).draw(with: rect, options: options,
                                  attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style],
                                  context: nil)
    }

    private static func fill(_ size: CGSize, in rect: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return rect }
        let k = max(rect.width / size.width, rect.height / size.height)
        let w = size.width * k, h = size.height * k
        return CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
    }

    private static func fit(_ size: CGSize, in rect: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return rect }
        let k = min(rect.width / size.width, rect.height / size.height)
        let w = size.width * k, h = size.height * k
        return CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
    }

    static func distanceText(_ meters: Double) -> String {
        let m = thai ? "ม." : "m", km = thai ? "กม." : "km"
        if meters < 1000 { return "\(Int((meters / 10).rounded() * 10)) \(m)" }
        if meters < 100_000 { return String(format: "%.1f %@", meters / 1000, km) }
        return "\(Int((meters / 1000).rounded())) \(km)"
    }
}

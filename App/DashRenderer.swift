// SPDX-License-Identifier: AGPL-3.0-or-later
import UIKit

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
    private static let good = UIColor(red: 0.30, green: 0.85, blue: 0.45, alpha: 1)
    private static let routeBlue = UIColor(red: 0.26, green: 0.52, blue: 0.96, alpha: 1)
    private static let dim = UIColor(white: 0.66, alpha: 1)
    private static let thai = Locale.preferredLanguages.first?.hasPrefix("th") ?? false
    private static let clock: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f
    }()
    private static let dayFormat: DateFormatter = {
        let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("EEEdMMM"); return f
    }()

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
        if inner.width >= inner.height {
            let sideW = (inner.width * 0.3).rounded()
            return Rects(content: content, safe: safe,
                         map: CGRect(x: inner.minX + sideW + gap, y: inner.minY,
                                     width: inner.width - sideW - gap, height: inner.height),
                         side: CGRect(x: inner.minX, y: inner.minY, width: sideW, height: inner.height))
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
        if let music = s.music { drawMusic(music, in: r.side) } else { drawClock(in: r.side) }
        drawMap(s, in: r.map)
        if let nav = s.nav {
            drawTurnBanner(nav, in: r.map)
            drawTripPill(nav, in: r.map)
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
        guard let map = s.map else {
            text(s.speedKmh == nil ? (thai ? "กำลังรอ GPS…" : "Waiting for GPS…") : (thai ? "กำลังโหลดแผนที่…" : "Loading map…"),
                 CGRect(x: rect.minX, y: rect.midY - 14, width: rect.width, height: 30),
                 font: font(20, .medium), color: dim, align: .center)
            return
        }
        UIGraphicsGetCurrentContext()?.saveGState()
        shape.addClip()
        UIImage(cgImage: map).draw(in: rect)
        UIGraphicsGetCurrentContext()?.restoreGState()

        // Rider puck: the map is heading-up, so the arrow always points up.
        let a = min(rect.width, rect.height) * 0.055
        let c = CGPoint(x: rect.minX + rect.width * min(0.95, max(0.05, s.mapAnchor.x)),
                        y: rect.minY + rect.height * min(0.95, max(0.05, s.mapAnchor.y)))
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

    private static func drawTurnBanner(_ nav: DashNav, in map: CGRect) {
        let pad = map.height * 0.04
        let h = map.height * 0.24
        let banner = CGRect(x: map.minX + pad, y: map.minY + pad, width: map.width * 0.66, height: h)
        turnGreen.setFill()
        UIBezierPath(roundedRect: banner, cornerRadius: h * 0.22).fill()

        let icon = h * 0.62
        let iconRect = CGRect(x: banner.minX + h * 0.16, y: banner.midY - icon / 2, width: icon, height: icon)
        symbol(nav.maneuver.symbol, in: iconRect, color: .white, weight: .bold)
        let x = iconRect.maxX + h * 0.18
        let w = banner.maxX - x - h * 0.16
        let distanceFont = font(h * 0.36, .bold)
        text(distanceText(nav.distanceToTurn),
             CGRect(x: x, y: banner.minY + h * 0.1, width: w, height: distanceFont.lineHeight + 2), font: distanceFont)
        text(nav.instruction, CGRect(x: x, y: banner.minY + h * 0.56, width: w, height: h * 0.36),
             font: font(h * 0.2, .medium), color: UIColor(white: 1, alpha: 0.9))

        guard let then = nav.then else { return }
        let th = h * 0.5
        let label = thai ? "แล้ว" : "Then"
        let labelFont = font(th * 0.44, .semibold)
        let labelW = (label as NSString).size(withAttributes: [.font: labelFont]).width
        let pill = CGRect(x: banner.minX, y: banner.maxY + pad * 0.4,
                          width: labelW + th * 1.3, height: th)
        thenGreen.setFill()
        UIBezierPath(roundedRect: pill, cornerRadius: th * 0.3).fill()
        text(label, CGRect(x: pill.minX + th * 0.25, y: pill.midY - labelFont.lineHeight / 2,
                           width: labelW + 2, height: labelFont.lineHeight + 2), font: labelFont)
        symbol(then.symbol, in: CGRect(x: pill.maxX - th * 0.85, y: pill.minY + th * 0.2,
                                       width: th * 0.6, height: th * 0.6), color: .white, weight: .bold)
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

    // MARK: - Side card

    private static func drawMusic(_ m: DashMusic, in rect: CGRect) {
        let shape = UIBezierPath(roundedRect: rect, cornerRadius: min(rect.width, rect.height) * 0.09)
        card.setFill(); shape.fill()
        let pad = rect.width * 0.08
        let inner = rect.insetBy(dx: pad, dy: pad)

        let now = Date()
        let lyric = currentLyric(m, at: now)

        // Full-width artwork, cropped to fill (aspect-fill) so it never stretches; smaller with lyrics.
        let art = inner.height * (lyric == nil ? 0.5 : 0.3)
        let artRect = CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: art)
        let artShape = UIBezierPath(roundedRect: artRect, cornerRadius: min(artRect.width, art) * 0.1)
        if let artwork = m.artwork {
            UIGraphicsGetCurrentContext()?.saveGState()
            artShape.addClip()
            let image = UIImage(cgImage: artwork)
            image.draw(in: fill(image.size, in: artRect))
            UIGraphicsGetCurrentContext()?.restoreGState()
        } else {
            raised.setFill(); artShape.fill()
            symbol("music.note", in: artRect.insetBy(dx: art * 0.28, dy: art * 0.28), color: dim, weight: .regular)
        }

        // Controls along the bottom (display only).
        let ctlH = inner.height * 0.16
        let ctl = CGRect(x: inner.minX, y: inner.maxY - ctlH, width: inner.width, height: ctlH)
        let playW = ctl.width * 0.42
        let play = CGRect(x: ctl.minX, y: ctl.minY, width: playW, height: ctlH)
        raised.setFill()
        UIBezierPath(roundedRect: play, cornerRadius: ctlH / 2).fill()
        symbol(m.isPlaying ? "pause.fill" : "play.fill", in: play.insetBy(dx: playW * 0.3, dy: ctlH * 0.26),
               color: .white, weight: .bold)
        let rest = ctl.width - playW
        symbol("backward.end.fill", in: CGRect(x: play.maxX + rest * 0.12, y: ctl.minY + ctlH * 0.26,
                                               width: rest * 0.3, height: ctlH * 0.48), color: .white, weight: .bold)
        symbol("forward.end.fill", in: CGRect(x: play.maxX + rest * 0.58, y: ctl.minY + ctlH * 0.26,
                                              width: rest * 0.3, height: ctlH * 0.48), color: .white, weight: .bold)

        // Progress line above the controls.
        let barY = ctl.minY - inner.height * 0.07
        raised.setFill()
        UIBezierPath(roundedRect: CGRect(x: inner.minX, y: barY, width: inner.width, height: 3), cornerRadius: 1.5).fill()
        if let progress = m.progress(at: now) {
            UIColor.white.setFill()
            UIBezierPath(roundedRect: CGRect(x: inner.minX, y: barY, width: inner.width * CGFloat(progress), height: 3),
                         cornerRadius: 1.5).fill()
        }

        // Title and artist under the artwork.
        let titleFont = font(rect.height * 0.062, .bold)
        let artistFont = font(rect.height * 0.048, .regular)
        let titleY = artRect.maxY + inner.height * 0.04
        let artistY = titleY + titleFont.lineHeight
        text(m.title, CGRect(x: inner.minX, y: titleY, width: inner.width, height: titleFont.lineHeight + 2), font: titleFont)
        text(m.artist, CGRect(x: inner.minX, y: artistY, width: inner.width, height: artistFont.lineHeight + 2),
             font: artistFont, color: dim)

        // Synced lyrics: current line bright (up to 2 lines), next line dim.
        guard let lyric else { return }
        let top = artistY + artistFont.lineHeight + inner.height * 0.04
        let bottom = barY - inner.height * 0.03
        guard bottom > top else { return }
        let lineFont = font(rect.height * 0.058, .semibold)
        let nextFont = font(rect.height * 0.046, .medium)
        let currentH = min(lineFont.lineHeight * 2 + 2, bottom - top - nextFont.lineHeight)
        text(lyric.current.isEmpty ? "♪" : lyric.current, CGRect(x: inner.minX, y: top, width: inner.width, height: currentH),
             font: lineFont, lines: 2)
        if let next = lyric.next, !next.isEmpty {
            text(next, CGRect(x: inner.minX, y: bottom - nextFont.lineHeight - 1, width: inner.width,
                              height: nextFont.lineHeight + 2), font: nextFont, color: dim)
        }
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
        let style = NSMutableParagraphStyle()
        style.alignment = align
        style.lineBreakMode = lines > 1 ? .byWordWrapping : .byTruncatingTail
        (string as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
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

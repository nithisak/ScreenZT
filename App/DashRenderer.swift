// SPDX-License-Identifier: AGPL-3.0-or-later
import UIKit

/// Draws the dash screen (map, next turn, speed, music) into each encoder frame.
///
/// Zontes/EasyConn dashes paint their own rpm/fuel/speed bar over the bottom ~12% of the
/// video, so all cards stay inside `safe` and the band below is left black to blend in.
enum DashRenderer {
    struct Rects { var content: CGRect; var safe: CGRect; var map: CGRect; var side: CGRect }

    /// Fraction of the picture hidden behind the dash's own bottom bar.
    static let bottomUnsafe: CGFloat = 0.12

    private static let card = UIColor(red: 0.06, green: 0.10, blue: 0.16, alpha: 1)
    private static let cardEdge = UIColor(red: 0.25, green: 0.65, blue: 0.90, alpha: 0.35)
    private static let accent = UIColor(red: 0.20, green: 0.75, blue: 1.00, alpha: 1)
    private static let dim = UIColor(white: 0.68, alpha: 1)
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
            let mapW = (inner.width * 0.56).rounded()
            return Rects(content: content, safe: safe,
                         map: CGRect(x: inner.minX, y: inner.minY, width: mapW, height: inner.height),
                         side: CGRect(x: inner.minX + mapW + gap, y: inner.minY,
                                      width: inner.width - mapW - gap, height: inner.height))
        }
        let mapH = (inner.height * 0.55).rounded()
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
        let gap = (r.safe.height * 0.035).rounded()
        drawMap(s, in: r.map)

        // Side column: turn (or clock) card, speed card, optional music card.
        let side = r.side
        let musicH = s.music == nil ? 0 : (side.height * 0.27).rounded()
        let speedH = (side.height * 0.24).rounded()
        let topH = side.height - speedH - gap - (musicH > 0 ? musicH + gap : 0)
        let top = CGRect(x: side.minX, y: side.minY, width: side.width, height: topH)
        let speed = CGRect(x: side.minX, y: top.maxY + gap, width: side.width, height: speedH)
        if let nav = s.nav { drawTurn(nav, in: top) } else { drawClock(in: top) }
        drawSpeed(s, in: speed)
        if let music = s.music {
            drawMusic(music, in: CGRect(x: side.minX, y: speed.maxY + gap, width: side.width, height: musicH))
        }

        if s.showFitGuide {
            let guide = UIBezierPath(rect: r.content.insetBy(dx: 2, dy: 2))
            guide.lineWidth = 4
            UIColor.systemYellow.setStroke(); guide.stroke()
            let line = UIBezierPath()
            line.move(to: CGPoint(x: r.content.minX, y: r.safe.maxY))
            line.addLine(to: CGPoint(x: r.content.maxX, y: r.safe.maxY))
            line.lineWidth = 2
            line.setLineDash([10, 8], count: 2, phase: 0)
            line.stroke()
        }
    }

    // MARK: - Cards

    private static func drawMap(_ s: DashSnapshot, in rect: CGRect) {
        let radius = rect.height * 0.06
        let shape = UIBezierPath(roundedRect: rect, cornerRadius: radius)
        card.setFill(); shape.fill()
        guard let map = s.map else {
            text(s.speedKmh == nil ? "Waiting for GPS…" : "Loading map…",
                 CGRect(x: rect.minX, y: rect.midY - 14, width: rect.width, height: 30),
                 font: font(20, .medium), color: dim, align: .center)
            stroke(shape)
            return
        }
        UIGraphicsGetCurrentContext()?.saveGState()
        shape.addClip()
        UIImage(cgImage: map).draw(in: rect)
        UIGraphicsGetCurrentContext()?.restoreGState()
        stroke(shape)

        // Heading-up map: the rider arrow always points up from the centre.
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let a = min(rect.width, rect.height) * 0.065
        let halo = UIBezierPath(ovalIn: CGRect(x: c.x - a * 1.5, y: c.y - a * 1.4, width: a * 3, height: a * 3))
        accent.withAlphaComponent(0.18).setFill(); halo.fill()
        let arrow = UIBezierPath()
        arrow.move(to: CGPoint(x: c.x, y: c.y - a))
        arrow.addLine(to: CGPoint(x: c.x + a * 0.75, y: c.y + a * 0.85))
        arrow.addLine(to: CGPoint(x: c.x, y: c.y + a * 0.45))
        arrow.addLine(to: CGPoint(x: c.x - a * 0.75, y: c.y + a * 0.85))
        arrow.close()
        accent.setFill(); arrow.fill()
        arrow.lineWidth = 2
        UIColor.white.setStroke(); arrow.stroke()
    }

    private static func drawTurn(_ nav: DashNav, in rect: CGRect) {
        let shape = cardShape(rect)
        card.setFill(); shape.fill(); stroke(shape)
        let pad = rect.height * 0.09
        let inner = rect.insetBy(dx: pad, dy: pad)
        let icon = min(inner.height * 0.55, inner.width * 0.3)

        let badge = CGRect(x: inner.minX, y: inner.minY, width: icon, height: icon)
        accent.setFill()
        UIBezierPath(roundedRect: badge, cornerRadius: icon * 0.24).fill()
        if let img = UIImage(systemName: nav.maneuver.symbol, withConfiguration:
                                UIImage.SymbolConfiguration(weight: .bold))?
            .withTintColor(UIColor(red: 0.02, green: 0.06, blue: 0.1, alpha: 1), renderingMode: .alwaysOriginal) {
            img.draw(in: fit(img.size, in: badge.insetBy(dx: icon * 0.16, dy: icon * 0.16)))
        }
        let distance = CGRect(x: badge.maxX + pad, y: inner.minY, width: inner.maxX - badge.maxX - pad, height: icon)
        let distanceFont = font(icon * 0.6, .bold)
        text(DashRenderer.distanceText(nav.distanceToTurn),
             CGRect(x: distance.minX, y: distance.midY - distanceFont.lineHeight / 2,
                    width: distance.width, height: distanceFont.lineHeight + 2),
             font: distanceFont)

        let textTop = badge.maxY + pad * 0.6
        text(nav.instruction, CGRect(x: inner.minX, y: textTop, width: inner.width, height: inner.maxY - textTop + pad * 0.5),
             font: font(rect.height * 0.12, .medium), lines: 2)
    }

    private static func drawClock(in rect: CGRect) {
        let shape = cardShape(rect)
        card.setFill(); shape.fill(); stroke(shape)
        let now = Date()
        text(clock.string(from: now),
             CGRect(x: rect.minX, y: rect.minY + rect.height * 0.16, width: rect.width, height: rect.height * 0.45),
             font: font(rect.height * 0.36, .bold), align: .center)
        text(dayFormat.string(from: now),
             CGRect(x: rect.minX, y: rect.minY + rect.height * 0.62, width: rect.width, height: rect.height * 0.2),
             font: font(rect.height * 0.12, .medium), color: dim, align: .center)
    }

    private static func drawSpeed(_ s: DashSnapshot, in rect: CGRect) {
        let shape = cardShape(rect)
        card.setFill(); shape.fill(); stroke(shape)
        let pad = rect.height * 0.14
        let inner = rect.insetBy(dx: pad, dy: pad * 0.6)
        let speed = s.speedKmh.map { "\(Int($0.rounded()))" } ?? "--"
        let speedFont = font(inner.height * 0.82, .heavy)
        let speedW = (speed as NSString).size(withAttributes: [.font: speedFont]).width
        text(speed, CGRect(x: inner.minX, y: inner.minY, width: speedW + 2, height: inner.height), font: speedFont)
        text("km/h", CGRect(x: inner.minX + speedW + pad * 0.4, y: inner.maxY - inner.height * 0.42,
                            width: inner.width * 0.3, height: inner.height * 0.4),
             font: font(inner.height * 0.26, .semibold), color: dim)

        guard let nav = s.nav else { return }
        let right = CGRect(x: inner.midX, y: inner.minY, width: inner.width / 2, height: inner.height)
        text("ETA \(clock.string(from: nav.eta))",
             CGRect(x: right.minX, y: right.minY + right.height * 0.08, width: right.width, height: right.height * 0.46),
             font: font(inner.height * 0.32, .bold), color: accent, align: .right)
        text(DashRenderer.distanceText(nav.remaining),
             CGRect(x: right.minX, y: right.minY + right.height * 0.55, width: right.width, height: right.height * 0.4),
             font: font(inner.height * 0.26, .medium), color: dim, align: .right)
    }

    private static func drawMusic(_ m: DashMusic, in rect: CGRect) {
        let shape = cardShape(rect)
        card.setFill(); shape.fill(); stroke(shape)
        let pad = rect.height * 0.14
        let art = rect.height - pad * 2
        let artRect = CGRect(x: rect.minX + pad, y: rect.minY + pad, width: art, height: art)
        let artShape = UIBezierPath(roundedRect: artRect, cornerRadius: art * 0.18)
        if let artwork = m.artwork {
            UIGraphicsGetCurrentContext()?.saveGState()
            artShape.addClip()
            UIImage(cgImage: artwork).draw(in: artRect)
            UIGraphicsGetCurrentContext()?.restoreGState()
        } else {
            accent.withAlphaComponent(0.2).setFill(); artShape.fill()
            if let note = UIImage(systemName: "music.note")?.withTintColor(accent, renderingMode: .alwaysOriginal) {
                note.draw(in: fit(note.size, in: artRect.insetBy(dx: art * 0.24, dy: art * 0.24)))
            }
        }
        let x = artRect.maxX + pad
        let w = rect.maxX - x - pad
        text(m.title, CGRect(x: x, y: artRect.minY + art * 0.04, width: w, height: art * 0.5),
             font: font(art * 0.34, .semibold))
        text(m.artist, CGRect(x: x + art * 0.32, y: artRect.minY + art * 0.54, width: w - art * 0.32, height: art * 0.42),
             font: font(art * 0.27, .regular), color: dim)
        // Small play/pause glyph before the artist.
        if let glyph = UIImage(systemName: m.isPlaying ? "play.fill" : "pause.fill")?
            .withTintColor(m.isPlaying ? accent : dim, renderingMode: .alwaysOriginal) {
            glyph.draw(in: fit(glyph.size, in: CGRect(x: x, y: artRect.minY + art * 0.6, width: art * 0.24, height: art * 0.26)))
        }
    }

    // MARK: - Helpers

    private static func cardShape(_ rect: CGRect) -> UIBezierPath {
        UIBezierPath(roundedRect: rect, cornerRadius: min(rect.height, rect.width) * 0.16)
    }

    private static func stroke(_ shape: UIBezierPath) {
        shape.lineWidth = 1.5
        cardEdge.setStroke(); shape.stroke()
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

    private static func fit(_ size: CGSize, in rect: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return rect }
        let k = min(rect.width / size.width, rect.height / size.height)
        let w = size.width * k, h = size.height * k
        return CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
    }

    static func distanceText(_ meters: Double) -> String {
        if meters < 1000 { return "\(Int((meters / 10).rounded() * 10)) m" }
        if meters < 100_000 { return String(format: "%.1f km", meters / 1000) }
        return "\(Int((meters / 1000).rounded())) km"
    }
}

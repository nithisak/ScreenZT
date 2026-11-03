// SPDX-License-Identifier: AGPL-3.0-or-later
import UIKit

/// Draws the dash screen (map, next turn, speed, music) into each encoder frame.
enum DashRenderer {
    struct Rects { var content: CGRect; var map: CGRect; var info: CGRect }

    private static let background = UIColor(red: 0.035, green: 0.07, blue: 0.12, alpha: 1)
    private static let panel = UIColor(red: 0.07, green: 0.11, blue: 0.17, alpha: 1)
    private static let accent = UIColor(red: 0.1, green: 0.7, blue: 0.95, alpha: 1)
    private static let dim = UIColor(white: 0.7, alpha: 1)
    private static let clock: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f
    }()

    /// Shared with NavigationEngine so map snapshots match the drawn map area.
    static func rects(frame: CGSize, layout: DashLayout) -> Rects {
        let w = frame.width * layout.scale, h = frame.height * layout.scale
        let content = CGRect(x: (frame.width - w) / 2 + layout.offsetX * frame.width,
                             y: (frame.height - h) / 2 + layout.offsetY * frame.height,
                             width: w, height: h).integral
        if content.width >= content.height {
            let mapW = (content.width * 0.6).rounded()
            return Rects(content: content,
                         map: CGRect(x: content.minX, y: content.minY, width: mapW, height: content.height),
                         info: CGRect(x: content.minX + mapW, y: content.minY,
                                      width: content.width - mapW, height: content.height))
        }
        let mapH = (content.height * 0.55).rounded()
        return Rects(content: content,
                     map: CGRect(x: content.minX, y: content.minY, width: content.width, height: mapH),
                     info: CGRect(x: content.minX, y: content.minY + mapH,
                                  width: content.width, height: content.height - mapH))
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
        background.setFill(); UIRectFill(r.content)
        drawMap(s, in: r.map)
        drawInfo(s, in: r.info)
        if s.showFitGuide {
            let guide = UIBezierPath(rect: r.content.insetBy(dx: 2, dy: 2))
            guide.lineWidth = 4
            UIColor.systemYellow.setStroke(); guide.stroke()
        }
    }

    private static func drawMap(_ s: DashSnapshot, in rect: CGRect) {
        guard let map = s.map else {
            text(s.speedKmh == nil ? "Waiting for GPS…" : "Loading map…",
                 CGRect(x: rect.minX, y: rect.midY - 14, width: rect.width, height: 30),
                 size: 20, color: dim, align: .center)
            return
        }
        UIImage(cgImage: map).draw(in: rect)
        // Heading-up map: the rider arrow always points up from the centre.
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let a = min(rect.width, rect.height) * 0.06
        let arrow = UIBezierPath()
        arrow.move(to: CGPoint(x: c.x, y: c.y - a))
        arrow.addLine(to: CGPoint(x: c.x + a * 0.7, y: c.y + a * 0.8))
        arrow.addLine(to: CGPoint(x: c.x, y: c.y + a * 0.4))
        arrow.addLine(to: CGPoint(x: c.x - a * 0.7, y: c.y + a * 0.8))
        arrow.close()
        accent.setFill(); arrow.fill()
        arrow.lineWidth = 2
        UIColor.white.setStroke(); arrow.stroke()
    }

    private static func drawInfo(_ s: DashSnapshot, in rect: CGRect) {
        panel.setFill(); UIRectFill(rect)
        let h = rect.height
        let pad = h * 0.04
        let inner = rect.insetBy(dx: pad, dy: 0)
        let musicH = s.music == nil ? 0 : h * 0.22
        var y = rect.minY + pad

        if let nav = s.nav {
            let icon = h * 0.26
            if let img = UIImage(systemName: nav.maneuver.symbol)?
                .withTintColor(.white, renderingMode: .alwaysOriginal) {
                img.draw(in: fit(img.size, in: CGRect(x: inner.minX, y: y, width: icon, height: icon)))
            }
            text(distanceText(nav.distanceToTurn),
                 CGRect(x: inner.minX + icon + pad, y: y + icon * 0.2, width: inner.width - icon - pad, height: icon),
                 size: icon * 0.42, weight: .bold)
            y += icon + pad * 0.5
            text(nav.instruction, CGRect(x: inner.minX, y: y, width: inner.width, height: h * 0.2),
                 size: h * 0.06)
            y += h * 0.2
            text("\(distanceText(nav.remaining)) · ETA \(clock.string(from: nav.eta))",
                 CGRect(x: inner.minX, y: y, width: inner.width, height: h * 0.08),
                 size: h * 0.05, color: dim)
        } else {
            text(clock.string(from: Date()), CGRect(x: inner.minX, y: y, width: inner.width, height: h * 0.2),
                 size: h * 0.15, weight: .bold)
            y += h * 0.2
            text("RideScreen iOS", CGRect(x: inner.minX, y: y, width: inner.width, height: h * 0.08),
                 size: h * 0.05, color: dim)
        }

        let speedY = rect.maxY - musicH - pad - h * 0.2
        text(s.speedKmh.map { "\(Int($0.rounded()))" } ?? "--",
             CGRect(x: inner.minX, y: speedY, width: inner.width * 0.6, height: h * 0.2),
             size: h * 0.16, weight: .heavy)
        text("km/h", CGRect(x: inner.minX + inner.width * 0.6, y: speedY + h * 0.08,
                            width: inner.width * 0.4, height: h * 0.1),
             size: h * 0.055, color: dim)

        if let music = s.music {
            drawMusic(music, in: CGRect(x: rect.minX, y: rect.maxY - musicH, width: rect.width, height: musicH))
        }
    }

    private static func drawMusic(_ m: DashMusic, in rect: CGRect) {
        UIColor(white: 1, alpha: 0.06).setFill(); UIRectFill(rect)
        let pad = rect.height * 0.12
        let art = rect.height - pad * 2
        let artRect = CGRect(x: rect.minX + pad, y: rect.minY + pad, width: art, height: art)
        if let artwork = m.artwork {
            UIImage(cgImage: artwork).draw(in: artRect)
        } else if let note = UIImage(systemName: "music.note")?.withTintColor(dim, renderingMode: .alwaysOriginal) {
            note.draw(in: fit(note.size, in: artRect.insetBy(dx: art * 0.2, dy: art * 0.2)))
        }
        let x = artRect.maxX + pad
        let w = rect.maxX - x - pad
        text(m.title, CGRect(x: x, y: rect.minY + pad, width: w, height: art * 0.55),
             size: art * 0.36, weight: .semibold)
        text((m.isPlaying ? "▶︎ " : "❚❚ ") + m.artist,
             CGRect(x: x, y: rect.minY + pad + art * 0.55, width: w, height: art * 0.45),
             size: art * 0.28, color: dim)
    }

    private static func text(_ string: String, _ rect: CGRect, size: CGFloat,
                             weight: UIFont.Weight = .regular, color: UIColor = .white,
                             align: NSTextAlignment = .left) {
        let style = NSMutableParagraphStyle()
        style.alignment = align
        style.lineBreakMode = .byTruncatingTail
        (string as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                  attributes: [.font: UIFont.systemFont(ofSize: size, weight: weight),
                                               .foregroundColor: color, .paragraphStyle: style],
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
        return String(format: "%.1f km", meters / 1000)
    }
}

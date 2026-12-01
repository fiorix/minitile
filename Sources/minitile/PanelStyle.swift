import AppKit

/// An sRGB colour, either fixed or adaptive between macOS Dark and Light appearances.
struct Paint: Equatable {
    struct Stop: Equatable {
        var rgb: UInt32
        var alpha: CGFloat = 1

        var red: CGFloat { CGFloat(rgb >> 16 & 0xff) / 255 }
        var green: CGFloat { CGFloat(rgb >> 8 & 0xff) / 255 }
        var blue: CGFloat { CGFloat(rgb & 0xff) / 255 }
        var color: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }
    }

    var dark: Stop
    var light: Stop

    init(rgb: UInt32, alpha: CGFloat = 1) {
        let stop = Stop(rgb: rgb, alpha: alpha)
        self.dark = stop
        self.light = stop
    }

    init(dark: UInt32, light: UInt32, alpha: CGFloat = 1) {
        self.dark = Stop(rgb: dark, alpha: alpha)
        self.light = Stop(rgb: light, alpha: alpha)
    }

    init(dark: Stop, light: Stop) {
        self.dark = dark
        self.light = light
    }

    func opacity(_ alpha: CGFloat) -> Paint {
        Paint(dark: Stop(rgb: dark.rgb, alpha: alpha), light: Stop(rgb: light.rgb, alpha: alpha))
    }

    func opacity(dark darkAlpha: CGFloat, light lightAlpha: CGFloat) -> Paint {
        Paint(dark: Stop(rgb: dark.rgb, alpha: darkAlpha), light: Stop(rgb: light.rgb, alpha: lightAlpha))
    }

    func resolved(dark isDark: Bool) -> Stop { isDark ? dark : light }

    var color: NSColor {
        guard dark != light else { return dark.color }
        let darkStop = dark, lightStop = light
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? darkStop.color : lightStop.color
        }
    }
}

/// Continuous-corner ("squircle") rounded rectangles and stadium capsules, using the same three-cubic-segment Apple
/// corner spline as `scripts/branding/packaging.mjs`.
enum Squircle {
    /// How far along each straight edge, in units of `radius`, a continuous corner begins.
    static let limit: CGFloat = 1.52866483

    private static func point(_ corner: Int, in rect: CGRect, radius r: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGPoint {
        switch corner {
        case 0: CGPoint(x: rect.maxX - a * r, y: rect.minY + b * r)
        case 1: CGPoint(x: rect.maxX - b * r, y: rect.maxY - a * r)
        case 2: CGPoint(x: rect.minX + a * r, y: rect.maxY - b * r)
        default: CGPoint(x: rect.minX + b * r, y: rect.minY + a * r)
        }
    }

    private static func appendCorner(_ path: NSBezierPath, _ corner: Int, in rect: CGRect, radius r: CGFloat) {
        func at(_ a: CGFloat, _ b: CGFloat) -> CGPoint { point(corner, in: rect, radius: r, a, b) }
        path.curve(to: at(0.66993427, 0.06549600), controlPoint1: at(1.08849323, 0), controlPoint2: at(0.86840689, 0))
        path.line(to: at(0.63149399, 0.07491100))
        path.curve(to: at(0.07491176, 0.63149399), controlPoint1: at(0.37282392, 0.16905899), controlPoint2: at(0.16906013, 0.37282401))
        path.curve(to: at(0, 1.52866483), controlPoint1: at(0, 0.86840701), controlPoint2: at(0, 1.08849299))
    }

    /// A continuous-corner path in `rect`, becoming a semicircular stadium capsule once `radius` reaches the half-short-side.
    static func path(_ rect: CGRect, radius: CGFloat) -> NSBezierPath {
        let short = min(rect.width, rect.height)
        guard short > 0, radius > 0 else { return NSBezierPath(rect: rect) }
        if radius >= short * 0.45 {
            let pill = short / 2
            let path = NSBezierPath(roundedRect: rect, xRadius: pill, yRadius: pill)
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            return path
        }
        let r = min(radius, short / (2 * limit))
        let path = NSBezierPath()
        path.move(to: point(3, in: rect, radius: r, 0, limit))
        for corner in 0..<4 {
            path.line(to: point(corner, in: rect, radius: r, limit, 0))
            appendCorner(path, corner, in: rect, radius: r)
        }
        path.close()
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        return path
    }

    static func capsule(_ rect: CGRect) -> NSBezierPath {
        let r = max(0, min(rect.width, rect.height) / 2)
        let path = NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r)
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        return path
    }
}

/// The soft halo around a lit desktop-overlay line (`preview` and `grab`), whose radii are in points at any scale.
struct Glow: Equatable {
    var paint: Paint
    /// Blur radii of the halo's passes, wide to tight.
    var radii: [CGFloat]

    /// How far past its line the halo shows, so a click-through outline panel leaves enough room not to clip it.
    var reach: CGFloat { radii.max() ?? 0 }

    /// Strokes `path` in `core` over the halo, once per pass.
    func light(_ path: NSBezierPath, core: Paint) {
        for radius in radii {
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowOffset = .zero
            shadow.shadowBlurRadius = radius
            shadow.shadowColor = paint.color
            shadow.set()
            core.color.setStroke()
            path.stroke()
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    /// Clips that cover the halo of a continuous-corner line drawn just inside `rect`: one band per edge, the two
    /// horizontal ones holding the full continuous corners, so a window-sized outline skips blurring its middle.
    func bands(around rect: NSRect, radius: CGFloat, width: CGFloat) -> [NSRect] {
        let cornerSpan = ceil(Squircle.limit * radius)
        let depth = max(cornerSpan, width) + reach, outer = rect.insetBy(dx: -reach, dy: -reach)
        guard rect.width > 2 * depth, rect.height > 2 * depth else { return [outer] }
        let edge = depth + reach, side = rect.height - 2 * depth
        return [NSRect(x: outer.minX, y: outer.minY, width: outer.width, height: edge),
                NSRect(x: outer.minX, y: rect.maxY - depth, width: outer.width, height: edge),
                NSRect(x: outer.minX, y: rect.minY + depth, width: edge, height: side),
                NSRect(x: rect.maxX - depth, y: rect.minY + depth, width: edge, height: side)]
    }
}

/// A hairline or state rim. Its width stays in points at any panel scale.
struct Stroke: Equatable {
    var paint: Paint
    var width: CGFloat
    var glow: Glow? = nil

    /// How far the line's halo shows past it, so a panel drawing the line at its edge can leave room.
    var reach: CGFloat { glow?.reach ?? 0 }

    /// Strokes an open path, such as a chevron or separator rule.
    func draw(_ path: NSBezierPath) {
        path.lineWidth = width
        if let glow { glow.light(path, core: paint) }
        else {
            paint.color.setStroke()
            path.stroke()
        }
    }

    /// Strokes a continuous-corner squircle just inside `rect`, so adjacent tiles and cells stay crisp and separated.
    func draw(inside rect: NSRect, radius: CGFloat) {
        guard rect.width > width, rect.height > width else { return }
        let inset = width / 2, corner = max(0, radius - inset)
        let path = Squircle.path(rect.insetBy(dx: inset, dy: inset), radius: corner)
        path.lineWidth = width
        guard let glow else {
            paint.color.setStroke()
            path.stroke()
            return
        }
        for band in glow.bands(around: rect, radius: radius, width: width) {
            NSGraphicsContext.saveGraphicsState()
            band.clip()
            glow.light(path, core: paint)
            NSGraphicsContext.restoreGraphicsState()
        }
    }
}

/// Shared Liquid Glass visual tokens for minitile's panels: adaptive macOS glass platters (`NSGlassEffectView`),
/// concentric continuous-corner squircles, semantic light/dark contrast, and the brand's cyan (`#53e9ff`) and cool
/// steel-slate (`#7d9cc9` / `#8e9cb4`) accents for highlights and notes.
enum PanelStyle {
    static let void = Paint(rgb: 0x05070c)
    static let wire = Paint(dark: 0x7d9cc9, light: 0x4d688f)
    static let ink = Paint(dark: 0xe8f0fc, light: 0x121926)
    static let dim = Paint(dark: 0x8e9cb4, light: 0x4a5b75)

    /// Brand cyan (`#53e9ff` in dark appearance, deepened in light appearance for contrast over frosted light glass).
    static let neon = Paint(dark: 0x53e9ff, light: 0x00749c)
    static let neonCore = Paint(dark: 0x53e9ff, light: 0x005d7e)

    /// Whisper-subtle cool architectural tint blended into `NSGlassEffectView`.
    static let glassTint = wire.opacity(dark: 0.06, light: 0.04)
    /// Top inner catchlight on layered glass tiles and keycaps.
    static let specular = Paint(rgb: 0xffffff).opacity(dark: 0.16, light: 0.68)
    static let rule = Stroke(paint: wire.opacity(dark: 0.24, light: 0.20), width: 0.5)

    static let radius: CGFloat = 24
    /// Room kept between a panel and the edges of its display's usable area; a larger panel is scaled down to fit.
    static let inset: CGFloat = 16

    /// Concentric inner corner radii at a panel scale of 1 (14 pt page card and 9 pt tile at scale 2).
    static let pageRadius: CGFloat = 7
    static let tileRadius: CGFloat = 4.5

    /// Layered glass page cards: resting `shownPage` gets a crisp unfilled cyan rim, while active `highlight` targets
    /// get both a cyan glass tint fill and a brighter focal rim.
    static let page = Stroke(paint: wire.opacity(dark: 0.40, light: 0.32), width: 0.8)
    static let emptyPage = Stroke(paint: wire.opacity(dark: 0.20, light: 0.16), width: 0.8)
    static let pageFill = Paint(dark: 0x080e1a, light: 0xffffff).opacity(dark: 0.26, light: 0.38)
    static let emptyPageFill = Paint(dark: 0x080e1a, light: 0xffffff).opacity(dark: 0.10, light: 0.18)
    static let shownPage = Stroke(paint: neon.opacity(dark: 0.72, light: 0.68), width: 1.15)
    static let shownPageFill = neon.opacity(dark: 0.05, light: 0.05)

    static let tile = Stroke(paint: wire.opacity(dark: 0.46, light: 0.36), width: 0.75)
    static let tileFill = Paint(dark: 0x8fb0dc, light: 0xffffff).opacity(dark: 0.12, light: 0.56)
    /// The focused tile in the indicator, the selection in the switcher and the hovered target in the drop picker.
    static let highlight = Stroke(paint: neonCore, width: 1.5)
    static let highlightFill = neon.opacity(dark: 0.24, light: 0.16)

    /// Frosted capsules for badges, floating trays, reserved-slot pills, and the switcher's Dock shelf.
    static let plate = Stroke(paint: wire.opacity(dark: 0.42, light: 0.32), width: 0.75)
    static let plateFill = Paint(dark: 0x0c1322, light: 0xf4f8fc).opacity(dark: 0.74, light: 0.84)
    static let shelfFill = Paint(dark: 0x0c1322, light: 0xffffff).opacity(dark: 0.32, light: 0.48)

    /// Monitor markers on multi-display edges: unlit slate wire unless hovered as a switcher drop target.
    static let marker = Stroke(paint: wire.opacity(dark: 0.72, light: 0.68), width: 1)

    static let iconOpacity: CGFloat = 0.78
    static let reservedOpacity: CGFloat = 0.42

    /// Desktop-overlay outlines (`DropPreviewView` and `GrabPanel`) sit directly over arbitrary light or dark windows
    /// rather than inside a glass platter, so they pair a luminous cyan core with a saturated cyan halo and dark keyline.
    static let glow = Glow(paint: Paint(rgb: 0x00b8e6, alpha: 0.78), radii: [5, 1.5])
    static let preview = Stroke(paint: Paint(rgb: 0xdcfbff), width: 1.5, glow: glow)
    static let previewFill = Paint(rgb: 0x53e9ff, alpha: 0.10)
    static let keyline = Stroke(paint: void.opacity(0.48), width: 1)
    static let grab = Stroke(paint: Paint(rgb: 0xdcfbff), width: 2, glow: glow)

    /// Labels (indices, counts, positions, chords) are monospaced; other text keeps proportional letters with tabular
    /// digits.
    static func font(size: CGFloat, weight: NSFont.Weight = .regular, monospaced: Bool = false) -> NSFont {
        monospaced ? .monospacedSystemFont(ofSize: size, weight: weight) : .monospacedDigitSystemFont(ofSize: size, weight: weight)
    }

    static func keycapSize(_ name: String, scale: CGFloat = 1) -> CGSize {
        let text = (name as NSString).size(withAttributes: [.font: font(size: 11 * scale, monospaced: true)])
        return CGSize(width: max(26 * scale, ceil(text.width) + 14 * scale), height: 26 * scale)
    }

    /// A flat, translucent Liquid Glass keycap with a continuous-squircle border and subtle top specular catchlight.
    static func keycap(_ name: String, at origin: CGPoint, scale: CGFloat = 1) {
        let rect = CGRect(origin: origin, size: keycapSize(name, scale: scale)), radius = 6 * scale
        let path = Squircle.path(rect, radius: radius)
        tileFill.color.setFill()
        path.fill()
        if rect.width > 6, rect.height > 6 {
            NSGraphicsContext.saveGraphicsState()
            NSRect(x: rect.minX + radius * 0.45, y: rect.minY, width: max(0, rect.width - radius * 0.9), height: 2 * scale).clip()
            Stroke(paint: specular, width: 0.8 * scale).draw(inside: rect.insetBy(dx: 0.5, dy: 0.5), radius: max(1, radius - 0.5))
            NSGraphicsContext.restoreGraphicsState()
        }
        plate.draw(inside: rect, radius: radius)
        let text = NSAttributedString(string: name, attributes: [
            .font: font(size: 10.5 * scale, weight: .medium, monospaced: true), .foregroundColor: ink.color,
        ])
        text.draw(at: CGPoint(x: rect.midX - text.size().width / 2, y: rect.midY - text.size().height / 2))
    }

    /// The flat rounded mark (BRAND.md) in `rect` of a flipped view, on its 40-unit grid: continuous-squircle wire
    /// frame and lower tiles with the wide top bar lit in cyan.
    static func mark(in rect: CGRect) {
        let unit = rect.width / 40
        func tile(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, radius: CGFloat = 1.6) -> NSBezierPath {
            Squircle.path(CGRect(x: rect.minX + x * unit, y: rect.minY + y * unit, width: width * unit, height: height * unit),
                          radius: radius * unit)
        }
        let outline = Stroke(paint: wire.opacity(dark: 0.65, light: 0.62), width: max(0.75, 1.5 * unit))
        for path in [tile(3, 3, 34, 34, radius: 7), tile(9, 22, 9, 9), tile(22, 22, 9, 9)] { outline.draw(path) }
        let bar = Paint(dark: 0x53e9ff, light: 0x0096c7)
        NSGraphicsContext.saveGraphicsState()
        let halo = NSShadow()
        halo.shadowOffset = .zero
        halo.shadowBlurRadius = 1.8 * unit
        halo.shadowColor = bar.opacity(dark: 0.65, light: 0.35).color
        halo.set()
        bar.color.setFill()
        tile(9, 9, 22, 9).fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// Native macOS Liquid Glass backdrop (`NSGlassEffectView`), adapting automatically to the system Light/Dark appearance.
@MainActor
final class PanelBackdrop: NSGlassEffectView {
    let content: NSView

    init(content: NSView, radius: CGFloat = PanelStyle.radius) {
        self.content = content
        super.init(frame: NSRect(origin: .zero, size: content.frame.size))
        style = .regular
        cornerRadius = radius
        tintColor = PanelStyle.glassTint.color
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        contentView = content
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        if content.frame != bounds { content.frame = bounds }
    }
}

extension NSWindow {
    /// Embeds `view` inside a native Liquid Glass platter (`PanelBackdrop`) following the system appearance.
    func setStyledContent(_ view: NSView, radius: CGFloat = PanelStyle.radius) {
        appearance = nil
        contentView = PanelBackdrop(content: view, radius: radius)
    }

    /// The view a styled panel draws inside its Liquid Glass platter.
    var styledContent: NSView? { (contentView as? PanelBackdrop)?.content }
}

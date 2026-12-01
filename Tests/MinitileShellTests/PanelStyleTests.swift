import AppKit
import MinitileCore
import Testing
@testable import minitile

private func relativeLuminance(_ stop: Paint.Stop) -> CGFloat {
    func linear(_ c: CGFloat) -> CGFloat { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    return 0.2126 * linear(stop.red) + 0.7152 * linear(stop.green) + 0.0722 * linear(stop.blue)
}

private func contrast(_ a: Paint.Stop, _ b: Paint.Stop) -> CGFloat {
    let l1 = relativeLuminance(a), l2 = relativeLuminance(b)
    return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
}

@Test func paletteAdaptsBrandCyanAndSlateAcrossAppearances() throws {
    #expect(PanelStyle.void == Paint(rgb: 0x05070c))
    #expect(PanelStyle.wire == Paint(dark: 0x7d9cc9, light: 0x4d688f))
    #expect(PanelStyle.ink == Paint(dark: 0xe8f0fc, light: 0x121926))
    #expect(PanelStyle.dim == Paint(dark: 0x8e9cb4, light: 0x4a5b75))
    #expect(PanelStyle.neon == Paint(dark: 0x53e9ff, light: 0x00749c))
    #expect(PanelStyle.neonCore == Paint(dark: 0x53e9ff, light: 0x005d7e))

    let darkGlass = Paint.Stop(rgb: 0x101622), lightGlass = Paint.Stop(rgb: 0xf4f7fb)
    #expect(contrast(PanelStyle.ink.dark, darkGlass) > 12 && contrast(PanelStyle.ink.light, lightGlass) > 12)
    #expect(contrast(PanelStyle.dim.dark, darkGlass) > 5.5 && contrast(PanelStyle.dim.light, lightGlass) > 5.5)
    #expect(contrast(PanelStyle.neon.dark, darkGlass) > 10 && contrast(PanelStyle.neon.light, lightGlass) > 4.5)

    let tinted = PanelStyle.neon.opacity(dark: 0.24, light: 0.16)
    for (appearanceName, expected) in [(NSAppearance.Name.darkAqua, tinted.dark), (.aqua, tinted.light)] {
        let appearance = try #require(NSAppearance(named: appearanceName))
        var resolved: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            resolved = tinted.color.usingColorSpace(.sRGB)
        }
        let srgb = try #require(resolved)
        let components = [srgb.redComponent, srgb.greenComponent, srgb.blueComponent, srgb.alphaComponent]
        let target = [expected.red, expected.green, expected.blue, expected.alpha]
        #expect(zip(components, target).allSatisfy { abs($0 - $1) < 1e-5 })
    }
}

@Test @MainActor func styledPanelsUseNativeLiquidGlassAndFollowSystemAppearance() throws {
    let panel = GridPanel(contentRect: NSRect(x: 0, y: 0, width: 240, height: 120),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let content = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 120))
    panel.setStyledContent(content, radius: 22)
    #expect(panel.appearance == nil)
    #expect(panel.styledContent === content)
    let backdrop = try #require(panel.contentView as? PanelBackdrop)
    #expect(backdrop.style == .regular && backdrop.cornerRadius == 22 && backdrop.contentView === content)
    panel.setFrame(NSRect(x: 0, y: 0, width: 320, height: 180), display: false)
    backdrop.layoutSubtreeIfNeeded()
    #expect(content.frame.size == NSSize(width: 320, height: 180))
}

@Test @MainActor func stateSeparatesShownPageRimFromTintedFocalTargetAndLitDesktopOutlines() {
    #expect(PanelStyle.radius == 24 && PanelStyle.pageRadius == 7 && PanelStyle.tileRadius == 4.5)
    #expect(PanelStyle.iconOpacity == 0.78 && PanelStyle.reservedOpacity < PanelStyle.iconOpacity)
    #expect(PanelStyle.shownPage.width == 1.15 && PanelStyle.shownPage.glow == nil)
    #expect(PanelStyle.highlight == Stroke(paint: PanelStyle.neonCore, width: 1.5) && PanelStyle.highlight.glow == nil)
    #expect(PanelStyle.highlightFill.dark.alpha > PanelStyle.shownPageFill.dark.alpha * 3)
    #expect(PanelStyle.highlightFill.light.alpha > PanelStyle.shownPageFill.light.alpha * 3)

    let desktopGlow = Glow(paint: Paint(rgb: 0x00b8e6, alpha: 0.78), radii: [5, 1.5])
    #expect(PanelStyle.glow == desktopGlow && desktopGlow.reach == 5)
    #expect(PanelStyle.preview == Stroke(paint: Paint(rgb: 0xdcfbff), width: 1.5, glow: desktopGlow))
    #expect(PanelStyle.grab == Stroke(paint: Paint(rgb: 0xdcfbff), width: 2, glow: desktopGlow))
    for stroke in [PanelStyle.rule, PanelStyle.page, PanelStyle.emptyPage, PanelStyle.shownPage, PanelStyle.tile,
                   PanelStyle.highlight, PanelStyle.plate, PanelStyle.keyline, PanelStyle.marker] {
        #expect(stroke.glow == nil && stroke.reach == 0)
    }
    let target = NSRect(x: 100, y: 200, width: 640, height: 480)
    #expect(DropPreviewView.frame(around: target) == target.insetBy(dx: -5, dy: -5))
}

/// Draws into a transparent bitmap at twice the point size, as on a Retina display.
@MainActor private func render(_ size: NSSize, _ draw: () -> Void) throws -> NSBitmapImageRep {
    let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    rep.size = size
    let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    draw()
    context.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

@Test @MainActor func aLitSquircleGlowsWithinItsReachAndIsLitInBandsExactlyAsWhole() throws {
    let size = NSSize(width: 220, height: 150), rect = NSRect(x: 20, y: 20, width: 180, height: 110), radius: CGFloat = 12
    let stroke = PanelStyle.grab, glow = try #require(stroke.glow)
    #expect(glow.bands(around: rect, radius: radius, width: stroke.width).count == 4)
    #expect(glow.bands(around: NSRect(x: 0, y: 0, width: 40, height: 30), radius: radius, width: stroke.width).count == 1)
    let banded = try render(size) { stroke.draw(inside: rect, radius: radius) }
    let whole = try render(size) {
        let inset = stroke.width / 2
        let path = Squircle.path(rect.insetBy(dx: inset, dy: inset), radius: radius - inset)
        path.lineWidth = stroke.width
        glow.light(path, core: stroke.paint)
    }
    let bytes = banded.bytesPerRow * banded.pixelsHigh
    let pixels = try [banded, whole].map { rep in
        let data = try #require(rep.bitmapData)
        return Array(UnsafeBufferPointer(start: data, count: bytes))
    }
    #expect(pixels[0] == pixels[1])
    func alpha(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
        banded.colorAt(x: Int(x * 2), y: Int((size.height - y) * 2))?.alphaComponent ?? -1
    }
    // The core is opaque, the halo shows on both sides of it, at the continuous corners too, and fades out by its reach.
    #expect(alpha(rect.midX, rect.maxY - 1) == 1)
    #expect(alpha(rect.midX, rect.maxY + 1.5) > 0.1 && alpha(rect.midX, rect.maxY - stroke.width - 1) > 0.1)
    #expect(alpha(rect.minX + 3, rect.minY + 3) > 0.05)
    #expect(alpha(rect.midX, rect.maxY + stroke.reach + 1) == 0 && alpha(rect.minX - stroke.reach - 1, rect.midY) == 0)
    #expect(alpha(rect.midX, rect.midY) == 0)
}

@Test(arguments: [1, 2])
@MainActor func offscreenViewsRenderCyanHighlightsInLightAndDarkAppearances(scale: Int) throws {
    func rendered(_ view: NSView, appearance: NSAppearance.Name? = nil, name: String) throws -> NSBitmapImageRep {
        view.appearance = appearance.flatMap(NSAppearance.init(named:))
        let size = view.bounds.size
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(ceil(size.width)) * scale,
                                                   pixelsHigh: Int(ceil(size.height)) * scale, bitsPerSample: 8,
                                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try saveRender(bitmap, name: "\(name)-\(scale)x")
        return bitmap
    }
    func colors(_ bitmap: NSBitmapImageRep, in rect: CGRect) -> [NSColor] {
        let scale = CGFloat(scale)
        var colors: [NSColor] = []
        for y in Int(rect.minY * scale)..<Int(rect.maxY * scale) {
            for x in Int(rect.minX * scale)..<Int(rect.maxX * scale) {
                if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) { colors.append(color) }
            }
        }
        return colors
    }

    let preview = DropPreviewView(frame: NSRect(x: 0, y: 0, width: 280, height: 190))
    let grab = GrabOutlineView(frame: NSRect(x: 0, y: 0, width: 280, height: 190))
    let core = Paint.Stop(rgb: 0xdcfbff)
    for (view, name) in [(preview, "drop-preview"), (grab, "grab-outline")] as [(NSView, String)] {
        let bitmap = try rendered(view, name: name)
        let edgeColors = colors(bitmap, in: NSRect(x: 120, y: 3, width: 40, height: 10))
        #expect(edgeColors.contains {
            $0.alphaComponent > 0.95 && abs($0.redComponent - core.red) < 0.03
                && abs($0.greenComponent - core.green) < 0.03 && abs($0.blueComponent - core.blue) < 0.03
        }, "\(name) has an opaque pale-cyan core at \(scale)x")
        let haloColors = colors(bitmap, in: NSRect(x: 1, y: 80, width: 4, height: 30))
        #expect(haloColors.contains {
            $0.alphaComponent > 0.05 && $0.alphaComponent < 0.75
                && $0.blueComponent > $0.redComponent + 0.4 && $0.greenComponent > $0.redComponent + 0.3
        }, "\(name) has a saturated cyan halo at \(scale)x")
    }

    for (mode, suffix) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
        let notice = DesktopNoticeView(layout: DesktopNoticeLayout(name: "Studio Display"))
        let noticeRep = try rendered(notice, appearance: mode, name: "desktop-notice-\(suffix)")
        let secondDesktop = notice.layout.desktops[1]
        let noticeColors = colors(noticeRep, in: secondDesktop)
        #expect(noticeColors.contains {
            $0.alphaComponent > 0.8 && $0.blueComponent > $0.redComponent + 0.3 && $0.greenComponent > $0.redComponent + 0.2
        }, "Desktop 2 highlights in cyan in \(suffix) mode at \(scale)x")
        #expect(!noticeColors.contains { $0.alphaComponent > 0.2 && $0.redComponent > $0.blueComponent + 0.15 },
                "No pink tint remains in \(suffix) mode")

        let area = Rect(x: 0, y: 33, width: 1512, height: 945)
        let frames = Layout.frames(frame: area, count: 2)
        let page1 = GridMiniature(slots: [
            .init(window: 1, pid: 1, frame: frames[0], focused: true),
            .init(window: 2, pid: 2, frame: frames[1]),
        ], floaters: [.init(window: 3, pid: 3)])
        let indicator = GridIndicatorView(content: GridIndicatorContent(
            displayName: "Built-in Retina Display", active: true, workspace: 1, page: 1, area: area,
            pages: [[page1, GridMiniature()], [GridMiniature(slots: [.init(window: 4, pid: 4, frame: area)])]],
            warning: nil, markers: [MonitorMarker(side: .up, name: "Studio Display")]
        ))
        indicator.icons = [
            1: NSWorkspace.shared.icon(forFile: "/System/Applications/Utilities/Terminal.app"),
            2: NSWorkspace.shared.icon(forFile: "/System/Applications/Notes.app"),
            4: NSWorkspace.shared.icon(forFile: "/System/Applications/Mail.app"),
        ]
        _ = try rendered(indicator, appearance: mode, name: "indicator-\(suffix)")
    }
}

@Test func labelsUseTheMonospacedSystemFont() {
    #expect(PanelStyle.font(size: 20, monospaced: true).fontDescriptor.symbolicTraits.contains(.monoSpace))
    #expect(!PanelStyle.font(size: 20).fontDescriptor.symbolicTraits.contains(.monoSpace))
    #expect(PanelStyle.font(size: 20, weight: .semibold).pointSize == 20)
}

@Test func panelsAreAtScaleTwo() {
    let indicator = GridMetrics(cellArea: 64 * 40, spacing: 6, labelGap: 2, minWidth: 220, icon: 10...14, reservedIcon: 10, trayIcon: nil)
    let switcher = GridMetrics(cellArea: 128 * 80, spacing: 12, labelGap: 12, minWidth: 300, icon: 16...32, reservedIcon: 14, trayIcon: 16,
                               shelfIcon: 20)
    #expect(indicator.scaled(2) == .indicator)
    #expect(switcher.scaled(2) == .switcher)
    #expect(GridMetrics.picker.scale == 2 && GridMetrics.picker.cellArea == 256 * 160)
    #expect(GridMetrics.switcher.cellArea == 4 * GridMetrics.indicator.cellArea)
    let area = Rect(x: 0, y: 33, width: 1512, height: 945)
    #expect(GridIndicatorGeometry.cellSize(area: area, metrics: .indicator) == CGSize(width: 128, height: 80))
    #expect(GridIndicatorGeometry.cellSize(area: area, metrics: .switcher) == CGSize(width: 256, height: 160))
    #expect(GridIndicatorGeometry.cellSize(area: area, metrics: .picker) == CGSize(width: 256, height: 160))
    // Scaling down keeps icons on whole points and the cell area in proportion.
    let half = GridMetrics.switcher.scaled(0.47)
    #expect(half.scale == 2 * 0.47 && half.spacing == 24 * 0.47 && half.cellArea == 256 * 160 * 0.47 * 0.47)
    #expect(half.icon == 15...30 && half.reservedIcon == 13 && half.trayIcon == 15)
}

@Test func panelsScaleDownUniformlyToFitTheUsableArea() {
    let laptop = Rect(x: 0, y: 33, width: 1512, height: 945)
    let room = CGSize(width: laptop.width - 2 * PanelStyle.inset, height: laptop.height - 2 * PanelStyle.inset)
    // The indicator's 4 by 5 grid fits a laptop at full size.
    #expect(GridIndicatorGeometry(area: laptop, rows: 4, columns: 5, cropped: true, metrics: .indicator).metrics == .indicator)
    // The switcher's does not, so it shrinks just enough, keeping its cells in the display's proportions.
    let switcher = GridIndicatorGeometry(area: laptop, rows: 4, columns: 5, cropped: true, metrics: .switcher)
    #expect(switcher.metrics.scale < 2 && switcher.metrics.scale > 1.9)
    #expect(switcher.size.width <= room.width && switcher.size.height <= room.height)
    #expect(switcher.size.height > room.height - 4)
    #expect(abs(switcher.cell.width / switcher.cell.height - 1.6) < 0.02)
    // A smaller grid on the same display keeps its full size.
    #expect(GridIndicatorGeometry(area: laptop, rows: 2, columns: 3, cropped: false, metrics: .switcher).metrics == .switcher)
    for area in [Rect(x: 0, y: 0, width: 800, height: 500), Rect(x: 0, y: 0, width: 500, height: 900),
                 Rect(x: 0, y: 0, width: 3440, height: 400)] {
        let room = CGSize(width: area.width - 2 * PanelStyle.inset, height: area.height - 2 * PanelStyle.inset)
        for metrics in [GridMetrics.indicator, .switcher] {
            let geometry = GridIndicatorGeometry(area: area, rows: 4, columns: 5, cropped: true, metrics: metrics)
            #expect(geometry.metrics.scale < metrics.scale)
            #expect(geometry.size.width <= room.width && geometry.size.height <= room.height, "\(area) \(geometry.size)")
        }
    }
    // Without a usable area to measure, nothing is scaled.
    #expect(GridIndicatorGeometry(area: Rect(x: 0, y: 0, width: 0, height: 0), rows: 4, columns: 5, cropped: true,
                                  metrics: .switcher).metrics == .switcher)
    #expect(GridMetrics.switcher.fitted(to: CGSize(width: 10_000, height: 10_000)) { _ in CGSize(width: 100, height: 100) } == .switcher)
}

@Test func indicatorContentFitsItsDisplay() {
    let pages = Array(repeating: Array(repeating: GridMiniature(), count: 6), count: 5)
    var content = GridIndicatorContent(displayName: "Laptop", active: true, workspace: 3, page: 3,
                                       area: Rect(x: 0, y: 33, width: 1512, height: 945), pages: pages, warning: nil)
    #expect(GridIndicatorGeometry(content: content).metrics == .indicator)
    content.area = Rect(x: 0, y: 0, width: 640, height: 400)
    let small = GridIndicatorGeometry(content: content)
    #expect(small.metrics.scale < 1.4)
    #expect(small.size.width <= 640 - 2 * PanelStyle.inset && small.size.height <= 400 - 2 * PanelStyle.inset)
}

import AppKit
import MinitileCore

/// Shows a brief notice when secure input stays enabled past `delay`, so brief password fields stay quiet while a stuck
/// holder (such as 1Password) is surfaced immediately. Hides as soon as secure input clears or `duration` elapses, and
/// shows again only on a new episode.
struct SecureInputNoticeTiming: Equatable {
    static let delay: TimeInterval = 2
    static let duration: TimeInterval = 8
    private(set) var activeSince: TimeInterval?
    private(set) var visibleUntil: TimeInterval?
    private(set) var shownForEpisode = false

    mutating func update(enabled: Bool, now: TimeInterval) {
        guard enabled else {
            activeSince = nil
            visibleUntil = nil
            shownForEpisode = false
            return
        }
        let since = activeSince ?? now
        activeSince = since
        if !shownForEpisode, now - since >= Self.delay {
            shownForEpisode = true
            visibleUntil = now + Self.duration
        }
    }

    func visible(now: TimeInterval) -> Bool {
        activeSince != nil && visibleUntil.map { now < $0 } == true
    }

    /// Next uptime at which visibility changes (either `delay` to appear or `duration` to hide).
    func nextChange(now: TimeInterval) -> TimeInterval? {
        guard let since = activeSince else { return nil }
        if !shownForEpisode { return max(now, since + Self.delay) }
        if let until = visibleUntil, now < until { return until }
        return nil
    }
}

struct SecureInputNoticeLayout: Equatable {
    static let width: CGFloat = 380
    static let margin: CGFloat = 16
    static let titleSize: CGFloat = 12.5
    static let bodySize: CGFloat = 11.5
    static let title = "Shortcuts paused by Secure Input"
    static let body = "macOS is hiding keys from minitile while a password prompt is active. Finish the prompt, or quit an app that left secure input on."

    var bodyHeight: CGFloat

    init() {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        let text = NSAttributedString(string: Self.body,
                                      attributes: [.font: PanelStyle.font(size: Self.bodySize), .paragraphStyle: paragraph])
        bodyHeight = text.boundingRect(with: NSSize(width: Self.width - 2 * Self.margin, height: .greatestFiniteMagnitude),
                                       options: [.usesLineFragmentOrigin, .usesFontLeading]).height.rounded(.up)
    }

    var titleRect: CGRect { CGRect(x: Self.margin, y: Self.margin, width: Self.width - 2 * Self.margin, height: 17) }
    var bodyRect: CGRect { CGRect(x: Self.margin, y: titleRect.maxY + 4, width: Self.width - 2 * Self.margin, height: bodyHeight) }
    var size: CGSize { CGSize(width: Self.width, height: bodyRect.maxY + Self.margin) }
}

/// Click-through top-center Liquid Glass notice shown when secure input stays enabled past its grace delay.
@MainActor
final class SecureInputNotice {
    static let level = NSWindow.Level.floating
    private var timing = SecureInputNoticeTiming()
    private var panel: NSPanel?
    private var transitionWork: DispatchWorkItem?
    private var lastEnabled = false
    private var lastDisplay: DisplayID?
    var isStillEnabled: () -> Bool = { true }

    var visible: Bool { panel?.isVisible == true }

    func update(enabled: Bool, display: DisplayID?) {
        lastEnabled = enabled
        lastDisplay = display
        let now = ProcessInfo.processInfo.systemUptime
        timing.update(enabled: enabled, now: now)
        if timing.visible(now: now), let screen = Self.screen(for: display) {
            show(on: screen)
        } else {
            panel?.orderOut(nil)
        }
        transitionWork?.cancel()
        transitionWork = nil
        guard let next = timing.nextChange(now: now) else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.update(enabled: self.lastEnabled && self.isStillEnabled(), display: self.lastDisplay)
            }
        }
        transitionWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, next - now), execute: work)
    }

    func stop() {
        transitionWork?.cancel()
        transitionWork = nil
        timing = SecureInputNoticeTiming()
        panel?.close()
        panel = nil
    }

    private static func screen(for id: DisplayID?) -> NSScreen? {
        id.flatMap { NSScreen.screen(for: $0) } ?? NSScreen.main ?? NSScreen.screens.first
    }

    private func show(on screen: NSScreen) {
        let layout = SecureInputNoticeLayout()
        let panel = self.panel ?? makePanel(layout)
        self.panel = panel
        let area = screen.visibleFrame
        let size = CGSize(width: min(layout.size.width, area.width - 2 * PanelStyle.inset),
                          height: min(layout.size.height, area.height - 2 * PanelStyle.inset))
        let frame = NSRect(x: (area.midX - size.width / 2).rounded(),
                           y: (area.maxY - size.height - PanelStyle.inset).rounded(),
                           width: size.width, height: size.height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func makePanel(_ layout: SecureInputNoticeLayout) -> NSPanel {
        let panel = GridPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.animationBehavior = .none
        panel.level = Self.level
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.setStyledContent(SecureInputNoticeView(layout: layout))
        return panel
    }
}

@MainActor
final class SecureInputNoticeView: NSView {
    let layout: SecureInputNoticeLayout

    init(layout: SecureInputNoticeLayout) {
        self.layout = layout
        super.init(frame: NSRect(origin: .zero, size: layout.size))
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("\(SecureInputNoticeLayout.title). \(SecureInputNoticeLayout.body)")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        GridPainter.text(SecureInputNoticeLayout.title, rect: layout.titleRect, size: SecureInputNoticeLayout.titleSize,
                         weight: .semibold, color: PanelStyle.neonCore)
        GridPainter.text(SecureInputNoticeLayout.body, rect: layout.bodyRect, size: SecureInputNoticeLayout.bodySize,
                         color: PanelStyle.dim, wrap: true)
    }
}

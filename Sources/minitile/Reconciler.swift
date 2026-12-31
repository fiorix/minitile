import AppKit
import CSkyLight
import MinitileCore

struct SpaceMove: Equatable {
    var windows: [WindowID]
    var space: UInt64
}

enum ReconcilePlan {
    static func acceptsMove(suppressed: Bool, mouseDown: Bool, actual: Rect?, lastWrite: Rect?) -> Bool {
        guard suppressed else { return true }
        guard mouseDown, let actual, let lastWrite else { return false }
        return !Geometry.near(actual, lastWrite, tolerance: 20)
    }

    /// Return every show before any hide, including when pages change on several displays.
    static func moves(scene: Scene, displays: [DisplayInfo], known: Set<WindowID>, spaces: [WindowID: UInt64]) -> [SpaceMove] {
        var shown: [SpaceMove] = [], hidden: [SpaceMove] = []
        for display in displays.sorted(by: { $0.id < $1.id }) where display.unmanagedReason == nil {
            guard let desired = scene.displays[display.id], let visible = display.visibleSpace, let stash = display.stashSpace else { continue }
            let show = desired.visible.filter { known.contains($0) && spaces[$0] != visible }
            let hide = desired.stashed.filter { known.contains($0) && spaces[$0] != stash }
            if !show.isEmpty { shown.append(SpaceMove(windows: show, space: visible)) }
            if !hide.isEmpty { hidden.append(SpaceMove(windows: hide, space: stash)) }
        }
        return shown + hidden
    }
}

/// Right after a command changes a display's shown page, crosses displays, or hides the focused window, the formerly
/// frontmost app can still report the hidden window (or another visible window on another display when the command left
/// the active display unfocused) as focused. Following that report would undo the navigation or teleport `activeDisplay`.
struct ViewChangeEcho: Equatable {
    static let interval: TimeInterval = 1.2
    private(set) var until: TimeInterval = 0
    /// The display left without focus by a command (an empty page or crossing onto one), guarded against automatic
    /// cross-display focus transfers from macOS until a real pointer click, genuine external activation, or new focus.
    private(set) var unfocusedDisplay: DisplayID?

    init(until: TimeInterval = 0, unfocusedDisplay: DisplayID? = nil) {
        self.until = until
        self.unfocusedDisplay = unfocusedDisplay
    }

    static func arms(changedView: Bool, crossed: Bool = false, oldFocus: WindowID?, after: SavedState) -> Bool {
        changedView || crossed || oldFocus.map { after.pageShown(holding: $0) == false } == true
    }

    mutating func arm(changedView: Bool, crossed: Bool = false, oldFocus: WindowID?, after: SavedState, now: TimeInterval) {
        guard Self.arms(changedView: changedView, crossed: crossed, oldFocus: oldFocus, after: after) else { return }
        until = max(until, now + Self.interval)
        unfocusedDisplay = after.focus == nil ? after.activeDisplay : nil
    }

    mutating func extend(focus: WindowID?, activeDisplay: DisplayID?, now: TimeInterval) {
        guard now < until else { return }
        until = max(until, now + Self.interval)
        unfocusedDisplay = focus == nil ? activeDisplay : nil
    }

    /// A real pointer click or genuine external activation lets the user focus another display immediately.
    mutating func clearUnfocusedDisplay() {
        unfocusedDisplay = nil
    }

    mutating func reset() {
        until = 0
        unfocusedDisplay = nil
    }

    func ignores(_ id: WindowID?, state: SavedState, now: TimeInterval) -> Bool {
        guard let id else { return false }
        if now < until, state.pageShown(holding: id) == false { return true }
        if let display = unfocusedDisplay, state.focus == nil, state.activeDisplay == display,
           let windowDisplay = state.windows[id]?.display, windowDisplay != display {
            return true
        }
        return false
    }
}

/// Guards focus execution against WindowServer's asynchronous Space moves: raising or focusing a window while it still
/// stands on a stash Space (or while its display is showing a stash or transitioning off a fullscreen Space) causes
/// WindowServer to schedule a Dock desktop switch back to the stash.
enum FocusReadiness {
    enum State: Equatable {
        case ready
        case wait
        case abort
    }

    static let pollInterval: TimeInterval = 0.005
    static let timeout: TimeInterval = 0.15

    static func check(id: WindowID, fullscreen: Bool, scene: Scene, displays: [DisplayInfo],
                      windowSpaces: [UInt64], currentSpace: (DisplayID) -> UInt64,
                      isFullscreenSpace: (UInt64) -> Bool = { _ in false }) -> State {
        if fullscreen {
            return displays.contains(where: {
                $0.unmanagedReason == nil && $0.stashSpace != nil && currentSpace($0.id) == $0.stashSpace
            }) ? .wait : .ready
        }
        guard let (displayID, _) = scene.displays.first(where: { $0.value.visible.contains(id) }),
              let display = displays.first(where: { $0.id == displayID }),
              display.unmanagedReason == nil,
              let visible = display.visibleSpace else {
            return .abort
        }
        let current = currentSpace(displayID)
        if let stash = display.stashSpace, current == stash { return .wait }
        if isFullscreenSpace(current) { return .wait }
        if !windowSpaces.isEmpty, !windowSpaces.contains(visible) { return .wait }
        return .ready
    }
}

/// Right after bouncing a display off its stash Space, macOS can still deliver activation notifications for an app whose
/// windows live only on the stash. Ignore those so a stash bounce never hijacks the user's current page.
enum StashBounce {
    static func ignoresActivation(pid: Int32, state: SavedState, now: TimeInterval, until: TimeInterval) -> Bool {
        guard now < until else { return false }
        return !state.hasShownWindow(pid: pid)
    }
}

/// Some windows cannot become key, such as a small untitled window an app keeps open, and their app keeps the key
/// window it had, often on the page minitile just hid. The reread after minitile focuses such a window names that
/// window; following it would undo the navigation, so minitile keeps the page and focuses another window on it.
enum RefusedFocus {
    static func refused(_ target: WindowID, reported: WindowID?, state: SavedState) -> Bool {
        guard let reported, reported != target, state.focus == target else { return false }
        return state.pageShown(holding: target) == true && state.pageShown(holding: reported) == false
    }
}

extension SavedState {
    /// Whether the page holding `id` is its display's shown page; nil when no page holds it.
    func pageShown(holding id: WindowID) -> Bool? {
        for display in displays {
            for workspace in display.workspaces {
                for page in workspace.pages where page.windows.contains(id) {
                    return display.currentWorkspace == workspace.id && workspace.currentPage == page.id
                }
            }
        }
        return nil
    }

    /// Whether `pid` has a non-hidden, non-minimized, non-ordered-out window on any managed display's shown page.
    func hasShownWindow(pid: Int32) -> Bool {
        for display in displays where display.info.unmanagedReason == nil {
            guard let workspace = display.workspaces.first(where: { $0.id == display.currentWorkspace }),
                  let page = workspace.pages.first(where: { $0.id == workspace.currentPage }) else { continue }
            if page.windows.contains(where: { id in
                guard let window = windows[id] else { return false }
                return window.info.pid == pid && !window.hidden && !window.info.minimized && !window.info.orderedOut
            }) { return true }
        }
        return false
    }
}

enum ActivationFocus {
    static let readDelay: TimeInterval = 0.15

    /// A recorded focus owned by another app is stale once `pid` is activated.
    static func clears(owner: Int32?, activated pid: Int32) -> Bool { owner.map { $0 != pid } ?? false }
}

/// macOS picks the focus after a window closes, and minitile follows it, but macOS can also leave no window focused.
/// When the closed window had focus, just lost focus to an activation that still has not focused a window (as when its
/// app quit), or nothing had focus while its app is frontmost, the shell reads the frontmost app's focus a moment
/// later; a focus macOS reported meanwhile wins. An explicit user navigation or focus command always wins over both
/// this fallback and late post-close activations from macOS.
struct CloseFocus {
    static let clearedInterval: TimeInterval = 1.2
    private(set) var cleared: (id: WindowID, until: TimeInterval)?
    private(set) var target: (window: WindowID, pid: Int32)?
    /// Set when a command leaves the view on an empty page (`focus == nil`), so a later close does not pull the user
    /// off the empty page they chose. Cleared once a window gets focus.
    private(set) var holdsUnfocusedView = false
    private(set) var closeEchoUntil: TimeInterval = 0

    enum Step: Equatable {
        case none
        /// macOS focused a window it has not reported.
        case follow(WindowID)
        /// macOS left no window focused, so minitile focuses one.
        case fallback
    }

    enum Activation: Equatable {
        case accept
        case ignore
        case skipPageShow
        case refocus(WindowID)
    }

    mutating func noteClose(now: TimeInterval) {
        closeEchoUntil = max(closeEchoUntil, now + ViewChangeEcho.interval)
    }

    mutating func activationCleared(_ id: WindowID?, now: TimeInterval) {
        cleared = id.map { ($0, now + Self.clearedInterval) }
    }

    mutating func command(focus: WindowID?, owner: Int32?, changedView: Bool) {
        cleared = nil
        if changedView { holdsUnfocusedView = focus == nil }
        if let focus, let owner { target = (focus, owner) }
        else if changedView { target = nil }
    }

    mutating func focused(_ id: WindowID?) {
        if let id {
            cleared = nil
            holdsUnfocusedView = false
            if target?.window != id { target = nil }
        } else {
            target = nil
        }
    }

    /// `owner` is the closed window's pid, nil when the model did not know the window.
    func checks(closed id: WindowID, owner: Int32?, focus: WindowID?, frontmost: Int32?, now: TimeInterval,
                echoUntil: TimeInterval = 0) -> Bool {
        guard let owner, !holdsUnfocusedView, now >= echoUntil else { return false }
        let recentlyCleared = focus == nil && cleared.map { $0.id == id && now < $0.until } == true
        return focus == id || recentlyCleared || (focus == nil && owner == frontmost)
    }

    /// `read` is the frontmost app's focus, unknown when minitile does not manage that app.
    static func step(focus: WindowID?, read: FocusObservation, holdsUnfocusedView: Bool = false,
                     now: TimeInterval = 0, echoUntil: TimeInterval = 0) -> Step {
        guard focus == nil, !holdsUnfocusedView, now >= echoUntil, case .known(let id) = read else { return .none }
        return id.map(Step.follow) ?? .fallback
    }

    /// Guards user navigation against macOS's delayed app activation after a window or app closes. Without a recent
    /// close, external activations are accepted so user clicks and app launches are never fought.
    func activation(pid: Int32, focus: WindowID?, holding: Bool, now: TimeInterval, echoUntil: TimeInterval) -> Activation {
        let postCloseEcho = now < echoUntil && now < closeEchoUntil
        guard postCloseEcho else { return .accept }
        if let target, focus == target.window {
            if pid == target.pid { return .ignore }
            return holding ? .ignore : .refocus(target.window)
        }
        return focus.map(Activation.refocus) ?? .skipPageShow
    }

    /// An app with no focused window answers the AX read with no value. Other focus reads keep that as unknown, but a
    /// moment after a close it is taken as definite, or a close that leaves nothing focused would go unnoticed.
    static func observation(_ read: (value: CFTypeRef?, error: AXError), identify: (AXUIElement) -> WindowID?) -> FocusObservation {
        read.error == .noValue ? .known(nil) : FocusRead.read(copy: { read }, identify: identify).observation
    }
}

/// minitile's own recent focus actions, by pid. The activations and focus notifications they cause arrive late and
/// out of order when focus moves quickly between apps, so each app's echo is kept for its own interval.
struct FocusEchoes {
    static let interval: TimeInterval = 1.2
    private(set) var until: [Int32: TimeInterval] = [:]

    var isEmpty: Bool { until.isEmpty }

    mutating func add(_ pid: Int32, now: TimeInterval) {
        until = until.filter { $0.value > now }
        until[pid] = now + Self.interval
    }

    func suppresses(_ pid: Int32, now: TimeInterval) -> Bool { until[pid].map { now < $0 } ?? false }

    /// An activation that is not an echo is the user's: minitile's pending echoes no longer apply.
    mutating func activation(_ pid: Int32, now: TimeInterval) -> Bool {
        if suppresses(pid, now: now) { return true }
        until.removeAll()
        return false
    }
}

struct ActivationTiming: Encodable {
    var pid: Int32
    var source: String
    var notification_to_submit_ms: Double
    var submission_ms: Double
    var windows: Int
}

enum FocusForwarding {
    static func accepts(pid: Int32, frontmost: Int32?, echoes: FocusEchoes, now: TimeInterval) -> Bool {
        pid == frontmost && !echoes.suppresses(pid, now: now)
    }
}

@MainActor
final class Reconciler {
    let discovery: Discovery
    let displays: DisplayCatalog
    var dragging: WindowID?
    var dragPressIsCurrent: (() -> Bool)?
    var geometry = GeometrySettlement()
    private(set) var scene = Scene()
    private var spaces: [WindowID: UInt64] = [:]
    private var recentMoves: [SpaceMove] = []
    private var frames: [WindowID: Rect] = [:]
    private var correctedFrames: [WindowID: Rect] = [:]
    private var deferred: [WindowID: Rect] = [:]
    private var suppression: [WindowID: TimeInterval] = [:]
    private var ownFocus = FocusEchoes()
    private var focusRead: DispatchWorkItem?
    private var focusReadTarget: WindowID?
    private var pendingFocus: (id: WindowID, deadline: TimeInterval)?
    private var focusWork: DispatchWorkItem?
    /// The reread once a focus action's echo interval ends: the window minitile focused and the app's focus then.
    var focusSettled: ((_ target: WindowID, _ reported: WindowID?) -> Void)?
    private(set) var lastFocusMilliseconds = 0.0
    var warning: ((String) -> Void)?
    private(set) var lastMilliseconds = 0.0
    var activation: (pid: Int32, source: String, received: TimeInterval)?
    private(set) var activationTimings: [ActivationTiming] = []
    var submitSpaceMove: (SpaceMove) -> Bool = { csl_move_windows($0.windows, $0.windows.count, $0.space) }
    var readWindowSpaces: (WindowID) -> [UInt64] = DisplayCatalog.windowSpaces
    var readCurrentSpace: (String) -> UInt64 = { csl_current_space($0 as CFString) }
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var scheduleWork: (TimeInterval, @escaping @MainActor @Sendable () -> Void) -> DispatchWorkItem = { delay, action in
        let work = DispatchWorkItem { MainActor.assumeIsolated { action() } }
        if delay <= 0 { DispatchQueue.main.async(execute: work) }
        else { DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work) }
        return work
    }
    var performFocus: ((WindowID, Discovery.Window) -> Void)?
    var readEnhancedUI: (AXUIElement) -> Bool? = { AX.value($0, "AXEnhancedUserInterface") as? Bool }
    var setEnhancedUI: (AXUIElement, Bool) -> Void = { AX.set($0, "AXEnhancedUserInterface", $1 ? kCFBooleanTrue : kCFBooleanFalse) }
    var writeWindowFrame: (WindowID, AXUIElement, Rect) -> Void = { _, element, target in AX.setFrame(element, target) }

    init(discovery: Discovery, displays: DisplayCatalog) { self.discovery = discovery; self.displays = displays }

    func suppresses(_ id: WindowID) -> Bool { suppression[id, default: 0] > now() }
    func acceptsFocus(_ pid: Int32) -> Bool {
        FocusForwarding.accepts(pid: pid, frontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                                echoes: ownFocus, now: now())
    }
    func suppressesActivation(_ pid: Int32) -> Bool {
        guard !ownFocus.isEmpty else { return false }
        if ownFocus.activation(pid, now: now()) { return true }
        focusRead?.cancel()
        focusRead = nil
        focusReadTarget = nil
        return false
    }

    func forget(_ id: WindowID) {
        geometry.cancel(id)
        cancelFocus(matching: id)
        correctedFrames.removeValue(forKey: id)
        spaces.removeValue(forKey: id); frames.removeValue(forKey: id)
        suppression.removeValue(forKey: id); deferred.removeValue(forKey: id)
        if dragging == id { dragging = nil }
    }

    func refreshSpaces(invalidateFrames: Bool = false) {
        if invalidateFrames { frames.removeAll() }
        spaces = [:]
        recentMoves = []
        for id in discovery.windows.keys {
            let current = readWindowSpaces(id)
            if current.count == 1 { spaces[id] = current[0] }
        }
    }

    /// Whether the last reconcile's desktop moves on `id` have settled in WindowServer.
    func movesSettled(on id: DisplayID) -> Bool {
        guard let display = displays.infos.first(where: { $0.id == id }), display.unmanagedReason == nil else { return true }
        let owned = Set([display.visibleSpace, display.stashSpace].compactMap { $0 })
        for move in recentMoves where owned.contains(move.space) {
            for window in move.windows where discovery.windows[window] != nil && spaces[window] == move.space {
                let actual = readWindowSpaces(window)
                if !actual.isEmpty, !actual.contains(move.space) { return false }
            }
        }
        return true
    }

    func externalMove(_ id: WindowID) { frames.removeValue(forKey: id) }

    func observeGeometry(_ id: WindowID, pid: Int32, target: Rect) {
        geometry.observe(id, pid: pid, target: target, now: ProcessInfo.processInfo.systemUptime,
                         suppressedUntil: suppression[id, default: 0], mayRestore: !suppresses(id) || correctedFrames[id] != target)
    }

    func acceptNativeFrame(_ id: WindowID, frame: Rect) { frames[id] = frame }

    func restoreGeometry(_ id: WindowID, target: Rect) {
        guard discovery.windows[id] != nil, dragging != id,
              scene.displays.values.contains(where: { $0.frames[id] == target }) else { return }
        writeFrames([id: target], verify: false)
    }

    func acceptsMove(_ id: WindowID, mouseDown: Bool) -> Bool {
        let suppressed = suppresses(id)
        let actual = suppressed && mouseDown ? discovery.windows[id].flatMap { AX.frame($0.element) } : nil
        return ReconcilePlan.acceptsMove(suppressed: suppressed, mouseDown: mouseDown, actual: actual, lastWrite: frames[id])
    }

    /// `held` marks a reconcile that waited for a slide's capture, for the slow reconcile log.
    func apply(_ output: Output, held: Bool = false) {
        let start = ProcessInfo.processInfo.systemUptime
        scene = output.scene
        let moves = ReconcilePlan.moves(scene: scene, displays: displays.infos,
                                        known: Set(discovery.windows.keys), spaces: spaces)
        recentMoves = moves
        for move in moves { submit(move) }
        // macOS gives a window that leaves full screen the frame it had before, so its tile is written again then.
        frames = frames.filter { discovery.windows[$0.key]?.info.fullscreen != true }
        var targets = scene.displays.values.reduce(into: [WindowID: Rect]()) { $0.merge($1.frames) { _, new in new } }
        for action in output.actions {
            if case .setFrame(let id, let frame) = action { deferred[id] = frame }
        }
        targets.merge(deferred) { _, new in new }
        for id in output.rewrite { geometry.cancel(id) }
        let writes = targets.filter { id, target in
            id != dragging && !geometry.holds(id, target: target) && discovery.windows[id] != nil
                && (frames[id] != target || output.rewrite.contains(id))
        }
        writeFrames(writes, verify: true)
        for id in deferred.keys where id != dragging { deferred.removeValue(forKey: id) }
        // Focus runs after all other actions, including close and explicit float resize.
        for action in output.actions {
            if case .close(let id) = action { close(id) }
        }
        lastMilliseconds = (ProcessInfo.processInfo.systemUptime - start) * 1000
        if lastMilliseconds > Slow.reconcile {
            logger.notice("\(held ? "Held reconcile" : "Reconcile", privacy: .public) took \(Int(self.lastMilliseconds)) ms")
        }
    }

    private func submit(_ move: SpaceMove, verify: Bool = true) {
        let before = ProcessInfo.processInfo.systemUptime
        guard submitSpaceMove(move) else {
            warning?("Could not submit a desktop move"); return
        }
        if let activation {
            let submitted = ProcessInfo.processInfo.systemUptime
            activationTimings.append(ActivationTiming(pid: activation.pid, source: activation.source,
                notification_to_submit_ms: (submitted - activation.received) * 1000,
                submission_ms: (submitted - before) * 1000, windows: move.windows.count))
            if activationTimings.count > 128 { activationTimings.removeFirst() }
            self.activation = nil
        }
        let until = ProcessInfo.processInfo.systemUptime + 1.2
        let identities = move.windows.compactMap { id in discovery.windows[id].map { (id, $0.info.pid) } }
        for id in move.windows { spaces[id] = move.space; suppression[id] = until }
        guard verify else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, !self.discovery.frozen else { return }
            let failed = identities.compactMap { id, pid -> WindowID? in
                guard self.discovery.windows[id]?.info.pid == pid, self.spaces[id] == move.space else { return nil }
                let actual = self.readWindowSpaces(id)
                return !actual.isEmpty && !actual.contains(move.space) ? id : nil
            }
            if !failed.isEmpty {
                self.warning?("Desktop move did not settle for windows \(failed)")
                self.submit(SpaceMove(windows: failed, space: move.space), verify: false)
            }
        }
    }

    private func writeFrames(_ writes: [WindowID: Rect], verify: Bool) {
        let groups = Dictionary(grouping: writes.keys) { discovery.windows[$0]!.info.pid }
        for (pid, ids) in groups {
            let app = discovery.applications[pid]?.element ?? AXUIElementCreateApplication(pid)
            let enhanced = readEnhancedUI(app)
            if enhanced == true { setEnhancedUI(app, false) }
            for id in ids {
                guard let window = discovery.windows[id], let target = writes[id] else { continue }
                frames[id] = target
                if verify { correctedFrames.removeValue(forKey: id) }
                else { correctedFrames[id] = target }
                suppression[id] = ProcessInfo.processInfo.systemUptime + 1.2
                discovery.wroteFrame(id, target: target) { [weak self] in
                    guard let self, let dragging = self.dragging, dragging != id else { return false }
                    return self.dragPressIsCurrent?() == true
                }
                writeWindowFrame(id, window.element, target)
                if verify {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.25) { [weak self] in
                        guard let self, !self.discovery.frozen, NSEvent.pressedMouseButtons & 1 == 0,
                              self.dragging != id, self.geometry.pending[id] == nil, self.frames[id] == target,
                              let current = self.discovery.windows[id], CFEqual(current.element, window.element),
                              let actual = AX.frame(current.element) else { return }
                        if !Geometry.near(actual, target, tolerance: 20) { self.writeFrames([id: target], verify: false) }
                        self.discovery.update(id)
                    }
                }
            }
            if enhanced == true { setEnhancedUI(app, true) }
        }
    }

    /// Suppresses echoes from `id`'s app while a slide capture holds back the actual focus call.
    func expectFocus(_ id: WindowID) {
        guard let window = discovery.windows[id] else { return }
        ownFocus.add(window.info.pid, now: now())
    }

    /// Cancels any pending focus call or settle reread not targeting `keep`.
    func cancelFocus(unless keep: WindowID? = nil) {
        if let pending = pendingFocus, pending.id != keep {
            pendingFocus = nil
            focusWork?.cancel()
            focusWork = nil
        }
        if let target = focusReadTarget, target != keep {
            focusRead?.cancel()
            focusRead = nil
            focusReadTarget = nil
        }
    }

    private func cancelFocus(matching id: WindowID) {
        if pendingFocus?.id == id {
            pendingFocus = nil
            focusWork?.cancel()
            focusWork = nil
        }
        if focusReadTarget == id {
            focusRead?.cancel()
            focusRead = nil
            focusReadTarget = nil
        }
    }

    /// The echo starts now, and the Accessibility/SkyLight focus calls run once per main-loop turn for the latest
    /// target only, after WindowServer confirms the window has left its stash Space.
    func focus(_ id: WindowID) {
        guard let window = discovery.windows[id] else { return }
        let current = now()
        ownFocus.add(window.info.pid, now: current)
        focusRead?.cancel()
        focusRead = nil
        focusReadTarget = nil
        let scheduled = focusWork != nil
        pendingFocus = (id, current + FocusReadiness.timeout)
        if !scheduled {
            focusWork = scheduleWork(0) { [weak self] in self?.applyPendingFocus() }
        }
    }

    private func applyPendingFocus() {
        focusWork = nil
        guard let pending = pendingFocus else { return }
        let id = pending.id
        guard let window = discovery.windows[id] else { pendingFocus = nil; return }
        let readiness = FocusReadiness.check(
            id: id, fullscreen: window.info.fullscreen, scene: scene, displays: displays.infos,
            windowSpaces: readWindowSpaces(id),
            currentSpace: { displayID in
                guard let native = displays.displays.first(where: { $0.info.id == displayID }) else { return 0 }
                return readCurrentSpace(native.identifier)
            },
            isFullscreenSpace: { displays.fullscreenSpaces.contains($0) }
        )
        switch readiness {
        case .abort:
            pendingFocus = nil
            return
        case .wait:
            if now() < pending.deadline {
                focusWork = scheduleWork(FocusReadiness.pollInterval) { [weak self] in self?.applyPendingFocus() }
            } else {
                pendingFocus = nil
                logger.notice("Skipped focusing window \(id) because its Space move did not settle")
            }
            return
        case .ready:
            pendingFocus = nil
        }
        ownFocus.add(window.info.pid, now: now())
        focusRead?.cancel()
        focusReadTarget = id
        focusRead = scheduleWork(FocusEchoes.interval) { [weak self] in
            guard let self, self.focusReadTarget == id else { return }
            self.focusRead = nil
            self.focusReadTarget = nil
            guard case .known(let reported) = self.discovery.acceptedFocus(pid: window.info.pid) else { return }
            self.focusSettled?(id, reported)
        }
        if let performFocus {
            performFocus(id, window)
            return
        }
        guard let app = NSRunningApplication(processIdentifier: window.info.pid) else { return }
        let start = now()
        defer { lastFocusMilliseconds = (now() - start) * 1000 }
        AX.set(window.element, kAXMainAttribute, kCFBooleanTrue)
        AX.set(window.element, kAXFocusedAttribute, kCFBooleanTrue)
        AX.perform(window.element, kAXRaiseAction)
        app.activate(options: [])
        if !csl_focus_window(window.info.pid, id) { warning?("Could not focus window \(id)") }
    }

    private func close(_ id: WindowID) {
        guard let window = discovery.windows[id], let button = AX.element(window.element, kAXCloseButtonAttribute) else { return }
        AX.perform(button, kAXPressAction)
        discovery.recheckSoon(pids: [window.info.pid])
    }
}

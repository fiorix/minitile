import ApplicationServices
import MinitileCore
import Testing
@testable import minitile

@Test func focusForwardingRejectsBackgroundAndAllOwnPidEchoes() {
    var echo = FocusEchoes()
    echo.add(10, now: 0.8)
    #expect(!FocusForwarding.accepts(pid: 11, frontmost: 10, echoes: FocusEchoes(), now: 1))
    #expect(!FocusForwarding.accepts(pid: 10, frontmost: 10, echoes: echo, now: 1.99))
    #expect(FocusForwarding.accepts(pid: 10, frontmost: 10, echoes: echo, now: 2))
    #expect(FocusForwarding.accepts(pid: 11, frontmost: 11, echoes: echo, now: 1))
    #expect(!FocusForwarding.accepts(pid: 10, frontmost: nil, echoes: FocusEchoes(), now: 3))
}

@Test func unreadableFocusIsDistinctFromNoFocusedWindow() {
    #expect(FocusObservation.unknown != .known(nil))
    #expect(FocusObservation.known(42).window == 42)
}

@Test func oneFocusReadSuppliesBothTheElementAndObservation() {
    let element = AXUIElementCreateApplication(9001)
    var copies = 0, ids = 0
    let read = FocusRead.read(copy: { copies += 1; return (element, .success) }, identify: { _ in ids += 1; return 42 })
    #expect(read.element.map { CFEqual($0, element) } == true)
    #expect(read.observation == .known(42))
    #expect(copies == 1 && ids == 1)
}

@Test func focusReadsPreserveFailureAndAbsenceWithoutReadingAnID() {
    for (error, expected) in [(AXError.cannotComplete, FocusObservation.unknown), (.success, .known(nil)), (.noValue, .unknown)] {
        var copies = 0, ids = 0
        let read = FocusRead.read(copy: { copies += 1; return (nil, error) }, identify: { _ in ids += 1; return 42 })
        #expect(read.observation == expected && read.element == nil)
        #expect(copies == 1 && ids == 0)
    }
    let unidentified = FocusRead.read(copy: { (AXUIElementCreateApplication(9001), .success) }, identify: { _ in nil })
    #expect(unidentified.observation == .unknown)
    let invalid = FocusRead.read(copy: { ("invalid" as CFString, .success) }, identify: { _ in Issue.record("Not an element"); return 42 })
    #expect(invalid.observation == .unknown && invalid.element == nil)
}

@Test func reappearingWindowsShareOneFocusReadPerAppInThePass() {
    var cache = FocusReads()
    var reads: [Int32] = []
    for pid: Int32 in [7, 7, 8, 7, 8] {
        let focus = cache.read(pid) { reads.append(pid); return pid == 7 ? .unknown : .known(42) }
        #expect(focus == (pid == 7 ? .unknown : .known(42)))
    }
    #expect(reads == [7, 8])
    var nextPass = FocusReads()
    #expect(nextPass.read(7) { reads.append(7); return .known(nil) } == .known(nil))
    #expect(reads == [7, 8, 7])
}

@Test func activationDropsFocusOwnedByAnotherApp() {
    #expect(ActivationFocus.clears(owner: 20, activated: 10))
    #expect(!ActivationFocus.clears(owner: 10, activated: 10))
    #expect(!ActivationFocus.clears(owner: nil, activated: 10))
}

@Test func focusOnAHiddenPageRightAfterNavigationIsAnEcho() {
    var shown = PageState(id: 1)
    shown.windows = [10]
    var hidden = PageState(id: 2)
    hidden.windows = [20]
    var state = SavedState()
    state.displays = [DisplayState(info: DisplayInfo(id: "d", frame: .init(x: 0, y: 0, width: 1000, height: 800)),
                                   workspaces: [WorkspaceState(id: 5, home: "d", pages: [shown, hidden], currentPage: 1)],
                                   currentWorkspace: 5)]
    let echo = ViewChangeEcho(until: 2)
    #expect(echo.ignores(20, state: state, now: 1))
    #expect(!echo.ignores(20, state: state, now: 2))
    #expect(!echo.ignores(10, state: state, now: 1))
    #expect(!echo.ignores(nil, state: state, now: 1))
    #expect(!echo.ignores(99, state: state, now: 1))
}

@Test func unfocusedViewAndCrossingGuardAgainstCrossDisplayFocusTheft() {
    var bottomEmpty = PageState(id: 10)
    bottomEmpty.windows = []
    var bottomPrev = PageState(id: 11)
    bottomPrev.windows = [243]
    var topShown = PageState(id: 20)
    topShown.windows = [1509]
    var state = SavedState()
    state.displays = [
        DisplayState(info: DisplayInfo(id: "bottom", frame: .init(x: 0, y: 0, width: 2056, height: 1329), isPrimary: true,
                                       visibleSpace: 4, stashSpace: 186),
                     workspaces: [WorkspaceState(id: 1, home: "bottom", pages: [bottomPrev], currentPage: 11),
                                  WorkspaceState(id: 2, home: "bottom", pages: [bottomEmpty], currentPage: 10)],
                     currentWorkspace: 2),
        DisplayState(info: DisplayInfo(id: "top", frame: .init(x: -908, y: -2160, width: 3840, height: 2160),
                                       visibleSpace: 182, stashSpace: 5),
                     workspaces: [WorkspaceState(id: 3, home: "top", pages: [topShown], currentPage: 20)],
                     currentWorkspace: 3),
    ]
    state.windows[243] = WindowState(info: WindowInfo(id: 243, pid: 994, display: "bottom"), display: "bottom", floating: false)
    state.windows[1509] = WindowState(info: WindowInfo(id: 1509, pid: 994, display: "top"), display: "top", floating: false)
    state.activeDisplay = "bottom"
    state.focus = nil

    // Opening an empty bottom workspace stashes 243 and leaves bottom unfocused: AppKit promoting 1509 on top is ignored.
    var echo = ViewChangeEcho()
    echo.arm(changedView: true, oldFocus: 243, after: state, now: 10)
    #expect(echo.unfocusedDisplay == "bottom")
    #expect(echo.ignores(243, state: state, now: 10.5))
    #expect(echo.ignores(1509, state: state, now: 10.5))
    #expect(echo.ignores(1509, state: state, now: 15.0))
    // A real pointer click or genuine external activation clears the cross-display guard immediately.
    echo.clearUnfocusedDisplay()
    #expect(!echo.ignores(1509, state: state, now: 10.5))

    // Crossing onto an empty display arms the guard even when neither display emitted page_shown.
    var crossedEcho = ViewChangeEcho()
    #expect(ViewChangeEcho.arms(changedView: false, crossed: true, oldFocus: 1509, after: state))
    crossedEcho.arm(changedView: false, crossed: true, oldFocus: 1509, after: state, now: 20)
    #expect(crossedEcho.unfocusedDisplay == "bottom")
    #expect(crossedEcho.ignores(1509, state: state, now: 20.2))

    // Navigating onto a non-empty page clears the unfocused-display guard.
    var focusedState = state
    focusedState.focus = 243
    crossedEcho.arm(changedView: true, oldFocus: nil, after: focusedState, now: 21)
    #expect(crossedEcho.unfocusedDisplay == nil)
}

@Test func stashBounceIgnoresOnlyStashedAppActivationsDuringItsWindow() {
    var shown = PageState(id: 1)
    shown.windows = [10, 12]
    var hidden = PageState(id: 2)
    hidden.windows = [20]
    var state = SavedState()
    state.displays = [DisplayState(info: DisplayInfo(id: "d", frame: .init(x: 0, y: 0, width: 1000, height: 800),
                                                     visibleSpace: 4, stashSpace: 186),
                                   workspaces: [WorkspaceState(id: 5, home: "d", pages: [shown, hidden], currentPage: 1)],
                                   currentWorkspace: 5)]
    state.windows[10] = WindowState(info: WindowInfo(id: 10, pid: 994, display: "d"), display: "d", floating: false)
    state.windows[12] = WindowState(info: WindowInfo(id: 12, pid: 333, minimized: true, display: "d"), display: "d", floating: false)
    state.windows[20] = WindowState(info: WindowInfo(id: 20, pid: 976, display: "d"), display: "d", floating: false)

    // Chrome (976) only has stashed window 20, and pid 333 only has a minimized window: both ignored during bounce.
    #expect(StashBounce.ignoresActivation(pid: 976, state: state, now: 1.0, until: 1.5))
    #expect(StashBounce.ignoresActivation(pid: 333, state: state, now: 1.0, until: 1.5))
    // Chan (994) has shown window 10: accepted even during bounce window.
    #expect(!StashBounce.ignoresActivation(pid: 994, state: state, now: 1.0, until: 1.5))
    // Once the bounce window expires, stashed app activation is accepted again.
    #expect(!StashBounce.ignoresActivation(pid: 976, state: state, now: 1.5, until: 1.5))
}

@Test func focusReadinessWaitsForWindowAndDisplayToLeaveStashAndFullscreenSpaces() {
    let bottom = DisplayInfo(id: "bottom", frame: .init(x: 0, y: 0, width: 2056, height: 1329), isPrimary: true,
                             visibleSpace: 4, stashSpace: 186)
    let top = DisplayInfo(id: "top", frame: .init(x: -908, y: -2160, width: 3840, height: 2160),
                          visibleSpace: 182, stashSpace: 5)
    let scene = Scene(displays: [
        "bottom": DisplayScene(visible: [243], stashed: [191], label: "3:1"),
        "top": DisplayScene(visible: [1509], stashed: [], label: "1:1"),
    ])
    let spaces: [DisplayID: UInt64] = ["bottom": 4, "top": 182]

    // Window still on stash Space 186: wait.
    #expect(FocusReadiness.check(id: 243, fullscreen: false, scene: scene, displays: [bottom, top],
                                 windowSpaces: [186], currentSpace: { spaces[$0] ?? 0 }) == .wait)
    // Window arrived on visible Space 4: ready.
    #expect(FocusReadiness.check(id: 243, fullscreen: false, scene: scene, displays: [bottom, top],
                                 windowSpaces: [4], currentSpace: { spaces[$0] ?? 0 }) == .ready)
    // Display currently showing stash Space 186: wait even if window is on Space 4.
    #expect(FocusReadiness.check(id: 243, fullscreen: false, scene: scene, displays: [bottom, top],
                                 windowSpaces: [4], currentSpace: { $0 == "bottom" ? 186 : 182 }) == .wait)
    // Display still transitioning off a fullscreen Space: wait.
    #expect(FocusReadiness.check(id: 243, fullscreen: false, scene: scene, displays: [bottom, top],
                                 windowSpaces: [4], currentSpace: { $0 == "bottom" ? 99 : 182 },
                                 isFullscreenSpace: { $0 == 99 }) == .wait)
    // Stashed or unknown window: abort.
    #expect(FocusReadiness.check(id: 191, fullscreen: false, scene: scene, displays: [bottom, top],
                                 windowSpaces: [186], currentSpace: { spaces[$0] ?? 0 }) == .abort)
    // Fullscreen window waits only if a managed display is currently on its stash Space.
    #expect(FocusReadiness.check(id: 777, fullscreen: true, scene: scene, displays: [bottom, top],
                                 windowSpaces: [99], currentSpace: { spaces[$0] ?? 0 }) == .ready)
    #expect(FocusReadiness.check(id: 777, fullscreen: true, scene: scene, displays: [bottom, top],
                                 windowSpaces: [99], currentSpace: { $0 == "bottom" ? 186 : 182 }) == .wait)
}

@Test @MainActor func reconcilerWaitsForSpaceMoveBeforeFocusingAndNeverFocusesStashedWindow() {
    let bottom = DisplayInfo(id: "bottom", frame: .init(x: 0, y: 0, width: 2056, height: 1329), isPrimary: true,
                             visibleSpace: 4, stashSpace: 186)
    let catalog = DisplayCatalog()
    catalog.setDisplays([NativeDisplay(info: bottom, identifier: "native-bottom",
                                       spaces: [NativeSpace(id: 4, type: 0), NativeSpace(id: 186, type: 0)], current: 4)])
    let discovery = Discovery(config: .default, displays: catalog)
    for id: WindowID in [243, 244] {
        discovery.setWindow(id, window: Discovery.Window(
            info: WindowInfo(id: id, pid: 994, display: "bottom"),
            element: AXUIElementCreateApplication(994)
        ))
    }
    var clock: TimeInterval = 100
    var scheduled: [(due: TimeInterval, work: DispatchWorkItem)] = []
    var windowSpaces: [WindowID: [UInt64]] = [243: [186], 244: [4]]
    var currentSpace: UInt64 = 4
    var focused: [WindowID] = []

    let reconciler = Reconciler(discovery: discovery, displays: catalog)
    reconciler.submitSpaceMove = { _ in true }
    reconciler.readWindowSpaces = { windowSpaces[$0] ?? [] }
    reconciler.readCurrentSpace = { _ in currentSpace }
    reconciler.readEnhancedUI = { _ in nil }
    reconciler.setEnhancedUI = { _, _ in }
    reconciler.writeWindowFrame = { _, _, _ in }
    reconciler.now = { clock }
    reconciler.scheduleWork = { delay, action in
        let item = DispatchWorkItem { MainActor.assumeIsolated { action() } }
        scheduled.append((clock + delay, item))
        return item
    }
    reconciler.performFocus = { id, _ in focused.append(id) }

    func pump(_ dt: TimeInterval) {
        clock += dt
        while let idx = scheduled.firstIndex(where: { $0.due <= clock }) {
            let entry = scheduled.remove(at: idx)
            if !entry.work.isCancelled { entry.work.perform() }
        }
    }

    reconciler.apply(Output(scene: Scene(displays: ["bottom": DisplayScene(visible: [243], stashed: [244], label: "3:1")])))
    reconciler.focus(243)
    // Immediate runloop turn sees 243 still on stash Space 186 and defers instead of raising on the stash.
    pump(0)
    #expect(focused.isEmpty)
    pump(FocusReadiness.pollInterval)
    #expect(focused.isEmpty)
    // Once WindowManager finishes moving 243 to Space 4, the next poll focuses it.
    windowSpaces[243] = [4]
    pump(FocusReadiness.pollInterval)
    #expect(focused == [243])

    // If a window never leaves the stash Space within timeout, focus is aborted rather than provoking a Dock switch.
    focused.removeAll()
    windowSpaces[243] = [186]
    reconciler.focus(243)
    pump(0.2)
    #expect(focused.isEmpty)

    // Cancelling focus while waiting or before focusSettled stops the focus cleanly.
    windowSpaces[243] = [186]
    reconciler.focus(243)
    pump(0)
    reconciler.cancelFocus(unless: nil)
    windowSpaces[243] = [4]
    pump(0.05)
    #expect(focused.isEmpty)

    // Display showing stash Space defers focus until bounce finishes.
    currentSpace = 186
    reconciler.focus(243)
    pump(0)
    #expect(focused.isEmpty)
    currentSpace = 4
    pump(FocusReadiness.pollInterval)
    #expect(focused == [243])
}

@Test func appKeepingFocusOnAHiddenPageRefusedTheFocusedWindow() {
    // Page 2 is shown and remembers a small window (10) its app cannot make key; the app keeps its window on page 3.
    var shown = PageState(id: 2)
    shown.windows = [11, 12, 10]
    shown.lastFocus = 10
    var hidden = PageState(id: 3)
    hidden.windows = [20]
    var state = SavedState()
    state.displays = [DisplayState(info: DisplayInfo(id: "d", frame: .init(x: 0, y: 0, width: 1000, height: 800)),
                                   workspaces: [WorkspaceState(id: 5, home: "d", pages: [shown, hidden], currentPage: 2)],
                                   currentWorkspace: 5)]
    state.focus = 10
    #expect(RefusedFocus.refused(10, reported: 20, state: state))
    #expect(!RefusedFocus.refused(10, reported: 10, state: state))
    #expect(!RefusedFocus.refused(10, reported: 11, state: state))
    #expect(!RefusedFocus.refused(10, reported: nil, state: state))
    #expect(!RefusedFocus.refused(10, reported: 99, state: state))
    // Focus that moved on since, or a target no longer on the shown page, is followed as before.
    state.focus = 11
    #expect(!RefusedFocus.refused(10, reported: 20, state: state))
    state.focus = 20
    #expect(!RefusedFocus.refused(20, reported: 10, state: state))
}

@Test func lateActivationsFromEarlierOwnFocusesStayEchoes() {
    var echoes = FocusEchoes()
    echoes.add(10, now: 0)
    echoes.add(20, now: 0.1)
    var results: [Bool] = []
    for (pid, now) in [(10, 0.3), (20, 0.4), (10, 1.19), (10, 1.2)] as [(Int32, Double)] {
        results.append(echoes.activation(pid, now: now))
    }
    #expect(results == [true, true, true, false])
    #expect(echoes.isEmpty)
    echoes.add(10, now: 2)
    echoes.add(20, now: 2)
    let foreign = echoes.activation(30, now: 2.1)
    let afterForeign = echoes.activation(10, now: 2.2)
    #expect(!foreign)
    #expect(!afterForeign)
}

@Test func closeFocusChecksFocusedFrontmostAndRecentlyClearedWindowsOnly() {
    var close = CloseFocus()
    // Focused window closing, or unfocused close in the frontmost app, schedules a check; background closes do not.
    #expect(close.checks(closed: 1, owner: 10, focus: 1, frontmost: 20, now: 1))
    #expect(close.checks(closed: 1, owner: 10, focus: nil, frontmost: 10, now: 1))
    #expect(!close.checks(closed: 1, owner: 10, focus: 2, frontmost: 10, now: 1))
    #expect(!close.checks(closed: 1, owner: 10, focus: nil, frontmost: 20, now: 1))
    #expect(!close.checks(closed: 1, owner: nil, focus: 1, frontmost: 10, now: 1))

    // Quitting an app activates the next app (clearing focus) before presence rechecks report the closed window.
    close.activationCleared(1, now: 5)
    #expect(close.checks(closed: 1, owner: 10, focus: nil, frontmost: 20, now: 5.2))
    #expect(!close.checks(closed: 2, owner: 10, focus: nil, frontmost: 20, now: 5.2))
    #expect(!close.checks(closed: 1, owner: 10, focus: nil, frontmost: 20, now: 5 + CloseFocus.clearedInterval))
    close.activationCleared(1, now: 10)
    close.focused(nil)
    #expect(close.checks(closed: 1, owner: 10, focus: nil, frontmost: 20, now: 10.1))
    close.focused(3)
    #expect(!close.checks(closed: 1, owner: 10, focus: nil, frontmost: 20, now: 10.1))
}

@Test func closeFocusFollowsMacOSAndFallsBackOnlyOnDefiniteAbsence() {
    let element = AXUIElementCreateApplication(9001)
    #expect(CloseFocus.observation((nil, .noValue), identify: { _ in 42 }) == .known(nil))
    #expect(CloseFocus.observation((nil, .success), identify: { _ in 42 }) == .known(nil))
    #expect(CloseFocus.observation((nil, .cannotComplete), identify: { _ in 42 }) == .unknown)
    #expect(CloseFocus.observation((element, .success), identify: { _ in 42 }) == .known(42))

    #expect(CloseFocus.step(focus: nil, read: .known(nil)) == .fallback)
    #expect(CloseFocus.step(focus: nil, read: .known(7)) == .follow(7))
    #expect(CloseFocus.step(focus: nil, read: .unknown) == .none)
    #expect(CloseFocus.step(focus: 3, read: .known(nil)) == .none)
    #expect(CloseFocus.step(focus: 3, read: .known(7)) == .none)
}

@Test func userNavigationSuppressesPostCloseFallbackAndLateMacOSActivations() {
    var close = CloseFocus()
    close.noteClose(now: 1.0)
    // User moves onto an empty workspace right after closing a window: neither checks nor step may pull them away,
    // even after the echo window expires, and macOS's post-close app activation skips showing another page.
    close.command(focus: nil, owner: nil, changedView: true)
    let echoUntil = 1.1 + ViewChangeEcho.interval
    #expect(close.holdsUnfocusedView)
    #expect(!close.checks(closed: 1, owner: 10, focus: nil, frontmost: 10, now: 1.5, echoUntil: echoUntil))
    #expect(!close.checks(closed: 1, owner: 10, focus: nil, frontmost: 10, now: 5.0, echoUntil: echoUntil))
    #expect(CloseFocus.step(focus: nil, read: .known(nil), holdsUnfocusedView: close.holdsUnfocusedView, now: 5.0, echoUntil: echoUntil) == .none)
    #expect(close.activation(pid: 20, focus: nil, holding: false, now: 1.3, echoUntil: echoUntil) == .skipPageShow)
    #expect(close.activation(pid: 20, focus: nil, holding: false, now: 3.0, echoUntil: echoUntil) == .accept)

    // Without a recent close, moving to an empty or occupied workspace still lets an explicit external activation act.
    var noClose = CloseFocus()
    noClose.command(focus: nil, owner: nil, changedView: true)
    #expect(noClose.activation(pid: 20, focus: nil, holding: false, now: 1.3, echoUntil: echoUntil) == .accept)
    noClose.command(focus: 2, owner: 20, changedView: true)
    #expect(noClose.activation(pid: 30, focus: 2, holding: false, now: 1.3, echoUntil: echoUntil) == .accept)

    // User moves onto a workspace with window 2 (pid 20) after a close: a held slide ignores foreign activations
    // without flushing, and after commit a foreign post-close activation refocuses window 2 instead of switching pages.
    close.focused(2)
    #expect(!close.holdsUnfocusedView)
    close.command(focus: 2, owner: 20, changedView: true)
    #expect(close.activation(pid: 30, focus: 2, holding: true, now: 1.25, echoUntil: 2.4) == .ignore)
    #expect(close.activation(pid: 20, focus: 2, holding: false, now: 1.3, echoUntil: 2.4) == .ignore)
    #expect(close.activation(pid: 30, focus: 2, holding: false, now: 1.3, echoUntil: 2.4) == .refocus(2))
    #expect(close.activation(pid: 30, focus: 2, holding: false, now: 1.9, echoUntil: 2.4) == .refocus(2))
    #expect(close.activation(pid: 30, focus: 2, holding: false, now: 3.0, echoUntil: 2.4) == .accept)
}

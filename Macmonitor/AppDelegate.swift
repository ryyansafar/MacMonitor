import AppKit
import SwiftUI
import Combine
import ServiceManagement
import WidgetKit

class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate {

    var statusItem: NSStatusItem?
    var popover    = NSPopover()
    var welcomeWin: NSWindow?
    var settingsWin: NSWindow?
    let model      = SystemStatsModel()
    private let languageStore = LanguageStore.shared

    // Anchor tracking for the popover — see beginTrackingAnchor(_:).
    private var anchorObservers: [NSObjectProtocol] = []
    private var anchorOrigin: NSPoint?
    private var outsideClickMonitor: Any?
    private var lastWidgetReload = Date.distantPast

    // Subscribe to model changes so the label updates in sync with each tick,
    // not on a separate independent timer that may fire before data is ready.
    private var cancellables = Set<AnyCancellable>()
    private var isCPUOnlyMenuBar = false
    private static let cpuOnlyMenuBarLength: CGFloat = 48
    private var menuBarSnapshot = MenuBarSnapshot()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        UserDefaults.standard.register(defaults: [
            "cpuOnlyMenuBar": false,
            "appTheme": AppTheme.automatic.rawValue,
            AppLanguage.storageKey: AppLanguage.system.rawValue
        ])
        isCPUOnlyMenuBar = UserDefaults.standard.bool(forKey: "cpuOnlyMenuBar")
        languageStore.refreshSystemLanguage()

        setupMenuBar()
        model.startMonitoring()

        // Drive the label from published model values — fires immediately on change
        Publishers.CombineLatest3(model.$cpuUsage, model.$memPct, model.$cpuTemp)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] cpu, mem, temp in
                self?.menuBarSnapshot.cpuUsage = cpu
                self?.menuBarSnapshot.memoryPercent = mem
                self?.menuBarSnapshot.cpuTemperature = temp
                self?.updateLabel()
                self?.refreshWidgetsIfDue()
            }
            .store(in: &cancellables)

        Publishers.CombineLatest(model.$netInBps, model.$netOutBps)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] incoming, outgoing in
                self?.menuBarSnapshot.networkInBytesPerSecond = incoming
                self?.menuBarSnapshot.networkOutBytesPerSecond = outgoing
                self?.updateLabel()
            }
            .store(in: &cancellables)

        Publishers.CombineLatest(model.$diskReadKBs, model.$diskWriteKBs)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] read, write in
                self?.menuBarSnapshot.diskReadKilobytesPerSecond = read
                self?.menuBarSnapshot.diskWriteKilobytesPerSecond = write
                self?.updateLabel()
            }
            .store(in: &cancellables)

        Publishers.CombineLatest(model.$totalPower, model.$batteryPct)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] power, battery in
                self?.menuBarSnapshot.totalPower = power
                self?.menuBarSnapshot.batteryPercent = battery
                self?.updateLabel()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                let isCPUOnly = UserDefaults.standard.bool(forKey: "cpuOnlyMenuBar")
                guard isCPUOnly != self.isCPUOnlyMenuBar else { return }
                self.isCPUOnlyMenuBar = isCPUOnly
                self.statusItem?.length = isCPUOnly
                    ? Self.cpuOnlyMenuBarLength : NSStatusItem.variableLength
                self.updateLabel()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .menuBarLayoutChanged)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateLabel() }
            .store(in: &cancellables)

        languageStore.$resolvedLanguage
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.settingsWin?.title = L10n.string("window.settings.title")
                self?.updateLabel()
            }
            .store(in: &cancellables)

        // Restore Open at Login state on launch
        if UserDefaults.standard.bool(forKey: "openAtLogin") {
            try? SMAppService.mainApp.register()
        }

        // Show welcome window on very first launch
        if !UserDefaults.standard.bool(forKey: "hasLaunched") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                self.showWelcomeWindow()
            }
        }

        // Check for updates in the background — non-blocking
        DispatchQueue.global(qos: .background).asyncAfter(deadline: .now() + 5.0) {
            UpdateChecker.shared.check()
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        languageStore.refreshSystemLanguage()
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.restoreAutomaticFanControlBeforeTermination()
    }

    // MARK: - Menu bar

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(
            withLength: isCPUOnlyMenuBar
                ? Self.cpuOnlyMenuBarLength : NSStatusItem.variableLength
        )
        if let btn = statusItem?.button {
            btn.title  = "🟢 CPU --%  MEM --%"
            btn.toolTip = "MacMonitor"
            btn.target = self
            btn.action = #selector(handleClick)
            btn.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        popover.contentSize = NSSize(width: 340, height: 640)
        popover.behavior    = .transient
        popover.animates    = true
        popover.delegate    = self
    }

    private func updateLabel() {
        guard let btn = statusItem?.button else { return }
        if isCPUOnlyMenuBar {
            let title = "\(menuBarSnapshot.cpuUsage)%"
            let tooltip = L10n.format("status.cpuOnly.tooltip", menuBarSnapshot.cpuUsage)
            if btn.title != title { btn.title = title }
            if btn.toolTip != tooltip { btn.toolTip = tooltip }
            return
        }
        let tooltip = L10n.format(
            "status.tooltip",
            menuBarSnapshot.cpuUsage,
            menuBarSnapshot.memoryPercent
        )
        let dot = menuBarSnapshot.cpuUsage >= 85 || menuBarSnapshot.memoryPercent >= 85 ? "🔴"
                : menuBarSnapshot.cpuUsage >= 60 || menuBarSnapshot.memoryPercent >= 60 ? "🟡" : "🟢"
        let fragments = MenuBarLayoutStore.visibleMetrics().compactMap {
            $0.titleFragment(snapshot: menuBarSnapshot)
        }
        let title = fragments.isEmpty ? dot : "\(dot) \(fragments.joined(separator: "  "))"
        // Only write when something changed: every write invalidates the status
        // item's window and wakes WindowServer.
        if btn.title != title { btn.title = title }
        if btn.toolTip != tooltip { btn.toolTip = tooltip }
    }

    // MARK: - Click handling

    @objc func handleClick(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showContextMenu()
        } else {
            togglePopover(sender)
        }
    }

    func togglePopover(_ sender: NSStatusBarButton) {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            if popover.contentViewController == nil {
                popover.contentViewController = NSHostingController(
                    rootView: LocalizationRoot {
                        PopoverView(model: model)
                    }
                )
            }
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
            beginTrackingAnchor(sender)
        }
    }

    // MARK: - Anchor tracking

    /// The popover is positioned relative to the status item button. In native
    /// full-screen mode the menu bar auto-hides, which slides the button's window
    /// off the top of the screen. AppKit keeps the popover attached to that anchor,
    /// so it flashes and lands in the top-right corner with its top edge clipped.
    ///
    /// Rather than fight AppKit's positioning, dismiss the popover as soon as the
    /// anchor stops being a valid thing to point at.
    private func beginTrackingAnchor(_ button: NSStatusBarButton) {
        endTrackingAnchor()

        guard let anchorWindow = button.window else { return }
        anchorOrigin = anchorWindow.frame.origin

        let center = NotificationCenter.default

        // The menu bar retracting moves the status item's window.
        anchorObservers.append(
            center.addObserver(forName: NSWindow.didMoveNotification,
                               object: anchorWindow,
                               queue: .main) { [weak self] _ in
                self?.closeIfAnchorInvalid(anchorWindow)
            }
        )

        // Display or Space changes can also relocate the anchor.
        anchorObservers.append(
            center.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                               object: nil,
                               queue: .main) { [weak self] _ in
                self?.closeIfAnchorInvalid(anchorWindow)
            }
        )

        // Collapse when the user clicks anything outside the dashboard, the same way
        // clicking the menu bar icon again collapses it.
        //
        // NSPopover.behavior = .transient is supposed to do this, but the app runs as
        // .accessory: a click in another application is delivered to that application
        // and never reaches us, so the popover just sits there. A global monitor sees
        // those events. It deliberately does not fire for clicks inside our own
        // windows — global monitors only observe events routed to other apps — so
        // interacting with the dashboard itself won't dismiss it, and clicking the menu
        // bar icon still goes through togglePopover.
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            self?.dismissPopoverSoon()
        }
    }

    private func closeIfAnchorInvalid(_ anchorWindow: NSWindow) {
        guard popover.isShown else { return }

        // Only a *vertical* move means the menu bar itself retracted.
        //
        // The status item uses a fixed width so title changes do not resize its
        // menu-bar window. This also keeps the anchor stable while metrics update.
        // The title is still rewritten when a displayed value changes, but geometry
        // stays constant and does not trigger a new window-constraint transaction.
        // Comparing the full origin here closed the popover roughly once a second and
        // made the dashboard impossible to interact with.
        if let origin = anchorOrigin, abs(anchorWindow.frame.origin.y - origin.y) > 1 {
            dismissPopoverSoon()
            return
        }

        // Anchor left its screen entirely — nothing valid to point at. Deliberately
        // checks for *no* intersection rather than full containment, so a status item
        // that is merely clipped by a crowded menu bar doesn't dismiss the popover.
        if let screen = anchorWindow.screen, !screen.frame.intersects(anchorWindow.frame) {
            dismissPopoverSoon()
        }
    }

    /// Closes the popover on a later runloop pass rather than inline.
    ///
    /// Both triggers here are window-geometry notifications, which AppKit posts from
    /// inside a CoreAnimation transaction. Tearing the popover down synchronously at
    /// that point re-enters window animation teardown and can over-release
    /// `_NSWindowTransformAnimation`, which showed up as an EXC_BAD_ACCESS in
    /// `objc_release` under `CA::Context::commit_transaction`. Deferring lets the
    /// current transaction finish before the popover goes away.
    private func dismissPopoverSoon() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.popover.isShown else { return }
            self.popover.performClose(nil)
        }
    }

    private func endTrackingAnchor() {
        for observer in anchorObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        anchorObservers.removeAll()
        anchorOrigin = nil

        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }

    // MARK: - Widget refresh

    // WidgetKit widgets are snapshots, not live views. Each app-driven reload wakes
    // the extension, and getTimeline() samples CPU over a 0.4-second interval before
    // rendering. A short cadence keeps chronod and CoreAnimation active continuously,
    // which can drive WindowServer CPU and invalid-window churn in the menu-bar scene.
    // Keep automatic refresh well below the dashboard's 2-second metrics cadence.
    // Users can still use "Refresh Now" for an explicit update.
    private static let widgetReloadInterval: TimeInterval = 30

    /// Pushes a timeline reload to the desktop widget so it tracks the dashboard.
    ///
    /// The widget samples its own data, but left alone it only refreshes on the cadence
    /// WidgetKit grants it — far slower than the app's sampling, and its timeline policy
    /// is only a request, not a guarantee. While the app is running we can drive reloads
    /// so the widget stays close to live.
    ///
    /// Throttled deliberately: WidgetKit budgets reloads per extension and starts
    /// dropping them when one is too chatty, so reloading on every metrics tick would
    /// make the widget update *less* often, not more.
    private func refreshWidgetsIfDue() {
        let now = Date()
        guard now.timeIntervalSince(lastWidgetReload) >= Self.widgetReloadInterval else { return }
        lastWidgetReload = now
        WidgetCenter.shared.reloadAllTimelines()
    }

    // MARK: - NSPopoverDelegate

    func popoverDidClose(_ notification: Notification) {
        endTrackingAnchor()
        // Release the SwiftUI graph while hidden. It will be recreated on next open.
        popover.contentViewController = nil
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        // Drop the reference so the next "Settings…" builds a fresh window rather
        // than trying to reuse a closed one. Covers both Done and the close button.
        if (notification.object as? NSWindow) === settingsWin {
            settingsWin = nil
        }
    }

    func showContextMenu() {
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: L10n.string("menu.openDashboard"),
                                action: #selector(openPopover), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: L10n.string("menu.settings"),
                                action: #selector(openSettings), keyEquivalent: ","))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: L10n.string("menu.quit"),
                                action: #selector(NSApp.terminate(_:)), keyEquivalent: "q"))
        statusItem?.menu = menu
        statusItem?.button?.performClick(nil)
        statusItem?.menu = nil
    }

    @objc func openPopover() {
        if let btn = statusItem?.button { togglePopover(btn) }
    }

    // MARK: - Welcome window

    func showWelcomeWindow() {
        let win = NSWindow(
            contentRect:  NSRect(x: 0, y: 0, width: 480, height: 420),
            styleMask:    [.titled, .closable, .fullSizeContentView],
            backing:      .buffered,
            defer:        false
        )
        win.titlebarAppearsTransparent  = true
        win.titleVisibility             = .hidden
        win.isMovableByWindowBackground = true
        win.backgroundColor             = .windowBackgroundColor
        win.contentViewController       = NSHostingController(
            rootView: LocalizationRoot { WelcomeView() }
        )
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        welcomeWin = win
    }

    // MARK: - Settings window

    @objc func openSettings() {
        // Reuse the existing window instead of stacking a new one on every invocation.
        if let existing = settingsWin {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let win = NSWindow(
            contentRect:  NSRect(x: 0, y: 0, width: 400, height: 560),
            styleMask:    [.titled, .closable, .fullSizeContentView],
            backing:      .buffered,
            defer:        false
        )
        win.title                      = L10n.string("window.settings.title")
        win.titlebarAppearsTransparent = true
        // Adaptive so the window tracks the chosen appearance (#14) rather than
        // being pinned to a dark hex value.
        win.backgroundColor            = .windowBackgroundColor
        win.isReleasedWhenClosed       = false

        // SettingsSheet drives dismissal through its isPresented binding. As a
        // standalone window this used to be passed .constant(true), which is
        // read-only — so tapping Done wrote to nothing and the window never closed.
        // Back the binding with an actual close, weakly so the window and its
        // content view don't retain each other.
        let dismiss = Binding<Bool>(
            get: { true },
            set: { [weak win] shouldPresent in
                if !shouldPresent { win?.performClose(nil) }
            }
        )

        // No preferredColorScheme override — SettingsSheet applies the user's
        // Automatic/Light/Dark choice itself.
        win.contentViewController = NSHostingController(
            rootView: LocalizationRoot {
                SettingsSheet(isPresented: dismiss)
            }
        )
        win.delegate = self
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        settingsWin = win
    }
}

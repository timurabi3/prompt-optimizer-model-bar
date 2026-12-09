import AppKit
import ApplicationServices
import CoreGraphics
import CodexModelBarCore
import CodexNativeControls

/// Follows every Codex task window so each one's bar can stay glued underneath it.
///
/// Uses Accessibility to identify task windows and CoreGraphics to follow their
/// bounds without walking Codex's web content. Two cadences:
///  - **Slow scan (1 s + on app activation or a Codex window change):** lists every
///    on-screen window, picks Codex's main window and its other task windows,
///    ignoring computer-use previews even when they are large.
///  - **Fast follow (30 Hz):** re-reads the task windows and known Agent Flow
///    panels, avoiding a full list while any of them is dragged.
///
/// Publishes a `Snapshot` whenever something the bar cares about changes.
final class CodexWindowTracker {
    /// One on-screen Codex task window; each gets its own bar (Ethan, 2026-11-08: "Want a bar per window", Claude session 1b5d58ef).
    struct TaskWindow: Equatable {
        let id: CGWindowID
        var bounds: CGRect // Top-left coordinates, the space CoreGraphics and Accessibility share: matches a watcher reading to this window and finds its AX element for a raise.
        var frame: CGRect // Cocoa coordinates, for placing its bar.
        var isMostlyCovered: Bool // Updated by the full scan, the only read of front-to-back order. Any normal window counts, so a bar never floats over Chrome covering an idle Codex window.
    }

    /// One more host app's windows, for the apps added after the original three (Antigravity, zCode).
    struct HostWindows: Equatable {
        var pid: pid_t?
        var windowFrame: CGRect?
        var isFrontmost = false
        var taskWindows: [TaskWindow] = []
        var focusedWindowID: CGWindowID?

        var showsWindow: Bool { pid != nil && (windowFrame != nil || !taskWindows.isEmpty) }
    }

    /// Hosts tracked through `Snapshot.additionalHosts`, in the order they win the foreground tie-break.
    static let additionalHostApps: [TargetHostApp] = [.antigravity, .zcode]

    struct Snapshot: Equatable {
        /// Codex's running app, when it is running.
        var codexPID: pid_t?
        /// Tracked window frame in Cocoa coordinates; nil when no usable window is on screen.
        var windowFrame: CGRect?
        /// True when Codex is the active app; Flow can keep the toolbar visible while it owns focus.
        var codexIsFrontmost: Bool
        var toolbarContextIsActive = false
        var agentFlowPanelFrames: [CGRect] = [] // Keep Ethan’s “claude bar” (this model toolbar) clear of Agent Flow’s floating “flow bar”.
        /// Every Codex task window on screen, frontmost first.
        var taskWindows: [TaskWindow] = []
        /// The task window Codex has focused, whose bar reports Agentic Mouse actions.
        var focusedWindowID: CGWindowID?

        /// Running Claude Desktop app (Claude Code interface), if any.
        var claudePID: pid_t? = nil
        var claudeWindowFrame: CGRect? = nil
        var claudeIsFrontmost: Bool = false
        var claudeTaskWindows: [TaskWindow] = []
        var claudeFocusedWindowID: CGWindowID? = nil

        /// Running Antigravity IDE app, if any.
        var antigravityPID: pid_t? = nil
        var antigravityWindowFrame: CGRect? = nil
        var antigravityIsFrontmost: Bool = false
        var antigravityTaskWindows: [TaskWindow] = []
        var antigravityFocusedWindowID: CGWindowID? = nil

        /// Antigravity and zCode, keyed by host.
        var additionalHosts: [TargetHostApp: HostWindows] = [:]

        var activeHost: TargetHostApp = .codex

        var activePID: pid_t? {
            switch activeHost {
            case .codex: return codexPID
            case .claudeDesktop: return claudePID
            case .antigravityIDE: return antigravityPID
            case .antigravity, .zcode: return additionalHosts[activeHost]?.pid
            }
        }
        var activeIsFrontmost: Bool {
            switch activeHost {
            case .codex: return codexIsFrontmost
            case .claudeDesktop: return claudeIsFrontmost
            case .antigravityIDE: return antigravityIsFrontmost
            case .antigravity, .zcode: return additionalHosts[activeHost]?.isFrontmost ?? false
            }
        }
        var activeWindowFrame: CGRect? {
            switch activeHost {
            case .codex: return windowFrame
            case .claudeDesktop: return claudeWindowFrame
            case .antigravityIDE: return antigravityWindowFrame
            case .antigravity, .zcode: return additionalHosts[activeHost]?.windowFrame
            }
        }
        var activeTaskWindows: [TaskWindow] {
            switch activeHost {
            case .codex: return taskWindows
            case .claudeDesktop: return claudeTaskWindows
            case .antigravityIDE: return antigravityTaskWindows
            case .antigravity, .zcode: return additionalHosts[activeHost]?.taskWindows ?? []
            }
        }
        var activeFocusedWindowID: CGWindowID? {
            switch activeHost {
            case .codex: return focusedWindowID
            case .claudeDesktop: return claudeFocusedWindowID
            case .antigravityIDE: return antigravityFocusedWindowID
            case .antigravity, .zcode: return additionalHosts[activeHost]?.focusedWindowID
            }
        }

        var shouldShowToolbar: Bool {
            switch activeHost {
            case .codex:
                return codexPID != nil && (windowFrame != nil || !taskWindows.isEmpty) && (codexIsFrontmost || toolbarContextIsActive) // Keep Codex's Flow/accessory focus handoff visible, but do not float over unrelated work just because mirrored HUDs exist (task 01a0d315-7d5e-7be0-bc08-80626ca0729b).
            case .claudeDesktop:
                return claudePID != nil && (claudeWindowFrame != nil || !claudeTaskWindows.isEmpty) && (claudeIsFrontmost || toolbarContextIsActive)
            case .antigravityIDE:
                return antigravityPID != nil && (antigravityWindowFrame != nil || !antigravityTaskWindows.isEmpty) && (antigravityIsFrontmost || toolbarContextIsActive)
            case .antigravity, .zcode:
                guard let host = additionalHosts[activeHost] else { return false }
                return host.showsWindow && (host.isFrontmost || toolbarContextIsActive)
            }
        }

        /// Keep Flow or our accessory in the active desktop app's context only until another ordinary app takes focus.
        mutating func updateForeground(pid: pid_t?, isCompanion: Bool, lastDirectApplicationPID: inout pid_t?) {
            if !isCompanion { lastDirectApplicationPID = pid }
            codexIsFrontmost = codexPID != nil && pid == codexPID
            claudeIsFrontmost = claudePID != nil && pid == claudePID
            antigravityIsFrontmost = antigravityPID != nil && pid == antigravityPID
            for host in CodexWindowTracker.additionalHostApps {
                guard var state = additionalHosts[host] else { continue }
                state.isFrontmost = state.pid != nil && state.pid == pid
                additionalHosts[host] = state
            }

            if codexIsFrontmost {
                activeHost = .codex
            } else if claudeIsFrontmost {
                activeHost = .claudeDesktop
            } else if antigravityIsFrontmost {
                activeHost = .antigravityIDE
            } else if let frontmost = CodexWindowTracker.additionalHostApps.first(where: { additionalHosts[$0]?.isFrontmost == true }) {
                activeHost = frontmost
            } else if let claudePID, lastDirectApplicationPID == claudePID {
                activeHost = .claudeDesktop
            } else if let antigravityPID, lastDirectApplicationPID == antigravityPID {
                activeHost = .antigravityIDE
            } else if let recent = CodexWindowTracker.additionalHostApps.first(where: {
                additionalHosts[$0]?.pid != nil && additionalHosts[$0]?.pid == lastDirectApplicationPID
            }) {
                activeHost = recent
            } else {
                activeHost = .codex
            }

            let targetPID = activePID
            let targetFrontmost = activeIsFrontmost
            toolbarContextIsActive = targetPID != nil && lastDirectApplicationPID == targetPID && (targetFrontmost || isCompanion)
        }

        /// Move beside Flow only when one of its visible surfaces covers the normal strip.
        func agentFlowHUDFrame(overlapping toolbarFrame: CGRect) -> CGRect? {
            agentFlowPanelFrames.filter { $0.intersects(toolbarFrame) }
                .max { $0.width * $0.height < $1.width * $1.height } // A distant or mirrored HUD must not move a bar the user can already see (task 01a0d315-7d5e-7be0-bc08-80626ca0729b).
        }

        /// The task window an Accessibility read came from. Frontmost first: two windows only share a frame when one hides the other.
        func taskWindow(matching bounds: CGRect) -> TaskWindow? {
            activeTaskWindows.first { CodexWindowTracker.sameFrame($0.bounds, bounds) }
                ?? taskWindows.first { CodexWindowTracker.sameFrame($0.bounds, bounds) }
        }
    }

    var onChange: ((Snapshot) -> Void)?
    /// Hosts the user turned the prompt bar off for are left alone: not scanned, and reported as not running.
    var isHostEnabled: (TargetHostApp) -> Bool = { _ in true }
    var onStaleAXTrustDetected: ((TargetHostApp) -> Void)?
    private(set) var snapshot = Snapshot(codexPID: nil, windowFrame: nil, codexIsFrontmost: false)

    private var trackedWindowID: CGWindowID?
    private var trackedClaudeWindowID: CGWindowID?
    private var trackedAntigravityWindowID: CGWindowID?
    private var lastKnownCodexPID: pid_t?
    private var lastKnownClaudePID: pid_t?
    private var lastKnownAntigravityPID: pid_t?
    private var lastClaudeScanDiagnostic = ""
    private var lastAntigravityScanDiagnostic = ""
    private var trackedExtraWindowIDs: [TargetHostApp: CGWindowID] = [:]
    private var lastKnownExtraPIDs: [TargetHostApp: pid_t] = [:]
    private var lastExtraScanDiagnostics: [TargetHostApp: String] = [:]
    private var extraAXAPIDisabledCounts: [TargetHostApp: Int] = [:]
    private var claudeAXAPIDisabledCount = 0
    private var codexAXAPIDisabledCount = 0
    private var antigravityAXAPIDisabledCount = 0
    private var agentFlowPanelWindowIDs: [CGWindowID] = []
    private var fastTimer: Timer?
    private var slowTimer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var scanInFlight = false
    private var lastDirectApplicationPID: pid_t?

    /// Minimum size for a window to count as the Codex or Claude main window.
    private let minimumSize = CGSize(width: 480, height: 360)

    func start() {
        // Re-evaluate immediately when apps activate/launch/quit instead of waiting
        // for the next slow tick, so the bar appears/disappears without lag.
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification,
                     NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.activeSpaceDidChangeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.followTrackedWindow() // Remember each activation even if a quick Codex → Chrome → Flow sequence fits between follow ticks.
                self?.fullScan()
            })
        }
        slowTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in self?.fullScan() }
        fastTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in self?.followTrackedWindow() }
        // `.common` keeps the timers firing while a menu (our right-click menu) is open.
        [slowTimer, fastTimer].forEach { RunLoop.main.add($0!, forMode: .common) }
        fullScan()
    }

    /// The running Codex app, if any.
    var codexApp: NSRunningApplication? {
        if let app = resolveRunningApp(bundleID: AppInfo.codexBundleID, cachedPID: lastKnownCodexPID) {
            lastKnownCodexPID = app.processIdentifier
            return app
        }
        if let pid = snapshot.codexPID,
           let previous = NSRunningApplication(processIdentifier: pid),
           !previous.isTerminated, previous.bundleIdentifier == AppInfo.codexBundleID {
            lastKnownCodexPID = pid
            return previous
        }
        return nil
    }

    /// The running Claude Desktop app, if any.
    var claudeApp: NSRunningApplication? {
        if let app = resolveRunningApp(bundleID: AppInfo.claudeBundleID, cachedPID: lastKnownClaudePID) {
            lastKnownClaudePID = app.processIdentifier
            return app
        }
        if let pid = snapshot.claudePID,
           let previous = NSRunningApplication(processIdentifier: pid),
           !previous.isTerminated, previous.bundleIdentifier == AppInfo.claudeBundleID {
            lastKnownClaudePID = pid
            return previous
        }
        return nil
    }

    /// The running Antigravity IDE app, if any.
    var antigravityApp: NSRunningApplication? {
        for bundleID in AppInfo.antigravityBundleIDs {
            if let app = resolveRunningApp(bundleID: bundleID, cachedPID: lastKnownAntigravityPID) {
                lastKnownAntigravityPID = app.processIdentifier
                return app
            }
        }
        if let pid = snapshot.antigravityPID,
           let previous = NSRunningApplication(processIdentifier: pid),
           !previous.isTerminated,
           let bid = previous.bundleIdentifier,
           AppInfo.antigravityBundleIDs.contains(bid) {
            lastKnownAntigravityPID = pid
            return previous
        }
        return nil
    }

    /// The running Antigravity (not the IDE) or zCode app, if any.
    func additionalApp(for host: TargetHostApp) -> NSRunningApplication? {
        guard Self.additionalHostApps.contains(host) else { return nil }
        for bundleID in host.bundleIDs {
            if let app = resolveRunningApp(bundleID: bundleID, cachedPID: lastKnownExtraPIDs[host]) {
                lastKnownExtraPIDs[host] = app.processIdentifier
                return app
            }
        }
        if let pid = snapshot.additionalHosts[host]?.pid,
           let previous = NSRunningApplication(processIdentifier: pid),
           !previous.isTerminated,
           let bid = previous.bundleIdentifier,
           host.bundleIDs.contains(bid) {
            lastKnownExtraPIDs[host] = pid
            return previous
        }
        return nil
    }

    var antigravityStandaloneApp: NSRunningApplication? { additionalApp(for: .antigravity) }
    var zcodeApp: NSRunningApplication? { additionalApp(for: .zcode) }

    private func resolveRunningApp(bundleID: String, cachedPID: pid_t?) -> NSRunningApplication? {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .first(where: { !$0.isTerminated }) {
            return app
        }
        if let app = NSWorkspace.shared.runningApplications
            .first(where: { $0.bundleIdentifier == bundleID && !$0.isTerminated }) {
            return app
        }
        if let pid = cachedPID,
           let previous = NSRunningApplication(processIdentifier: pid),
           !previous.isTerminated, previous.bundleIdentifier == bundleID {
            Log.info("app-discovery enumeration-miss bundle=\(bundleID) retained-pid=\(pid)")
            return previous
        }
        return nil
    }

    func runningApp(for host: TargetHostApp) -> NSRunningApplication? {
        switch host {
        case .codex: return codexApp
        case .claudeDesktop: return claudeApp
        case .antigravityIDE: return antigravityApp
        case .antigravity, .zcode: return additionalApp(for: host)
        }
    }

    // MARK: - Scanning

    /// Full window-list scan: choose the Codex, Claude Code, and Antigravity IDE windows to follow.
    func fullScan() {
        guard !scanInFlight else { return }
        let codex = enabledApp(.codex)
        let claude = enabledApp(.claudeDesktop)
        let antigravity = enabledApp(.antigravityIDE)
        var extraApps: [TargetHostApp: NSRunningApplication] = [:]
        for host in Self.additionalHostApps {
            if let app = enabledApp(host) { extraApps[host] = app }
        }
        if codex == nil && claude == nil && antigravity == nil && extraApps.isEmpty {
            if let previousPID = snapshot.codexPID { Log.info("codex-discovery no-live-app previous-pid=\(previousPID)") }
            trackedWindowID = nil
            trackedClaudeWindowID = nil
            trackedAntigravityWindowID = nil
            trackedExtraWindowIDs = [:]
            var empty = Snapshot(codexPID: nil, windowFrame: nil, codexIsFrontmost: false)
            updateForeground(in: &empty)
            publish(empty)
            return
        }
        let codexPID = codex?.processIdentifier
        let claudePID = claude?.processIdentifier
        let antigravityPID = antigravity?.processIdentifier
        let extraPIDs = extraApps.mapValues(\.processIdentifier)
        let agentFlowPIDs = Set(NSRunningApplication.runningApplications(withBundleIdentifier: AppInfo.agentFlowBundleID)
            .map(\.processIdentifier))
        scanInFlight = true
        AX.queue.async { [weak self] in
            let needsMainWindow = AX.isTrusted
            var codexMainFrame: CGRect?
            var codexStandardFrames: [CGRect] = []
            var codexAXErr: AXError = .success
            if needsMainWindow, let codexPID {
                let codexAppAX = AXUIElementCreateApplication(codexPID)
                var rawMain: AnyObject?
                codexAXErr = AXUIElementCopyAttributeValue(codexAppAX, kAXMainWindowAttribute as CFString, &rawMain)
                let mainWindow: AXUIElement? = (codexAXErr == .success)
                    ? rawMain.flatMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil }
                    : nil
                codexMainFrame = mainWindow.flatMap(Self.axFrame)
                codexStandardFrames = Self.standardWindowFrames(pid: codexPID)
            }

            var claudeMainFrame: CGRect?
            var claudeCodeFrames: [CGRect] = []
            var claudeAXErr: AXError = .success
            var claudeAXWinCount = 0
            var claudeStdWinCount = 0
            var claudeScanReason = needsMainWindow ? "no-pid" : "untrusted"
            if needsMainWindow, let claudePID {
                let axApp = AXUIElementCreateApplication(claudePID)
                AX.enableWebAccessibility(pid: claudePID)
                let mainWindow: AXUIElement? = AX.attribute(axApp, kAXMainWindowAttribute)
                var rawWins: AnyObject?
                claudeAXErr = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &rawWins)
                if claudeAXErr == .apiDisabled {
                    claudeScanReason = "ax-api-disabled-stale-session"
                } else {
                    let allAXWindows = (rawWins as? [AXUIElement]) ?? []
                    claudeAXWinCount = allAXWindows.count
                    let standardClaudeWindows = allAXWindows.filter {
                        AX.string($0, kAXSubroleAttribute) == kAXStandardWindowSubrole as String
                    }
                    claudeStdWinCount = standardClaudeWindows.count
                    var reasons: [String] = []
                    for win in standardClaudeWindows {
                        let diag = ClaudeDesktopUI.claudeCodeCheckDiagnostic(win)
                        reasons.append(diag.reason)
                        if diag.isCode, let f = Self.axFrame(win) { claudeCodeFrames.append(f) }
                    }
                    claudeScanReason = reasons.isEmpty ? "no-std-wins" : reasons.joined(separator: ",")
                    if let mainWindow, let frame = Self.axFrame(mainWindow),
                       claudeCodeFrames.contains(where: { Self.sameFrame($0, frame) }) {
                        claudeMainFrame = frame
                    } else {
                        claudeMainFrame = claudeCodeFrames.first
                    }
                }
            }

            var antigravityMainFrame: CGRect?
            var antigravityFrames: [CGRect] = []
            var antigravityAXErr: AXError = .success
            var antigravityAXWinCount = 0
            var antigravityStdWinCount = 0
            var antigravityReason = needsMainWindow ? "no-pid" : "untrusted"
            if needsMainWindow, let antigravityPID {
                let axApp = AXUIElementCreateApplication(antigravityPID)
                AX.enableWebAccessibility(pid: antigravityPID)
                let mainWindow: AXUIElement? = AX.attribute(axApp, kAXMainWindowAttribute)
                var rawWins: AnyObject?
                antigravityAXErr = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &rawWins)
                if antigravityAXErr == .apiDisabled {
                    antigravityReason = "ax-api-disabled-stale-session"
                } else {
                    let allAXWindows = (rawWins as? [AXUIElement]) ?? []
                    antigravityAXWinCount = allAXWindows.count
                    let stdWindows = allAXWindows.filter {
                        AX.string($0, kAXSubroleAttribute) == kAXStandardWindowSubrole as String
                    }
                    antigravityStdWinCount = stdWindows.count
                    var reasons: [String] = []
                    for win in stdWindows {
                        let located = AntigravityIDEUI.locate(in: win, host: .antigravityIDE)
                        if located.composer != nil || located.modelButton != nil {
                            if let f = Self.axFrame(win) { antigravityFrames.append(f) }
                            reasons.append("agent-ready")
                        } else if let f = Self.axFrame(win) {
                            // Still follow single main IDE window cleanly if Agent sidebar isn't expanded yet.
                            antigravityFrames.append(f)
                            reasons.append("ide-window")
                        }
                    }
                    antigravityReason = reasons.isEmpty ? "no-std-wins" : reasons.joined(separator: ",")
                    if let mainWindow, let frame = Self.axFrame(mainWindow),
                       antigravityFrames.contains(where: { Self.sameFrame($0, frame) }) {
                        antigravityMainFrame = frame
                    } else {
                        antigravityMainFrame = antigravityFrames.first
                    }
                }
            }

            var extraScans: [TargetHostApp: ExtraHostScan] = [:]
            for (host, pid) in extraPIDs {
                extraScans[host] = Self.scanExtraHost(host, pid: pid, needsMainWindow: needsMainWindow)
            }

            let infos = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] ?? []
            DispatchQueue.main.async {
                guard let self else { return }
                self.scanInFlight = false
                guard self.enabledApp(.codex)?.processIdentifier == codexPID
                    && self.enabledApp(.claudeDesktop)?.processIdentifier == claudePID
                    && self.enabledApp(.antigravityIDE)?.processIdentifier == antigravityPID
                    && Self.additionalHostApps.allSatisfy({ self.enabledApp($0)?.processIdentifier == extraPIDs[$0] }) else {
                    self.fullScan()
                    return
                }

                if needsMainWindow && antigravityPID != nil && antigravityAXErr == .apiDisabled {
                    self.antigravityAXAPIDisabledCount += 1
                    if self.antigravityAXAPIDisabledCount == 2 {
                        self.onStaleAXTrustDetected?(.antigravityIDE)
                    }
                } else {
                    self.antigravityAXAPIDisabledCount = 0
                }

                if needsMainWindow && codexPID != nil && codexAXErr == .apiDisabled {
                    self.codexAXAPIDisabledCount += 1
                    if self.codexAXAPIDisabledCount == 2 {
                        self.onStaleAXTrustDetected?(.codex)
                    }
                } else {
                    self.codexAXAPIDisabledCount = 0
                }

                if needsMainWindow && claudePID != nil && claudeAXErr == .apiDisabled {
                    self.claudeAXAPIDisabledCount += 1
                    if self.claudeAXAPIDisabledCount == 2 {
                        self.onStaleAXTrustDetected?(.claudeDesktop)
                    }
                } else {
                    self.claudeAXAPIDisabledCount = 0
                }

                let chosenCodex = codexPID.flatMap { pid in
                    Self.chooseWindow(in: infos, pid: pid, mainFrame: codexMainFrame,
                                      needsMainWindow: needsMainWindow, minimumSize: self.minimumSize,
                                      previousWindowID: self.trackedWindowID)
                }
                if self.trackedWindowID != chosenCodex?.0 {
                    Log.info("window-anchor host=codex id=\(chosenCodex.map { String($0.0) } ?? "none") source=\(needsMainWindow ? "ax-main-window-or-last-visible" : "permission-setup")")
                }
                self.trackedWindowID = chosenCodex?.0

                let panels = Self.agentFlowPanels(in: infos, pids: agentFlowPIDs)
                self.agentFlowPanelWindowIDs = panels.map { $0.0 }

                let codexWindows = codexPID.map { pid in
                    Self.taskWindows(in: infos, pid: pid, standardWindowFrames: codexStandardFrames,
                                     chosenWindowID: chosenCodex?.0,
                                     previousWindowIDs: needsMainWindow ? Set(self.snapshot.taskWindows.map(\.id)) : [],
                                     minimumSize: self.minimumSize)
                } ?? []

                let chosenClaude: (CGWindowID, CGRect)?
                let claudeWindows: [TaskWindow]
                if let claudePID {
                    if needsMainWindow && claudeCodeFrames.isEmpty {
                        chosenClaude = nil
                        claudeWindows = []
                    } else {
                        chosenClaude = Self.chooseWindow(in: infos, pid: claudePID, mainFrame: claudeMainFrame,
                                                         needsMainWindow: needsMainWindow, minimumSize: self.minimumSize,
                                                         previousWindowID: self.trackedClaudeWindowID)
                        claudeWindows = Self.taskWindows(in: infos, pid: claudePID, standardWindowFrames: claudeCodeFrames,
                                                         chosenWindowID: chosenClaude?.0,
                                                         previousWindowIDs: needsMainWindow ? Set(self.snapshot.claudeTaskWindows.map(\.id)) : [],
                                                         minimumSize: self.minimumSize)
                    }
                } else {
                    chosenClaude = nil
                    claudeWindows = []
                }
                let claudeCGWins = claudePID.map { pid in
                    infos.filter { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }.count
                } ?? 0
                let claudeScanDiag = "claude-scan trusted=\(needsMainWindow) pid=\(claudePID.map(String.init) ?? "none") axErr=\(claudeAXErr.rawValue) axWins=\(claudeAXWinCount) stdWins=\(claudeStdWinCount) codeFrames=\(claudeCodeFrames.count) cgWins=\(claudeCGWins) chosen=\(chosenClaude.map { String($0.0) } ?? "none") reason=\(claudeScanReason)"
                if self.lastClaudeScanDiagnostic != claudeScanDiag {
                    self.lastClaudeScanDiagnostic = claudeScanDiag
                    Log.info(claudeScanDiag)
                }
                if self.trackedClaudeWindowID != chosenClaude?.0 {
                    Log.info("window-anchor host=claude id=\(chosenClaude.map { String($0.0) } ?? "none")")
                }
                self.trackedClaudeWindowID = chosenClaude?.0

                let chosenAntigravity: (CGWindowID, CGRect)?
                let antigravityWindows: [TaskWindow]
                if let antigravityPID {
                    if needsMainWindow && antigravityFrames.isEmpty {
                        chosenAntigravity = nil
                        antigravityWindows = []
                    } else {
                        chosenAntigravity = Self.chooseWindow(in: infos, pid: antigravityPID, mainFrame: antigravityMainFrame,
                                                              needsMainWindow: needsMainWindow, minimumSize: self.minimumSize,
                                                              previousWindowID: self.trackedAntigravityWindowID)
                        antigravityWindows = Self.taskWindows(in: infos, pid: antigravityPID, standardWindowFrames: antigravityFrames,
                                                              chosenWindowID: chosenAntigravity?.0,
                                                              previousWindowIDs: needsMainWindow ? Set(self.snapshot.antigravityTaskWindows.map(\.id)) : [],
                                                              minimumSize: self.minimumSize)
                    }
                } else {
                    chosenAntigravity = nil
                    antigravityWindows = []
                }
                let antigravityCGWins = antigravityPID.map { pid in
                    infos.filter { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }.count
                } ?? 0
                let antigravityDiag = "antigravity-scan trusted=\(needsMainWindow) pid=\(antigravityPID.map(String.init) ?? "none") axErr=\(antigravityAXErr.rawValue) axWins=\(antigravityAXWinCount) stdWins=\(antigravityStdWinCount) agentFrames=\(antigravityFrames.count) cgWins=\(antigravityCGWins) chosen=\(chosenAntigravity.map { String($0.0) } ?? "none") reason=\(antigravityReason)"
                if self.lastAntigravityScanDiagnostic != antigravityDiag {
                    self.lastAntigravityScanDiagnostic = antigravityDiag
                    Log.info(antigravityDiag)
                }
                if self.trackedAntigravityWindowID != chosenAntigravity?.0 {
                    Log.info("window-anchor host=antigravity id=\(chosenAntigravity.map { String($0.0) } ?? "none")")
                }
                self.trackedAntigravityWindowID = chosenAntigravity?.0

                var extras: [TargetHostApp: HostWindows] = [:]
                for host in Self.additionalHostApps {
                    guard let pid = extraPIDs[host], let scan = extraScans[host] else {
                        self.trackedExtraWindowIDs[host] = nil
                        self.extraAXAPIDisabledCounts[host] = 0
                        continue
                    }
                    if needsMainWindow && scan.axErr == .apiDisabled {
                        self.extraAXAPIDisabledCounts[host, default: 0] += 1
                        if self.extraAXAPIDisabledCounts[host] == 2 { self.onStaleAXTrustDetected?(host) }
                    } else {
                        self.extraAXAPIDisabledCounts[host] = 0
                    }
                    let chosen: (CGWindowID, CGRect)?
                    let windows: [TaskWindow]
                    if needsMainWindow && scan.frames.isEmpty {
                        chosen = nil
                        windows = []
                    } else {
                        chosen = Self.chooseWindow(in: infos, pid: pid, mainFrame: scan.mainFrame,
                                                   needsMainWindow: needsMainWindow, minimumSize: self.minimumSize,
                                                   previousWindowID: self.trackedExtraWindowIDs[host])
                        windows = Self.taskWindows(in: infos, pid: pid, standardWindowFrames: scan.frames,
                                                   chosenWindowID: chosen?.0,
                                                   previousWindowIDs: needsMainWindow ? Set((self.snapshot.additionalHosts[host]?.taskWindows ?? []).map(\.id)) : [],
                                                   minimumSize: self.minimumSize)
                    }
                    let diag = "\(host.rawValue)-scan trusted=\(needsMainWindow) pid=\(pid) axErr=\(scan.axErr.rawValue) axWins=\(scan.axWinCount) stdWins=\(scan.stdWinCount) frames=\(scan.frames.count) chosen=\(chosen.map { String($0.0) } ?? "none") reason=\(scan.reason)"
                    if self.lastExtraScanDiagnostics[host] != diag {
                        self.lastExtraScanDiagnostics[host] = diag
                        Log.info(diag)
                    }
                    if self.trackedExtraWindowIDs[host] != chosen?.0 {
                        Log.info("window-anchor host=\(host.rawValue) id=\(chosen.map { String($0.0) } ?? "none")")
                    }
                    self.trackedExtraWindowIDs[host] = chosen?.0
                    extras[host] = HostWindows(pid: pid, windowFrame: chosen.map { Self.cocoa($0.1) },
                                               isFrontmost: false, taskWindows: windows, focusedWindowID: chosen?.0)
                }

                var next = Snapshot(codexPID: codexPID, windowFrame: chosenCodex.map { Self.cocoa($0.1) },
                                    codexIsFrontmost: false, agentFlowPanelFrames: panels.map { Self.cocoa($0.1) },
                                    taskWindows: codexWindows, focusedWindowID: chosenCodex?.0,
                                    claudePID: claudePID, claudeWindowFrame: chosenClaude.map { Self.cocoa($0.1) },
                                    claudeIsFrontmost: false, claudeTaskWindows: claudeWindows,
                                    claudeFocusedWindowID: chosenClaude?.0,
                                    antigravityPID: antigravityPID, antigravityWindowFrame: chosenAntigravity.map { Self.cocoa($0.1) },
                                    antigravityIsFrontmost: false, antigravityTaskWindows: antigravityWindows,
                                    antigravityFocusedWindowID: chosenAntigravity?.0,
                                    activeHost: .codex)
                next.additionalHosts = extras
                self.updateForeground(in: &next)
                self.publish(next)
            }
        }
    }

    private func enabledApp(_ host: TargetHostApp) -> NSRunningApplication? {
        isHostEnabled(host) ? runningApp(for: host) : nil
    }

    /// What one Accessibility read of an Antigravity or zCode app found.
    private struct ExtraHostScan {
        var mainFrame: CGRect?
        var frames: [CGRect] = []
        var axErr: AXError = .success
        var axWinCount = 0
        var stdWinCount = 0
        var reason: String
    }

    /// Lists the standard windows of Antigravity or zCode. A window without its agent composer yet (sidebar collapsed, a
    /// settings page) is still followed, so the bar stays attached while the app is being used. Call on `AX.queue`.
    private static func scanExtraHost(_ host: TargetHostApp, pid: pid_t, needsMainWindow: Bool) -> ExtraHostScan {
        var scan = ExtraHostScan(reason: needsMainWindow ? "no-pid" : "untrusted")
        guard needsMainWindow else { return scan }
        let axApp = AXUIElementCreateApplication(pid)
        AX.enableWebAccessibility(pid: pid, includeEnhancedUI: host.prefersEnhancedWebAccessibility)
        let mainWindow: AXUIElement? = AX.attribute(axApp, kAXMainWindowAttribute)
        var rawWins: AnyObject?
        scan.axErr = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &rawWins)
        if scan.axErr == .apiDisabled {
            scan.reason = "ax-api-disabled-stale-session"
            return scan
        }
        let allWindows = (rawWins as? [AXUIElement]) ?? []
        scan.axWinCount = allWindows.count
        let standard = allWindows.filter { AX.string($0, kAXSubroleAttribute) == kAXStandardWindowSubrole as String }
        scan.stdWinCount = standard.count
        var reasons: [String] = []
        for window in standard {
            guard let frame = axFrame(window) else { continue }
            scan.frames.append(frame)
            _ = AX.enableWebAccessibilityIfNeeded(pid: pid, window: window, preferEnhancedUI: host.prefersEnhancedWebAccessibility)
            let ready: Bool
            switch host {
            case .zcode:
                ready = ZCodeUI.locate(in: window).composer != nil
            default:
                let located = AntigravityIDEUI.locate(in: window, host: host)
                ready = located.composer != nil || located.modelButton != nil
            }
            reasons.append(ready ? "agent-ready" : "app-window")
        }
        scan.reason = reasons.isEmpty ? "no-std-wins" : reasons.joined(separator: ",")
        if let mainWindow, let frame = axFrame(mainWindow), scan.frames.contains(where: { sameFrame($0, frame) }) {
            scan.mainFrame = frame
        } else {
            scan.mainFrame = scan.frames.first
        }
        return scan
    }

    /// Agent Flow’s mini editor sits above floating level; its ordinary settings window is not an obstruction.
    static func agentFlowPanels(in infos: [[String: Any]], pids: Set<pid_t>) -> [(CGWindowID, CGRect)] {
        infos.compactMap { info in
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid),
                  let layer = info[kCGWindowLayer as String] as? Int, layer > NSWindow.Level.floating.rawValue,
                  (info[kCGWindowIsOnscreen as String] as? Bool) == true,
                  ((info[kCGWindowAlpha as String] as? Double) ?? 1) > 0.01,
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let frame = bounds(of: info), !frame.isEmpty else { return nil }
            return (id, frame)
        }
    }

    /// Finds the on-screen main task window; a large, frontmost preview is not a task window.
    static func chooseWindow(in infos: [[String: Any]], pid: pid_t, mainFrame: CGRect?,
                             needsMainWindow: Bool, minimumSize: CGSize = CGSize(width: 480, height: 360),
                             previousWindowID: CGWindowID? = nil) -> (CGWindowID, CGRect)? {
        var previousWindow: (CGWindowID, CGRect)?
        for info in infos {
            guard let (number, bounds) = candidate(info, pid: pid, minimumSize: minimumSize) else { continue }
            if number == previousWindowID, (info[kCGWindowIsOnscreen as String] as? Bool) == true {
                previousWindow = (number, bounds) // An AX lookup can briefly disappear while Flow starts; keep only the already identified, still-visible task window until its replacement is ready (task 01a0d315-7d5e-7be0-bc08-80626ca0729b).
            }
            if needsMainWindow { // Never fall back to a preview when a granted AX lookup temporarily fails.
                guard let mainFrame, sameFrame(bounds, mainFrame) else { continue }
            }
            return (number, bounds) // Before Accessibility is granted, retain the visible bar so its permission action remains reachable.
        }
        return previousWindow
    }

    /// Lists the windows that get a bar, frontmost first. Only an Accessibility standard window counts, so large computer-use previews get none.
    static func taskWindows(in infos: [[String: Any]], pid: pid_t, standardWindowFrames: [CGRect], chosenWindowID: CGWindowID?,
                            previousWindowIDs: Set<CGWindowID>, minimumSize: CGSize = CGSize(width: 480, height: 360)) -> [TaskWindow] {
        var windowsInFront: [CGRect] = []
        var taskWindows: [TaskWindow] = []
        for info in infos {
            guard (info[kCGWindowLayer as String] as? Int) == 0, ((info[kCGWindowAlpha as String] as? Double) ?? 1) > 0.01,
                  let bounds = Self.bounds(of: info) else { continue }
            defer { windowsInFront.append(bounds) }
            guard let (number, _) = candidate(info, pid: pid, minimumSize: minimumSize) else { continue }
            let isKnown = number == chosenWindowID // The main window always keeps its bar, as it did when it was the only one.
                || (previousWindowIDs.contains(number) && (info[kCGWindowIsOnscreen as String] as? Bool) == true) // A drag can separate the AX and CoreGraphics frames for a moment; keep the bar instead of flickering it, as `chooseWindow` does for the main window.
            guard isKnown || standardWindowFrames.contains(where: { sameFrame($0, bounds) }) else { continue }
            taskWindows.append(TaskWindow(id: number, bounds: bounds, frame: cocoa(bounds),
                                          isMostlyCovered: BarPlacement.isMostlyCovered(bounds, by: windowsInFront)))
        }
        return taskWindows
    }

    /// A normal-layer, visible Codex window large enough to be a task window.
    private static func candidate(_ info: [String: Any], pid: pid_t, minimumSize: CGSize) -> (CGWindowID, CGRect)? {
        guard (info[kCGWindowOwnerPID as String] as? pid_t) == pid,
              (info[kCGWindowLayer as String] as? Int) == 0,
              let number = info[kCGWindowNumber as String] as? CGWindowID,
              let bounds = Self.bounds(of: info),
              bounds.width >= minimumSize.width, bounds.height >= minimumSize.height,
              ((info[kCGWindowAlpha as String] as? Double) ?? 1) > 0.01
        else { return nil }
        return (number, bounds)
    }

    /// CoreGraphics and Accessibility round a window's frame differently, by up to two points.
    static func sameFrame(_ first: CGRect, _ second: CGRect) -> Bool {
        abs(first.minX - second.minX) <= 2 && abs(first.minY - second.minY) <= 2
            && abs(first.width - second.width) <= 2 && abs(first.height - second.height) <= 2
    }

    /// Frames of Codex's standard windows. This is one attribute list per second, not a walk of any chat's content.
    private static func standardWindowFrames(pid: pid_t) -> [CGRect] {
        let windows: [AXUIElement] = AX.attribute(AXUIElementCreateApplication(pid), kAXWindowsAttribute) ?? []
        return windows.filter { AX.string($0, kAXSubroleAttribute) == kAXStandardWindowSubrole as String }.compactMap(axFrame)
    }

    /// Makes one Codex window the focused one, so the switcher that runs next acts on its composer. Call on `AX.queue`.
    static func raise(windowAt bounds: CGRect, pid: pid_t) {
        let windows: [AXUIElement] = AX.attribute(AXUIElementCreateApplication(pid), kAXWindowsAttribute) ?? []
        guard let window = windows.first(where: { axFrame($0).map { sameFrame($0, bounds) } ?? false }),
              AX.focusedWindow(pid: pid).map({ !CFEqual($0, window) }) ?? true else { return }
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        CodexControlWait.until(timeout: 0.6) { AX.focusedWindow(pid: pid).map { CFEqual($0, window) } == true } // Readiness only: the action still goes ahead on timeout, because Ethan's rule is never to gate a send on verification (2026-10-29).
    }

    /// False once a window is closed; a window on another Space or minimised still exists and keeps its bar's last reading.
    static func windowExists(_ id: CGWindowID) -> Bool {
        !(CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]] ?? []).isEmpty
    }

    /// Cheap per-frame update of the task windows and known floating panels.
    private func followTrackedWindow() {
        var next = snapshot
        updateForeground(in: &next) // Foreground changes must not wait behind slow composer reads on AX.queue.

        var needsRescanExtra = false

        func updateList(_ list: [TaskWindow]) -> [TaskWindow] {
            list.compactMap { window in
                let infoList = CGWindowListCopyWindowInfo(.optionIncludingWindow, window.id) as? [[String: Any]] ?? []
                guard let info = infoList.first, (info[kCGWindowIsOnscreen as String] as? Bool) == true,
                      let bounds = Self.bounds(of: info) else { return nil }
                var followed = window
                followed.bounds = bounds
                followed.frame = Self.cocoa(bounds)
                return followed
            }
        }

        next.taskWindows = updateList(next.taskWindows)
        next.claudeTaskWindows = updateList(next.claudeTaskWindows)
        next.antigravityTaskWindows = updateList(next.antigravityTaskWindows)
        for host in Self.additionalHostApps {
            guard var state = next.additionalHosts[host] else { continue }
            state.taskWindows = updateList(state.taskWindows)
            if let id = trackedExtraWindowIDs[host] {
                if let tracked = state.taskWindows.first(where: { $0.id == id }) {
                    state.windowFrame = tracked.frame
                } else {
                    state.windowFrame = nil
                    needsRescanExtra = true
                }
            }
            next.additionalHosts[host] = state
        }

        var needsRescan = needsRescanExtra
        if let id = trackedWindowID {
            if let tracked = next.taskWindows.first(where: { $0.id == id }) {
                next.windowFrame = tracked.frame
            } else {
                next.windowFrame = nil
                needsRescan = true
            }
        }
        if let claudeID = trackedClaudeWindowID {
            if let tracked = next.claudeTaskWindows.first(where: { $0.id == claudeID }) {
                next.claudeWindowFrame = tracked.frame
            } else {
                next.claudeWindowFrame = nil
                needsRescan = true
            }
        }
        if let agID = trackedAntigravityWindowID {
            if let tracked = next.antigravityTaskWindows.first(where: { $0.id == agID }) {
                next.antigravityWindowFrame = tracked.frame
            } else {
                next.antigravityWindowFrame = nil
                needsRescan = true
            }
        }

        if needsRescan {
            publish(next)
            fullScan()
            return
        }

        next.agentFlowPanelFrames = agentFlowPanelWindowIDs.compactMap { id in
            let infos = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]] ?? []
            guard let info = infos.first,
                  (info[kCGWindowIsOnscreen as String] as? Bool) == true,
                  ((info[kCGWindowAlpha as String] as? Double) ?? 1) > 0.01,
                  let frame = Self.bounds(of: info) else { return nil }
            return Self.cocoa(frame)
        } // Reuse the existing follow timer and known IDs; no new window-list scan or Agent Flow input reads.
        publish(next)
    }

    private func updateForeground(in next: inout Snapshot) {
        let frontmost = NSWorkspace.shared.frontmostApplication
        next.updateForeground(pid: frontmost?.processIdentifier,
                              isCompanion: frontmost?.bundleIdentifier == AppInfo.agentFlowBundleID || frontmost?.processIdentifier == ProcessInfo.processInfo.processIdentifier,
                              lastDirectApplicationPID: &lastDirectApplicationPID)
    }

    private func publish(_ next: Snapshot) {
        guard next != snapshot else { return }
        snapshot = next
        onChange?(next)
    }

    // MARK: - Geometry helpers

    static func axFrame(_ window: AXUIElement) -> CGRect? {
        guard let position: AXValue = AX.attribute(window, kAXPositionAttribute),
              let size: AXValue = AX.attribute(window, kAXSizeAttribute) else { return nil }
        var origin = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(position, .cgPoint, &origin), AXValueGetValue(size, .cgSize, &dimensions) else { return nil }
        return CGRect(origin: origin, size: dimensions)
    }

    private static func bounds(of info: [String: Any]) -> CGRect? {
        guard let dict = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: dict)
    }

    /// CG bounds (top-left origin) → Cocoa frame (bottom-left origin of the primary screen).
    private static func cocoa(_ bounds: CGRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CoordinateConversion.cocoaRect(fromCGBounds: bounds, primaryScreenHeight: primaryHeight)
    }
}

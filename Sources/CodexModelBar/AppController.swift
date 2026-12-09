import AppKit
import ServiceManagement
import CodexModelBarCore
import CodexNativeControls

/// Wires everything together:
///  - `CodexWindowTracker` tells us where each Codex window is and whether Codex is in front,
///  - `BarPanel`/`BarView` draw one toolbar under each Codex window or beside the floating Flow HUD,
///  - `ModelCatalogService` supplies the model list,
///  - `CurrentModelWatcher` highlights the open chat's model,
///  - `ModelSwitcher` performs a switch when a button is clicked.
final class AppController: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    /// One toolbar for one host window. An idle window's bar keeps its last reading: only the focused window is read live, so no extra background Accessibility walks (Ethan's multi-window default, 2026-11-08, Claude session 1b5d58ef).
    private struct WindowBar {
        let panel = BarPanel()
        let view = BarView(frame: .zero)
        var host: TargetHostApp = .codex
    }

    private let tracker = CodexWindowTracker()
    private var bars: [CGWindowID: WindowBar] = [:]
    private var latestReading: (host: TargetHostApp, selection: CurrentSelection, windowBounds: CGRect)? // Kept so a window's first reading is not lost when it arrives before the tracker has listed that window.
    private let catalog = ModelCatalogService()
    private let watcher = CurrentModelWatcher()
    private let switcher = ModelSwitcher()
    private let claudeSwitcher = ClaudeDesktopModelSwitcher()
    private let antigravitySwitcher = AntigravityIDEModelSwitcher()
    private let zcodeSwitcher = ZCodeModelSwitcher()
    private let reasoningSwitcher = ReasoningSwitcher()
    private let speedSwitcher = SpeedSwitcher()
    private let advisorService = AdvisorService()
    private let advisorPopover = AdvisorPopoverCoordinator()
    private let themeService = HostThemeService()
    private lazy var settingsWindow: AdvisorSettingsWindowController = {
        let controller = AdvisorSettingsWindowController()
        controller.onSettingsSaved = { [weak self] in self?.promptBarSettingsChanged() }
        return controller
    }()
    private lazy var voiceSpeedCommand = VoiceSpeedCommand { [weak self] request, reply in
        guard let self else { reply(VoiceSpeedReceipt(request, reason: "bar-unavailable")); return }
        self.selectVoiceSpeed(request, reply: reply)
    }
    private var updater: AppUpdater?
    /// The button beside Codex's floating Voice pill that reveals the live Voice chat. Independent of the bars: the pill floats over every app, so this follows it, not Codex's windows.
    private lazy var voiceChatJump = VoiceChatJump(codexApp: { [weak self] in self?.tracker.codexApp })

    /// Every model Codex offers (before the user's show/hide choices).
    private var allModels: [CodexModel] = []
    private var claudeModels: [CodexModel] = ModelKnowledgeBase.claudeDesktopCatalogModels()
    private var antigravityModels: [CodexModel] = ModelKnowledgeBase.antigravityCatalogModels(includeHidden: true)
    private var zcodeModels: [CodexModel] = ModelKnowledgeBase.zcodeCatalogModels(includeHidden: true)
    private var inFlightAdvisorToken: GeminiRequestToken?
    private weak var activeAdvisorAnchor: NSView?
    private var activeAdvisorHost: TargetHostApp = .codex
    private var activeAdvisorWindowID: CGWindowID?
    private var refreshTimer: Timer?
    private var cacheWatchTimer: Timer?
    private var lastCodexCacheModification: Date?
    private var trustTimer: Timer?
    private var lastToolbarVisibilityContext: String?

    private var barViews: [BarView] { bars.values.map(\.view) }

    private var visibleModels: [CodexModel] {
        let hidden = Preferences.hiddenModelIDs
        return allModels.filter { !$0.hidden && !hidden.contains($0.id) }
    }

    private func modelsForHost(_ host: TargetHostApp) -> [CodexModel] {
        switch host {
        case .codex: return allModels
        case .claudeDesktop: return claudeModels
        case .antigravityIDE, .antigravity: return antigravityModels
        case .zcode: return zcodeModels
        }
    }

    private func visibleModelsForHost(_ host: TargetHostApp) -> [CodexModel] {
        let hidden = Preferences.hiddenModelIDs
        switch host {
        case .codex:
            return visibleModels
        case .claudeDesktop:
            return claudeModels.filter {
                !$0.hidden && $0.id.lowercased().hasPrefix("claude-") && !hidden.contains($0.id)
            }
        case .antigravityIDE, .antigravity:
            return antigravityModels.filter { !$0.hidden && !hidden.contains($0.id) }
        case .zcode:
            return zcodeModels.filter { !$0.hidden && !hidden.contains($0.id) }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Log.info("startup version=\(AppInfo.version) build=\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") ?? "dev") pid=\(ProcessInfo.processInfo.processIdentifier)")
        Log.resourcesIfNeeded()
        ModelKnowledgeBase.ensureDefaultDatabaseFile()
        AdvisorPreferences.migrateIfNeeded()
        configureAdvisorPopover()
        AppSetup.start { [weak self] in self?.refreshModels(forceAppServer: true) }
        updater = AppUpdater(mayInstall: { [weak self] in
            guard let self else { return false }
            return !self.switcher.isBusy && !self.claudeSwitcher.isBusy && !self.antigravitySwitcher.isBusy && !self.zcodeSwitcher.isBusy && !self.reasoningSwitcher.isBusy && !self.speedSwitcher.isBusy
        })
        updater?.start()
        // Instant startup from the cached list, then refresh from Codex itself.
        applyModels(catalog.loadCachedModels())
        refreshModels()
        // Codex clients share this cache. Merge new observations after sign-in or
        // refresh without discarding models missing from one client's snapshot.
        lastCodexCacheModification = catalog.codexCacheModificationDate
        cacheWatchTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            guard let self else { return }
            Log.resourcesIfNeeded()
            let modified = self.catalog.codexCacheModificationDate
            guard modified != self.lastCodexCacheModification else { return }
            self.lastCodexCacheModification = modified
            self.refreshModels()
        }
        // Codex's catalogue rarely changes; refresh every 30 minutes (and on demand
        // from the right-click menu).
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { [weak self] _ in
            self?.refreshModels()
        }

        watcher.onChange = { [weak self] selection, windowBounds in
            guard let self, let windowBounds else { return } // With no window to credit it to, every bar keeps its last reading.
            self.latestReading = (host: self.watcher.activeHost, selection: selection, windowBounds: windowBounds)
            self.applyLatestReading()
        }
        watcher.onFocusChange = { [weak self] in
            self?.barViews.forEach { $0.cancelReasoningPreview() }
        }
        watcher.onFocusedWindowChange = { [weak self] in self?.tracker.fullScan() }
        themeService.onThemeChange = { [weak self] host, profile in
            guard let self else { return }
            for bar in self.bars.values where bar.host == host {
                bar.panel.applyTheme(profile)
            }
            if self.tracker.snapshot.activeHost == host {
                self.advisorPopover.setTheme(profile)
            }
        }
        themeService.start()
        tracker.isHostEnabled = { AdvisorPreferences.isPromptBarEnabled(for: $0) }
        tracker.onChange = { [weak self] snapshot in self?.layout(for: snapshot) }
        tracker.onStaleAXTrustDetected = { [weak self] host in
            self?.handleStaleAXTrust(for: host)
        }
        tracker.start() // Click-to-focus was removed after unreliable live targeting; do not restore a guessed pane resolver (task 01a0d315-7d5e-7be0-bc08-80626ca0729b).
        voiceChatJump.start()
        voiceSpeedCommand.start()

        registerLoginItemOnFirstLaunch()
        updateTrustStatus(prompt: true)
        // macOS gives no notification when Accessibility is granted, so poll gently.
        trustTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.updateTrustStatus(prompt: false)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        advisorService.shutdown()
    }

    // MARK: - Layout and visibility

    /// Positions or hides one bar per Codex or Claude Code window for the latest tracker snapshot.
    private func layout(for snapshot: CodexWindowTracker.Snapshot) {
        let host = snapshot.activeHost
        let hostModels = modelsForHost(host)
        let hostVisibleModels = visibleModelsForHost(host)
        let theme = themeService.profile(for: host)
        advisorPopover.setTheme(theme)
        watcher.update(pid: snapshot.activeIsFrontmost ? snapshot.activePID : nil, host: host, models: hostModels)

        let showsToolbar = snapshot.shouldShowToolbar && AdvisorPreferences.isPromptBarEnabled(for: host) // A host whose prompt bar is switched off in Settings never gets a bar, even before the tracker catches up.
        let shownWindows = showsToolbar ? snapshot.activeTaskWindows.filter { !$0.isMostlyCovered } : [] // A covered window's bar hides; it would otherwise float over the window hiding it (Ethan's multi-window default, Claude session 1b5d58ef).
        if !showsToolbar {
            advisorPopover.hideWithoutCancelling()
        } else if host == activeAdvisorHost {
            advisorPopover.showAgainIfHidden() // The popover leaves with its app's toolbar and must come back with it, or a finished result is lost.
        }
        var shownWindowIDs = Set<CGWindowID>()
        var placedBarFrames: [CGRect] = [] // Frontmost windows place first, so two overlapping windows' bars cannot land on each other.
        var barContexts: [String] = []
        var barResults: [String] = []
        var madeBar = false
        for window in shownWindows {
            guard let windowScreen = screen(containing: window.frame) else { continue }
            let existingBar = bars[window.id]
            var bar = existingBar ?? makeBar(for: window.id, host: host)
            bar.host = host
            bars[window.id] = bar
            madeBar = madeBar || existingBar == nil
            bar.panel.applyTheme(theme)
            bar.view.setHostApp(host)
            bar.view.setCatalogModels(hostModels)
            bar.view.setModels(hostVisibleModels)
            bar.view.availableWidth = windowScreen.visibleFrame.width // Measure the normal strip every time; using the already-moved/wrapped bar would alternate between anchors.
            let normalFrame = BarPlacement.place(window: window.frame, visibleFrame: windowScreen.visibleFrame,
                                                 contentSize: bar.view.preferredSize)
            let flow = snapshot.agentFlowHUDFrame(overlapping: normalFrame) // Ethan only wants the bar beside Flow when Flow covers its normal position (task 01a0d315-7d5e-7be0-bc08-80626ca0729b).
            let targetScreen = flow.flatMap { screen(containing: $0) } ?? windowScreen
            let obstructingWindows = snapshot.agentFlowPanelFrames + shownWindows.filter { $0.id != window.id }.map(\.frame) + placedBarFrames // A covered window is left out: its bar is hidden and most of it cannot be seen, so a bar need not dodge it.
            bar.view.availableWidth = targetScreen.visibleFrame.width // Measure the normal horizontal row first; the placement rule compares both windows before choosing any narrower region.
            var frame = BarPlacement.place(
                window: window.frame,
                visibleFrame: targetScreen.visibleFrame,
                contentSize: bar.view.preferredSize,
                agentFlowHUD: flow,
                obstructingWindows: obstructingWindows,
                contentSizeForWidth: { width in
                    bar.view.availableWidth = width
                    return bar.view.preferredSize
                }
            )
            bar.panel.hostFrame = window.frame
            bar.view.obstructingWindows = [window.frame] + obstructingWindows
            if bar.panel.isAdjustingFrame {
                // Keep tracking the host during a gesture without moving the bar out from under the pointer.
                placedBarFrames.append(bar.panel.frame)
                shownWindowIDs.insert(window.id)
                continue
            }
            var userFrame: CGRect?
            if let memory = bar.panel.preferredPlacement {
                let preferred = memory.frame(relativeTo: window.frame)
                let preferredScreen = screen(containing: preferred) ?? windowScreen
                let preferredSize = bar.view.size(atWidth: preferred.width, minimumHeight: preferred.height)
                let requested = CGRect(origin: preferred.origin, size: preferredSize)
                userFrame = BarPlacement.adjustedFrame(
                    to: requested, droppedOverHost: memory.isOverHost, hostWindow: window.frame,
                    in: preferredScreen.visibleFrame, avoiding: obstructingWindows,
                    sizeToFit: { space in
                        bar.view.size(atWidth: min(requested.width, space.width),
                                      minimumHeight: min(requested.height, space.height))
                    }
                )
            }
            if let userFrame {
                frame = userFrame // Already clear of the window buttons; moving it again would undo the user's drop.
            } else if frame.intersects(BarPlacement.windowControls(of: window.frame)) {
                frame.origin.y = max(targetScreen.visibleFrame.minY, window.frame.minY + 8)
            }
            bar.view.availableWidth = frame.width
            bar.panel.place(frame: frame, obstructingWindows: snapshot.agentFlowPanelFrames) // Only Flow's panels raise the bar's level; other Codex windows are normal level, below it already.
            placedBarFrames.append(frame)
            shownWindowIDs.insert(window.id)
            barContexts.append("\(window.id):host=\(host.rawValue):has-flow=\(flow != nil):display=\(targetScreen.localizedName)")
            barResults.append("\(window.id):frame=\(frame):level=\(bar.panel.level.rawValue)")
        }
        for (id, bar) in bars where !shownWindowIDs.contains(id) {
            bar.panel.orderOut(nil)
            if !CodexWindowTracker.windowExists(id) { bars[id] = nil } // Only a closed window loses its bar; another Space or a minimise keeps the last reading for its return.
        }
        if madeBar { applyLatestReading() }

        let context = "requested=\(snapshot.shouldShowToolbar) host=\(host.rawValue) active-frontmost=\(snapshot.activeIsFrontmost) context=\(snapshot.toolbarContextIsActive) frontmost-pid=\(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0) task-windows=\(snapshot.activeTaskWindows.count) shown=[\(barContexts.joined(separator: ","))]"
        if lastToolbarVisibilityContext != context {
            Log.info("toolbar-presentation \(context) flow-panels=\(snapshot.agentFlowPanelFrames.count) bars=[\(barResults.joined(separator: ","))] app-hidden=\(NSApp.isHidden)") // Log the result and chosen display on visibility/context changes, without logging every drag frame.
            lastToolbarVisibilityContext = context
        }
    }

    /// Builds the bar for a newly seen window, already showing the current host's model list and theme.
    private func makeBar(for windowID: CGWindowID, host: TargetHostApp) -> WindowBar {
        var bar = WindowBar()
        bar.host = host
        let theme = themeService.profile(for: host)
        bar.panel.contentView = bar.view
        bar.panel.applyTheme(theme)
        bar.view.setHostApp(host)
        bar.view.onSelect = { [weak self] model in self?.switchTo(model, from: windowID) }
        bar.view.onSelectEffort = { [weak self] effort in self?.changeEffort(to: effort, from: windowID) }
        bar.view.onCycleSpeed = { [weak self] in self?.changeSpeed(.cycle, from: windowID) }
        bar.view.onRecommendModel = { [weak self] anchor in self?.startRecommendModel(from: windowID, anchor: anchor) }
        bar.view.onOptimizePrompt = { [weak self] anchor in self?.startOptimizePrompt(from: windowID, anchor: anchor) }
        bar.view.onStatusClick = { [weak self] in self?.statusClicked() }
        bar.view.menuProvider = { [weak self] in self?.makeMenu() ?? NSMenu() }
        bar.view.setCatalogModels(modelsForHost(host))
        bar.view.setModels(visibleModelsForHost(host))
        bar.view.onSizeChange = { [weak self] in // Set after the first `setModels` so building a bar inside `layout` cannot restart it.
            guard let self else { return }
            self.layout(for: self.tracker.snapshot)
        }
        if lastTrusted == false { showAccessibilityStatus(on: bar.view) }
        bars[windowID] = bar
        return bar
    }

    /// Shows the watcher's newest reading on the bar of the window it came from.
    private func applyLatestReading() {
        guard let reading = latestReading,
              let window = tracker.snapshot.taskWindow(matching: reading.windowBounds),
              let bar = bars[window.id],
              bar.host == reading.host else { return }
        bar.view.setCurrentSelection(reading.selection)
        if reading.host == .codex {
            let offered = allModels.first { $0.id == reading.selection.modelID }?.speedTiers ?? []
            bar.view.setCurrentSpeed(reading.selection.verifiedVoiceSpeed ??
                speedSwitcher.observe(iconVisible: reading.selection.speedIconVisible, offered: offered,
                                      saved: reading.selection.savedSpeed))
        }
    }

    /// The bar that reports an action: the clicked bar, or the focused window's for Agentic Mouse URLs.
    private func actingBar(for windowID: CGWindowID?) -> BarView? {
        (windowID ?? tracker.snapshot.activeFocusedWindowID).flatMap { bars[$0]?.view }
    }

    /// A click on another window's bar acts on that window. The raise runs on the queue every switcher uses, so the action queued next finds it focused (Ethan's multi-window default, Claude session 1b5d58ef). Agentic Mouse passes nil and keeps targeting the focused window.
    private func raiseWindow(_ windowID: CGWindowID?, pid: pid_t) {
        let bounds = windowID.flatMap { id in
            tracker.snapshot.activeTaskWindows.first(where: { $0.id == id })?.bounds
                ?? tracker.snapshot.taskWindows.first(where: { $0.id == id })?.bounds
        }
        guard let bounds else { return }
        AX.enqueueAction { CodexWindowTracker.raise(windowAt: bounds, pid: pid) }
    }

    /// The screen showing most of the window.
    private func screen(containing rect: CGRect) -> NSScreen? {
        NSScreen.screens.max { a, b in
            a.frame.intersection(rect).area < b.frame.intersection(rect).area
        }.flatMap { $0.frame.intersects(rect) ? $0 : nil }
    }

    // MARK: - Models

    private func refreshModels(forceAppServer: Bool = false) {
        catalog.refresh(codexAppURL: tracker.codexApp?.bundleURL, forceAppServer: forceAppServer) { [weak self] models in
            guard let self else { return }
            if let models, !models.isEmpty {
                self.applyModels(models)
            } else if self.allModels.isEmpty {
                self.barViews.forEach { $0.showStatus("Failed to load models", color: .systemOrange) }
            }
        }
    }

    private func applyModels(_ models: [CodexModel]) {
        // Hidden catalogue entries can still be selected in an existing task.
        // Keep them available to the reader and slider, while hiding their buttons.
        allModels = models
        let hidden = Preferences.hiddenModelIDs
        Log.info("catalog-apply known=[\(models.map(\.id).joined(separator: ","))] visible=[\(models.filter { !$0.hidden && !hidden.contains($0.id) }.map(\.id).joined(separator: ","))]")
        for bar in bars.values where bar.host == .codex {
            bar.view.setCatalogModels(allModels)
            bar.view.setModels(visibleModels)
        }
        if tracker.snapshot.activeHost == .codex {
            watcher.update(pid: tracker.snapshot.codexIsFrontmost ? tracker.snapshot.codexPID : nil, host: .codex, models: allModels)
        }
        layout(for: tracker.snapshot)
    }

    // MARK: - Switching

    /// Confirms the exact post-launch selection and updates only its visible bar. — GPT-6.2 Sol
    private func selectVoiceSpeed(_ request: VoiceSpeedRequest, reply: @escaping (VoiceSpeedReceipt) -> Void) {
        guard request.isCurrent, let speed = request.requestedSpeed, AX.isTrusted, let call = VoiceSpeedRequest.Call(request.callToken),
              let codex = tracker.codexApp, codex.processIdentifier == call.pid, codex.isActive else {
            reply(VoiceSpeedReceipt(request, reason: "codex-or-accessibility-unavailable")); return
        }
        guard !switcher.isBusy, !reasoningSwitcher.isBusy, !speedSwitcher.isBusy else {
            reply(VoiceSpeedReceipt(request, reason: "busy")); return
        }
        guard let focused = tracker.snapshot.focusedWindowID, bars[focused]?.panel.isVisible == true else {
            reply(VoiceSpeedReceipt(request, reason: "indicator-unavailable")); return
        }
        let started = ProcessInfo.processInfo.systemUptime
        watcher.setSuspended(true)
        barViews.forEach { $0.setBusySpeed(true) }
        switcher.selectVoiceSpeed(request, models: allModels, codex: codex) { [weak self] result, bounds, composer in
            guard let self else { reply(VoiceSpeedReceipt(request, reason: "bar-unavailable")); return }
            defer {
                self.barViews.forEach { $0.setBusySpeed(false) }
                self.watcher.setSuspended(false)
                self.updater?.resumeIfIdle()
            }
            let selection: CurrentSelection
            let status: VoiceSpeedReceipt.Result
            switch result {
            case .switched(let selected): selection = selected; status = .applied
            case .alreadyCurrent(let selected): selection = selected; status = .alreadySelected
            case .failed(let reason, _): reply(VoiceSpeedReceipt(request, reason: reason)); return
            case .requested, .cancelledForTyping:
                reply(VoiceSpeedReceipt(request, reason: "selection-unconfirmed")); return
            }
            guard request.isCurrent, !Keyboard.userInteracted(since: started), codex.isActive, let bounds, let composer,
                  let focusedID = self.tracker.snapshot.focusedWindowID,
                  let matching = self.tracker.snapshot.taskWindow(matching: bounds), matching.id == focusedID,
                  let bar = self.bars[focusedID], bar.panel.isVisible else {
                reply(VoiceSpeedReceipt(request, selected: selection, reason: "indicator-unavailable")); return
            }
            self.watcher.confirmVoiceSpeed(speed, composer: composer, title: request.chatTitle, model: selection)
            bar.view.setCurrentSelection(selection)
            bar.view.setCurrentSpeed(speed)
            reply(VoiceSpeedReceipt(request, result: status, selected: selection, displaySpeed: bar.view.displayedSpeed))
        }
    }

    private func changeSpeed(_ request: SpeedSwitcher.Request, from windowID: CGWindowID? = nil) {
        guard AX.isTrusted else { updateTrustStatus(prompt: true); return }
        guard let codex = tracker.codexApp else { return }
        watcher.clearVoiceReadback()
        let bar = actingBar(for: windowID)
        barViews.forEach { $0.setBusySpeed(true) } // One keyboard handoff at a time across the whole app, so every bar locks.
        bar?.showStatus(nil)
        watcher.setSuspended(true)
        raiseWindow(windowID, pid: codex.processIdentifier)
        speedSwitcher.change(request, codex: codex) { [weak self] result in
            guard let self else { return }
            defer { self.updater?.resumeIfIdle() }
            switch result {
            case .requested:
                break // Let the passive watcher draw Codex's actual speed.
            case .cancelled:
                break
            case .cancelledForTyping:
                bar?.showStatus("Speed change cancelled while typing", color: .systemOrange)
            case .failed(let reason):
                bar?.showStatus(reason, color: .systemOrange)
            }
            if !self.speedSwitcher.isBusy {
                self.barViews.forEach { $0.setBusySpeed(false) }
                self.watcher.setSuspended(false)
                self.watcher.refreshSoon()
            }
        }
    }

    private func changeEffort(to effort: String, from windowID: CGWindowID) {
        if applyNonCodexSelection(host: tracker.snapshot.activeHost, modelID: nil, effort: effort, from: windowID, completion: nil) {
            return
        }
        guard let modelID = bars[windowID]?.view.currentModelIdentifier else { return }
        changeEffort(.select(effort, modelID: modelID), from: windowID)
    }

    /// The slider and Agentic Mouse use the same pane discovery, focus handoff and configured shortcuts.
    private func changeEffort(_ request: ReasoningSwitcher.Request, from windowID: CGWindowID? = nil) {
        guard AX.isTrusted else { updateTrustStatus(prompt: true); return }
        guard let codex = tracker.codexApp else { return }
        let bar = actingBar(for: windowID)
        barViews.forEach { $0.setBusyReasoning(true) }
        bar?.showStatus(nil)
        watcher.setSuspended(true)
        raiseWindow(windowID, pid: codex.processIdentifier)
        reasoningSwitcher.change(request, allModels: allModels, codex: codex) { [weak self] result in
            guard let self else { return }
            defer { self.updater?.resumeIfIdle() }
            switch result {
            case .changed(let selection):
                bar?.setCurrentSelection(selection)
                self.watcher.refreshSoon()
            case .requested:
                self.watcher.refreshSoon() // Never verify: the bar assumes the keys worked and simply shows Codex's next label (Ethan, 2026-10-29, Claude session f9500cd2).
            case .cancelledForTyping:
                bar?.showStatus("Reasoning change cancelled while typing", color: .systemOrange)
                self.watcher.refreshSoon()
            case .cancelled:
                break
            case .failed(let reason):
                Log.info("reasoning change \(request) failed: \(reason)")
                bar?.showStatus(reason, color: .systemOrange)
                self.watcher.refreshSoon()
            }
            if !self.reasoningSwitcher.isBusy {
                self.barViews.forEach { $0.setBusyReasoning(false) }
                self.watcher.setSuspended(false)
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard urls.count == 1, let url = urls.first, let action = MouseShortcut.action(for: url) else { return }
        switch action {
        case .speedUp:
            changeSpeed(.mouseCycle)
            return
        case .speedDown:
            changeSpeed(.mouseCycle)
            return
        case .speedCancel:
            speedSwitcher.cancelMouseCommands()
            return
        case .reasoningUp:
            changeEffort(.increase)
            return
        case .reasoningDown:
            changeEffort(.decrease)
            return
        case .reasoningCancel:
            reasoningSwitcher.cancelMouseCommands()
            return
        case .astraUltrafast: break
        }
        guard let model = MouseShortcut.astraUltrafastModel(in: allModels) else {
            actingBar(for: nil)?.showStatus("Astra Ultrafast is unavailable", color: .systemOrange)
            return
        }
        Log.info("mouse-shortcut request=astra-ultrafast")
        switchTo(model, enableUltrafast: true)
    }

    private func switchTo(_ model: CodexModel, enableUltrafast: Bool = false, from windowID: CGWindowID? = nil) {
        guard AX.isTrusted else {
            updateTrustStatus(prompt: true)
            return
        }
        if !enableUltrafast,
           applyNonCodexSelection(host: tracker.snapshot.activeHost, modelID: model.id, effort: nil, from: windowID, completion: nil) {
            return
        }
        guard let codex = tracker.codexApp else { return }
        let bar = actingBar(for: windowID)
        barViews.forEach { $0.setBusyModel(id: model.id) }
        bar?.showStatus(nil)
        watcher.setSuspended(true)
        raiseWindow(windowID, pid: codex.processIdentifier)
        switcher.switchModel(to: model, allModels: allModels, codex: codex, enableUltrafast: enableUltrafast) { [weak self] result in
            guard let self else { return }
            defer { self.updater?.resumeIfIdle() }
            self.barViews.forEach { $0.setBusyModel(id: nil) }
            switch result {
            case .switched(let selection), .alreadyCurrent(let selection):
                bar?.setCurrentSelection(selection)
                if enableUltrafast {
                    self.speedSwitcher.rememberSpeed(.ultrafast)
                    bar?.showStatus("Astra Ultrafast enabled", color: .systemBlue)
                }
                self.watcher.refreshSoon()
            case .requested:
                self.watcher.refreshSoon() // The ordinary switch ends at Return; do not fabricate a model highlight from the requested target.
            case .cancelledForTyping:
                // The switcher stops rather than send keys while real keys are going down.
                bar?.showStatus("Switch cancelled while typing", color: .systemOrange)
                self.watcher.refreshSoon()
            case .failed(let reason, let searchLeft?):
                // The model search could not be removed without risking the user's own
                // text, so tell them exactly what to delete; stays until the next switch.
                Log.info("switch to \(model.id) failed: \(reason)")
                bar?.showStatus("Switch failed. Remove \"\(searchLeft)\" from message box",
                                color: .systemRed, sticky: true)
                self.watcher.refreshSoon()
            case .failed(let reason, nil):
                Log.info("switch to \(model.id) failed: \(reason)")
                bar?.showStatus(enableUltrafast ? reason : "Failed to switch to \(model.displayName)", color: .systemRed)
                self.watcher.refreshSoon()
            }
            self.watcher.setSuspended(false)
        }
    }

    // Background "did not confirm" checks were removed at Ethan's request on 2026-10-29: "never verify, just send the thing
    // assuming it's working" (Claude session f9500cd2). Do not reintroduce confirmation reads or failure notices for sent actions.

    // MARK: - Accessibility permission

    private var lastTrusted: Bool?
    private var hasPromptedForTrustThisLaunch = false
    private var staleAXBlockedHost: TargetHostApp?
    private static let lastAutoRelaunchKey = "lastAutoRelaunchForAXAt"

    private func updateTrustStatus(prompt: Bool) {
        let trusted = AX.isTrusted
        if !trusted && prompt && !hasPromptedForTrustThisLaunch {
            hasPromptedForTrustThisLaunch = true
            AX.requestTrust()
        }
        guard trusted != lastTrusted else { return }
        let previouslyUntrusted = (lastTrusted == false)
        lastTrusted = trusted
        if trusted {
            staleAXBlockedHost = nil
            barViews.forEach { $0.showStatus(nil) }
            if previouslyUntrusted && relaunchAppIfNotRecentlyRelaunched(reason: "ax-trust-granted") {
                return
            }
            tracker.fullScan()
            watcher.refreshSoon()
        } else {
            barViews.forEach(showAccessibilityStatus(on:))
        }
    }

    private func handleStaleAXTrust(for host: TargetHostApp) {
        guard AX.isTrusted else { return }
        if relaunchAppIfNotRecentlyRelaunched(reason: "stale-ax-ipc-\(host.rawValue)") {
            return
        }
        staleAXBlockedHost = host
        let msg = "Accessibility blocked for \(host.shortLabel) — click to fix"
        for bar in bars.values where bar.host == host {
            bar.view.showStatus(msg, color: .systemOrange, sticky: true)
        }
        actingBar(for: nil)?.showStatus(msg, color: .systemOrange, sticky: true)
    }

    private func showAccessibilityStatus(on view: BarView) {
        view.showStatus("Allow Accessibility access to switch models", color: .systemOrange, sticky: true)
    }

    private func statusClicked() {
        guard !AX.isTrusted || staleAXBlockedHost != nil else { return }
        presentAccessibilityHelp(anchor: actingBar(for: nil))
    }

    private func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @discardableResult
    private func relaunchAppIfNotRecentlyRelaunched(reason: String) -> Bool {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return false }
        let now = Date().timeIntervalSince1970
        let last = UserDefaults.standard.double(forKey: Self.lastAutoRelaunchKey)
        if now - last < 60 {
            Log.info("ax-auto-relaunch skipped cooldown reason=\(reason)")
            return false
        }
        UserDefaults.standard.set(now, forKey: Self.lastAutoRelaunchKey)
        UserDefaults.standard.synchronize()
        Log.info("ax-auto-relaunch executing reason=\(reason)")
        relaunchApp()
        return true
    }

    private func relaunchApp() {
        let bundleURL = Bundle.main.bundleURL
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: bundleURL, configuration: config) { _, _ in
            DispatchQueue.main.async {
                NSApp.terminate(nil)
            }
        }
    }

    private func presentAccessibilityHelp(anchor: NSView?) {
        updateTrustStatus(prompt: true)
        let host = tracker.snapshot.activeHost
        activeAdvisorHost = host
        advisorPopover.setTheme(themeService.profile(for: host))
        advisorPopover.showAccessibilityGuide(
            anchor: anchor,
            host: host,
            onOpenSettings: { [weak self] in self?.openAccessibilitySettings() },
            onRestartApp: { [weak self] in self?.relaunchApp() }
        )
    }

    // MARK: - Right-click menu

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()

        let host = tracker.snapshot.activeHost
        let hostModels = modelsForHost(host)

        // Models submenu: tick to show a model in the bar, untick to hide it.
        let modelsItem = NSMenuItem(title: "Models (\(host.shortLabel))", action: nil, keyEquivalent: "")
        let modelsMenu = NSMenu()
        let hidden = Preferences.hiddenModelIDs
        for model in hostModels where !model.hidden {
            let item = NSMenuItem(title: model.displayName, action: #selector(toggleModel(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = model.id
            item.state = hidden.contains(model.id) ? .off : .on
            modelsMenu.addItem(item)
        }
        modelsItem.submenu = modelsMenu
        menu.addItem(modelsItem)

        let refresh = NSMenuItem(title: "Refresh models", action: #selector(refreshFromMenu), keyEquivalent: "")
        refresh.target = self
        menu.addItem(refresh)

        let advisorSettings = NSMenuItem(title: "Advisor & Provider Settings…", action: #selector(openAdvisorSettings), keyEquivalent: ",")
        advisorSettings.target = self
        menu.addItem(advisorSettings)

        let appearanceItem = NSMenuItem(title: "Appearance", action: nil, keyEquivalent: "")
        let appearanceMenu = NSMenu()
        let currentOverride = Preferences.themeOverride
        for pref in ThemeOverridePreference.allCases {
            let item = NSMenuItem(title: pref.displayName, action: #selector(selectThemeOverride(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = pref.rawValue
            item.state = (pref == currentOverride) ? .on : .off
            appearanceMenu.addItem(item)
        }
        appearanceItem.submenu = appearanceMenu
        menu.addItem(appearanceItem)

        menu.addItem(.separator())
        let check = NSMenuItem(title: "Check for updates…", action: #selector(checkForUpdates), keyEquivalent: "")
        check.target = self
        check.isEnabled = updater?.canCheck ?? false
        menu.addItem(check)
        let checks = NSMenuItem(title: "Check for updates automatically", action: #selector(toggleUpdateChecks), keyEquivalent: "")
        checks.target = self
        checks.state = updater?.automaticChecks == true ? .on : .off
        menu.addItem(checks)
        let downloads = NSMenuItem(title: "Download updates automatically", action: #selector(toggleUpdateDownloads), keyEquivalent: "")
        downloads.target = self
        downloads.state = updater?.automaticDownloads == true ? .on : .off
        downloads.isEnabled = updater?.automaticChecks == true
        menu.addItem(downloads)
        menu.addItem(.separator())
        let login = NSMenuItem(title: "Open at login", action: #selector(toggleLoginItem), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)

        let quit = NSMenuItem(title: "Quit Codex Model Bar", action: #selector(quit), keyEquivalent: "")
        quit.target = self
        menu.addItem(quit)
        return menu
    }

    @objc private func toggleModel(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        var hidden = Preferences.hiddenModelIDs
        if hidden.contains(id) { hidden.remove(id) } else { hidden.insert(id) }
        Preferences.hiddenModelIDs = hidden
        let host = tracker.snapshot.activeHost
        let visible = visibleModelsForHost(host)
        for bar in bars.values where bar.host == host {
            bar.view.setModels(visible)
        }
        layout(for: tracker.snapshot)
    }

    @objc private func selectThemeOverride(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let pref = ThemeOverridePreference(rawValue: raw) else { return }
        Preferences.themeOverride = pref
        themeService.refresh(force: true)
    }

    @objc private func refreshFromMenu() { refreshModels() }

    @objc private func openAdvisorSettings() { settingsWindow.show() }

    // MARK: - AI Prompt Advisor & Optimizer

    private func configureAdvisorPopover() {
        advisorPopover.onCancelRequest = { [weak self] in
            self?.inFlightAdvisorToken?.cancel()
            self?.inFlightAdvisorToken = nil
            self?.barViews.forEach { $0.setBusyAdvisor(recommend: false, optimize: false) }
        }
        advisorPopover.onRetryRequest = { [weak self] mode in
            guard let self else { return }
            switch mode {
            case .recommendation:
                self.startRecommendModel(from: self.activeAdvisorWindowID, anchor: self.activeAdvisorAnchor)
            case .optimization:
                self.startOptimizePrompt(from: self.activeAdvisorWindowID, anchor: self.activeAdvisorAnchor)
            }
        }
        advisorPopover.onApplyRecommendation = { [weak self] rec, host in
            self?.applyRecommendation(rec, host: host, from: self?.activeAdvisorWindowID)
        }
        advisorPopover.onReplaceDraft = { [weak self] newText, snapshot, force, completion in
            guard let self,
                  AX.isTrusted,
                  let app = self.tracker.runningApp(for: snapshot.host) else {
                completion(.failed("Target application is not running or Accessibility is not granted."))
                return
            }
            let bounds = self.windowBounds(for: self.activeAdvisorWindowID, host: snapshot.host)
            let models = self.modelsForHost(snapshot.host)
            self.watcher.setSuspended(true)
            AX.enqueueAction {
                let result = DesktopPromptBridge.replaceDraft(
                    with: newText,
                    expectedOriginal: snapshot.promptText,
                    force: force,
                    host: snapshot.host,
                    windowBounds: bounds,
                    app: app,
                    models: models
                )
                DispatchQueue.main.async {
                    self.watcher.setSuspended(false)
                    self.watcher.refreshSoon()
                    completion(result)
                }
            }
        }
        advisorPopover.onOpenSettings = { [weak self] in
            self?.settingsWindow.show()
        }
    }

    private func windowBounds(for windowID: CGWindowID?, host: TargetHostApp) -> CGRect? {
        let list: [CodexWindowTracker.TaskWindow]
        switch host {
        case .codex:
            list = tracker.snapshot.taskWindows
        case .claudeDesktop:
            list = tracker.snapshot.claudeTaskWindows
        case .antigravityIDE:
            list = tracker.snapshot.antigravityTaskWindows
        case .antigravity, .zcode:
            list = tracker.snapshot.additionalHosts[host]?.taskWindows ?? []
        }
        if let windowID, let exact = list.first(where: { $0.id == windowID }) {
            return exact.bounds
        }
        return list.first?.bounds
    }

    private func startRecommendModel(from windowID: CGWindowID?, anchor: NSView?) {
        let host = tracker.snapshot.activeHost
        guard AX.isTrusted else {
            presentAccessibilityHelp(anchor: anchor)
            return
        }
        guard let app = tracker.runningApp(for: host) else { return }
        inFlightAdvisorToken?.cancel()
        activeAdvisorAnchor = anchor
        activeAdvisorHost = host
        activeAdvisorWindowID = windowID

        let evalConfig = AdvisorPreferences.evaluationConfig
        let ticket = advisorPopover.beginRequest()
        let run = AdvisorRunProgress(task: .recommendation, configuration: evalConfig, history: AdvisorPreferences.progressHistory())
        advisorPopover.setTheme(themeService.profile(for: host))
        barViews.forEach { $0.setBusyAdvisor(recommend: true, optimize: false) }
        advisorPopover.showRecommendationLoading(
            anchor: anchor,
            host: host,
            modelName: "\(evalConfig.provider.shortName) · \(evalConfig.resolvedModelID)",
            progress: run
        )

        let bounds = windowBounds(for: windowID, host: host)
        let hostModels = modelsForHost(host)
        let includeContext = AdvisorPreferences.includeConversationContext

        AX.enqueueAction { [weak self] in
            let snapshot = DesktopPromptBridge.readPromptSnapshot(
                host: host,
                windowBounds: bounds,
                pid: app.processIdentifier,
                models: hostModels,
                includeContext: includeContext,
                contextLimit: nil,
                includeAttachments: true,
                includeConversationImages: false
            )
            DispatchQueue.main.async { [weak self] in
                guard let self, self.advisorPopover.isCurrentRequest(ticket) else { return }
                guard let snapshot, snapshot.hasNonEmptyPrompt else {
                    self.barViews.forEach { $0.setBusyAdvisor(recommend: false, optimize: false) }
                    let msg = snapshot == nil
                        ? "Could not locate an active prompt composer in \(host.shortLabel)."
                        : "Your \(host.shortLabel) prompt composer is empty. Type a draft prompt first, then click Recommend Model."
                    self.advisorPopover.showMessage(
                        mode: .recommendation,
                        title: "AI Model Recommendation",
                        message: msg,
                        host: host,
                        anchor: anchor,
                        allowRetry: true
                    )
                    return
                }

                run.setPromptCharacters(snapshot.promptText.count)
                let token = self.advisorService.recommendModel(
                    for: snapshot,
                    liveModels: hostModels,
                    configuration: evalConfig
                ) { [weak self] result in
                    guard let self, self.advisorPopover.isCurrentRequest(ticket) else { return }
                    self.inFlightAdvisorToken = nil
                    self.barViews.forEach { $0.setBusyAdvisor(recommend: false, optimize: false) }
                    switch result {
                    case .success(let rec):
                        self.finishProgress(of: run)
                        self.advisorPopover.finishLoading { [weak self] in
                            self?.advisorPopover.showRecommendationResult(rec, snapshot: snapshot, anchor: anchor)
                        }
                    case .failure(let err):
                        if (err as? GeminiClientError) == .cancelled { return }
                        self.advisorPopover.showMessage(
                            mode: .recommendation,
                            title: "Recommendation Failed",
                            message: err.localizedDescription,
                            host: host,
                            anchor: anchor,
                            allowRetry: true
                        )
                    }
                }
                self.inFlightAdvisorToken = token
                run.follow(token)
            }
        }
    }

    private func startOptimizePrompt(from windowID: CGWindowID?, anchor: NSView?) {
        let host = tracker.snapshot.activeHost
        guard AX.isTrusted else {
            presentAccessibilityHelp(anchor: anchor)
            return
        }
        guard let app = tracker.runningApp(for: host) else { return }
        inFlightAdvisorToken?.cancel()
        activeAdvisorAnchor = anchor
        activeAdvisorHost = host
        activeAdvisorWindowID = windowID

        let optConfig = AdvisorPreferences.optimizationConfig
        let ticket = advisorPopover.beginRequest()
        let run = AdvisorRunProgress(task: .optimization, configuration: optConfig, history: AdvisorPreferences.progressHistory())
        advisorPopover.setTheme(themeService.profile(for: host))
        barViews.forEach { $0.setBusyAdvisor(recommend: false, optimize: true) }
        advisorPopover.showOptimizationLoading(
            anchor: anchor,
            host: host,
            modelName: "\(optConfig.provider.shortName) · \(optConfig.resolvedModelID)",
            progress: run
        )

        let bounds = windowBounds(for: windowID, host: host)
        let hostModels = modelsForHost(host)
        let includeContext = AdvisorPreferences.includeConversationContext

        AX.enqueueAction { [weak self] in
            let snapshot = DesktopPromptBridge.readPromptSnapshot(
                host: host,
                windowBounds: bounds,
                pid: app.processIdentifier,
                models: hostModels,
                includeContext: includeContext,
                contextLimit: 8_000,
                includeAttachments: true,
                includeConversationImages: includeContext
            )
            DispatchQueue.main.async { [weak self] in
                guard let self, self.advisorPopover.isCurrentRequest(ticket) else { return }
                guard let snapshot, snapshot.hasNonEmptyPrompt else {
                    self.barViews.forEach { $0.setBusyAdvisor(recommend: false, optimize: false) }
                    let msg = snapshot == nil
                        ? "Could not locate an active prompt composer in \(host.shortLabel)."
                        : "Your \(host.shortLabel) prompt composer is empty. Type a draft prompt first, then click Optimize Prompt."
                    self.advisorPopover.showMessage(
                        mode: .optimization,
                        title: "AI Prompt Optimizer",
                        message: msg,
                        host: host,
                        anchor: anchor,
                        allowRetry: true
                    )
                    return
                }

                run.setPromptCharacters(snapshot.promptText.count)
                let token = self.advisorService.optimizePrompt(
                    for: snapshot,
                    configuration: optConfig
                ) { [weak self] result in
                    guard let self, self.advisorPopover.isCurrentRequest(ticket) else { return }
                    self.inFlightAdvisorToken = nil
                    self.barViews.forEach { $0.setBusyAdvisor(recommend: false, optimize: false) }
                    switch result {
                    case .success(let optimized):
                        self.finishProgress(of: run)
                        self.advisorPopover.finishLoading { [weak self] in
                            self?.advisorPopover.showOptimizationResult(optimized, snapshot: snapshot, anchor: anchor)
                        }
                    case .failure(let err):
                        if (err as? GeminiClientError) == .cancelled { return }
                        self.advisorPopover.showMessage(
                            mode: .optimization,
                            title: "Optimization Failed",
                            message: err.localizedDescription,
                            host: host,
                            anchor: anchor,
                            allowRetry: true
                        )
                    }
                }
                self.inFlightAdvisorToken = token
                run.follow(token)
            }
        }
    }

    /// Completes the bar and keeps the run's timings and character counts (never prompt text)
    /// so the next request with the same settings is paced on measured durations.
    private func finishProgress(of run: AdvisorRunProgress) {
        run.complete()
        guard let sample = run.sample else { return }
        AdvisorPreferences.recordProgress(sample, for: run.key)
        Log.info(String(
            format: "advisor-progress setup-ms=%d cold=%@ think-ms=%d answer-ms=%d answer-chars=%d prompt-chars=%d",
            Int(sample.setupSeconds * 1000), sample.launchedBackend ? "true" : "false",
            Int(sample.thinkSeconds * 1000), Int(sample.answerSeconds * 1000),
            sample.answerCharacters, sample.promptCharacters
        ))
    }

    private func applyRecommendation(_ rec: ModelRecommendation, host: TargetHostApp, from windowID: CGWindowID?) {
        guard AX.isTrusted else {
            updateTrustStatus(prompt: true)
            advisorPopover.markRecommendationApplied(success: false, message: "Accessibility access required.")
            return
        }
        switch host {
        case .claudeDesktop, .antigravityIDE, .antigravity, .zcode:
            _ = applyNonCodexSelection(host: host, modelID: rec.recommendedModelID, effort: rec.reasoningEffort, from: windowID) { [weak self] ok, msg in
                self?.advisorPopover.markRecommendationApplied(success: ok, message: msg)
            }
        case .codex:
            guard let codex = tracker.codexApp,
                  let targetModel = allModels.first(where: { $0.id == rec.recommendedModelID }) else {
                advisorPopover.markRecommendationApplied(success: false, message: "Recommended model is not in Codex's catalog.")
                return
            }
            let bar = actingBar(for: windowID)
            let alreadyModel = bar?.currentModelIdentifier == targetModel.id
            let applyEffortStep: (Bool) -> Void = { [weak self] didSwitchModel in
                guard let self else { return }
                guard targetModel.supportedEfforts.contains(rec.reasoningEffort) else {
                    self.advisorPopover.markRecommendationApplied(success: true)
                    return
                }
                self.barViews.forEach { $0.setBusyReasoning(true) }
                self.watcher.setSuspended(true)
                self.raiseWindow(windowID, pid: codex.processIdentifier)
                self.reasoningSwitcher.change(.select(rec.reasoningEffort, modelID: targetModel.id), allModels: self.allModels, codex: codex) { [weak self] effResult in
                    guard let self else { return }
                    self.barViews.forEach { $0.setBusyReasoning(false) }
                    self.watcher.setSuspended(false)
                    self.watcher.refreshSoon()
                    switch effResult {
                    case .changed, .requested:
                        self.advisorPopover.markRecommendationApplied(success: true)
                    case .cancelled, .cancelledForTyping:
                        self.advisorPopover.markRecommendationApplied(success: false, message: "Cancelled while typing.")
                    case .failed(let reason):
                        bar?.showStatus(reason, color: .systemOrange)
                        if didSwitchModel && reason == "Set reasoning shortcuts in Codex" {
                            let effortLabel = CurrentModelMatcher.label(forEffort: rec.reasoningEffort)
                            self.advisorPopover.markRecommendationApplied(
                                success: true,
                                message: "Model set to \(targetModel.displayName). Bind Reasoning shortcuts in Codex Settings to auto-set \(effortLabel)."
                            )
                        } else {
                            self.advisorPopover.markRecommendationApplied(success: false, message: reason)
                        }
                    }
                }
            }

            if alreadyModel {
                applyEffortStep(false)
                return
            }

            barViews.forEach { $0.setBusyModel(id: targetModel.id) }
            bar?.showStatus(nil)
            watcher.setSuspended(true)
            raiseWindow(windowID, pid: codex.processIdentifier)
            switcher.switchModel(to: targetModel, allModels: allModels, codex: codex) { [weak self] result in
                guard let self else { return }
                self.barViews.forEach { $0.setBusyModel(id: nil) }
                switch result {
                case .switched(let selection), .alreadyCurrent(let selection):
                    bar?.setCurrentSelection(selection)
                    self.watcher.setSuspended(false)
                    self.watcher.refreshSoon()
                    if selection.effort == rec.reasoningEffort {
                        self.advisorPopover.markRecommendationApplied(success: true)
                    } else {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            applyEffortStep(true)
                        }
                    }
                case .requested:
                    self.watcher.setSuspended(false)
                    self.watcher.refreshSoon()
                    let targetModels = self.allModels
                    let pid = codex.processIdentifier
                    let bounds = self.windowBounds(for: windowID, host: .codex)
                    AX.enqueueAction {
                        _ = CodexControlWait.until(timeout: 1.5) {
                            guard let win = DesktopPromptBridge.targetWindow(pid: pid, matching: bounds) else { return false }
                            let located = CodexUI.Cache.current(window: win, models: targetModels, forceRefresh: true)
                            guard let title = located.modelButton.map(AX.title) else { return false }
                            return CurrentModelMatcher.model(forButtonTitle: title, among: targetModels)?.id == targetModel.id
                        }
                        DispatchQueue.main.async {
                            applyEffortStep(true)
                        }
                    }
                case .cancelledForTyping:
                    self.watcher.setSuspended(false)
                    self.advisorPopover.markRecommendationApplied(success: false, message: "Cancelled while typing.")
                case .failed(let reason, _):
                    self.watcher.setSuspended(false)
                    bar?.showStatus(reason, color: .systemRed)
                    self.advisorPopover.markRecommendationApplied(success: false, message: reason)
                }
            }
        }
    }

    private enum HostSwitchOutcome {
        case switched(CurrentSelection)
        case alreadyCurrent(CurrentSelection)
        case cancelledForTyping
        case failed(String)
    }

    private func beginHostSelection(modelID: String?, effort: String?, from windowID: CGWindowID?) -> BarView? {
        let bar = actingBar(for: windowID)
        if let modelID { barViews.forEach { $0.setBusyModel(id: modelID) } }
        if effort != nil { barViews.forEach { $0.setBusyReasoning(true) } }
        bar?.showStatus(nil)
        watcher.setSuspended(true)
        return bar
    }

    private func finishHostSelection(
        _ outcome: HostSwitchOutcome,
        bar: BarView?,
        completion: ((Bool, String?) -> Void)?
    ) {
        barViews.forEach {
            $0.setBusyModel(id: nil)
            $0.setBusyReasoning(false)
        }
        watcher.setSuspended(false)
        watcher.refreshSoon()
        updater?.resumeIfIdle()

        switch outcome {
        case .switched(let selection), .alreadyCurrent(let selection):
            bar?.setCurrentSelection(selection)
            completion?(true, nil)
        case .cancelledForTyping:
            bar?.showStatus("Switch cancelled while typing", color: .systemOrange)
            completion?(false, "Cancelled while typing")
        case .failed(let reason):
            bar?.showStatus(reason, color: .systemRed)
            completion?(false, reason)
        }
    }

    private func applyClaudeSelection(
        modelID: String?,
        effort: String?,
        from windowID: CGWindowID?,
        completion: ((Bool, String?) -> Void)?
    ) {
        guard AX.isTrusted else {
            updateTrustStatus(prompt: true)
            completion?(false, "Accessibility access required.")
            return
        }
        guard let claude = tracker.claudeApp else {
            completion?(false, "Claude Desktop is not running.")
            return
        }
        let bar = beginHostSelection(modelID: modelID, effort: effort, from: windowID)
        let bounds = windowBounds(for: windowID, host: .claudeDesktop)
        claudeSwitcher.apply(
            modelID: modelID,
            effort: effort,
            allModels: claudeModels,
            claudeApp: claude,
            windowBounds: bounds
        ) { [weak self] result in
            let outcome: HostSwitchOutcome
            switch result {
            case .switched(let selection): outcome = .switched(selection)
            case .alreadyCurrent(let selection): outcome = .alreadyCurrent(selection)
            case .cancelledForTyping: outcome = .cancelledForTyping
            case .failed(let reason): outcome = .failed(reason)
            }
            self?.finishHostSelection(outcome, bar: bar, completion: completion)
        }
    }

    /// Routes a model/effort change to the host's own switcher. Returns false for Codex, which has its own keyboard-driven path.
    private func applyNonCodexSelection(
        host: TargetHostApp,
        modelID: String?,
        effort: String?,
        from windowID: CGWindowID?,
        completion: ((Bool, String?) -> Void)?
    ) -> Bool {
        switch host {
        case .codex:
            return false
        case .claudeDesktop:
            applyClaudeSelection(modelID: modelID, effort: effort, from: windowID, completion: completion)
        case .antigravityIDE, .antigravity:
            applyAntigravitySelection(host: host, modelID: modelID, effort: effort, from: windowID, completion: completion)
        case .zcode:
            applyZCodeSelection(modelID: modelID, effort: effort, from: windowID, completion: completion)
        }
        return true
    }

    private func applyAntigravitySelection(
        host: TargetHostApp,
        modelID: String?,
        effort: String?,
        from windowID: CGWindowID?,
        completion: ((Bool, String?) -> Void)?
    ) {
        guard AX.isTrusted else {
            updateTrustStatus(prompt: true)
            completion?(false, "Accessibility access required.")
            return
        }
        guard let antigravity = tracker.runningApp(for: host) else {
            completion?(false, "\(host.displayName) is not running.")
            return
        }
        let bar = beginHostSelection(modelID: modelID, effort: effort, from: windowID)
        let bounds = windowBounds(for: windowID, host: host)
        antigravitySwitcher.apply(
            host: host,
            modelID: modelID,
            effort: effort,
            allModels: antigravityModels,
            antigravityApp: antigravity,
            windowBounds: bounds
        ) { [weak self] result in
            let outcome: HostSwitchOutcome
            switch result {
            case .switched(let selection): outcome = .switched(selection)
            case .alreadyCurrent(let selection): outcome = .alreadyCurrent(selection)
            case .cancelledForTyping: outcome = .cancelledForTyping
            case .failed(let reason): outcome = .failed(reason)
            }
            self?.finishHostSelection(outcome, bar: bar, completion: completion)
        }
    }

    private func applyZCodeSelection(
        modelID: String?,
        effort: String?,
        from windowID: CGWindowID?,
        completion: ((Bool, String?) -> Void)?
    ) {
        guard AX.isTrusted else {
            updateTrustStatus(prompt: true)
            completion?(false, "Accessibility access required.")
            return
        }
        guard let zcode = tracker.zcodeApp else {
            completion?(false, "zCode is not running.")
            return
        }
        let bar = beginHostSelection(modelID: modelID, effort: effort, from: windowID)
        let bounds = windowBounds(for: windowID, host: .zcode)
        zcodeSwitcher.apply(
            modelID: modelID,
            effort: effort,
            allModels: zcodeModels,
            zcodeApp: zcode,
            windowBounds: bounds
        ) { [weak self] result in
            let outcome: HostSwitchOutcome
            switch result {
            case .switched(let selection): outcome = .switched(selection)
            case .alreadyCurrent(let selection): outcome = .alreadyCurrent(selection)
            case .cancelledForTyping: outcome = .cancelledForTyping
            case .failed(let reason): outcome = .failed(reason)
            }
            self?.finishHostSelection(outcome, bar: bar, completion: completion)
        }
    }

    // MARK: - Per-app prompt bar

    /// Settings were saved: apply every app's prompt bar switch at once, hiding a switched-off bar and
    /// bringing back the bars of apps that were switched on.
    private func promptBarSettingsChanged() {
        let settings = AdvisorPreferences.promptBarSettings
        Log.info("prompt-bar-settings disabled=[\(settings.storedValue.joined(separator: ","))]")
        for host in settings.disabledHosts {
            for (id, bar) in bars where bar.host == host {
                bar.panel.orderOut(nil)
                bars[id] = nil
            }
            if activeAdvisorHost == host { advisorPopover.close() } // Not just hidden: a hidden popover returns with its app, and this app was switched off.
        }
        layout(for: tracker.snapshot)
        tracker.fullScan()
    }

    var advisorPopoverForTesting: AdvisorPopoverCoordinator { advisorPopover }

    /// The saved-settings path for a popover that belongs to `host`, without a running tracker.
    func promptBarSettingsChangedForTesting(popoverHost host: TargetHostApp) {
        activeAdvisorHost = host
        promptBarSettingsChanged()
    }

    /// Opening the app again (Finder, Spotlight, `open`) shows Settings, the way back when every prompt bar is off.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settingsWindow.show()
        return true
    }

    @objc private func checkForUpdates() { updater?.checkForUpdates() }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(checkForUpdates): return updater?.canCheck ?? false
        case #selector(toggleUpdateDownloads): return updater?.automaticChecks == true
        default: return true
        }
    }
    @objc private func toggleUpdateChecks() {
        guard let updater else { return }
        updater.automaticChecks.toggle()
    }
    @objc private func toggleUpdateDownloads() {
        guard let updater else { return }
        updater.automaticDownloads.toggle()
    }

    @objc private func quit() { NSApp.terminate(nil) }

    // MARK: - Login item

    /// Registers "Open at login" once, on the very first launch, so the bar is simply
    /// there whenever Codex is. The user can turn it off from the right-click menu,
    /// and we never re-enable it after that.
    private func registerLoginItemOnFirstLaunch() {
        let key = "didOfferLoginItem"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        // Only for the installed app bundle, not `swift run` development builds.
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        try? SMAppService.mainApp.register()
    }

    @objc private func toggleLoginItem() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            Log.info("login item toggle failed: \(error)")
        }
    }
}

private extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }
}

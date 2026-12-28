import AppKit
import CodexModelBarCore

/// Non-activating or review-capable floating popover panel anchored beside the toolbar.
final class AdvisorPopoverPanel: NSPanel {
    private let allowsKeyFocus: Bool
    var onClose: (() -> Void)?

    init(allowsKeyFocus: Bool) {
        self.allowsKeyFocus = allowsKeyFocus
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 240),
            styleMask: allowsKeyFocus ? [.borderless, .resizable] : [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        isFloatingPanel = true
        level = .floating + 1
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        animationBehavior = .utilityWindow
    }

    override var canBecomeKey: Bool { allowsKeyFocus }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onClose?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            onClose?()
            return
        }
        super.keyDown(with: event)
    }

    func showAnchored(to anchorView: NSView?, preferredSize: CGSize) {
        let visibleFrame = anchorView?.window?.screen?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let anchorRect: CGRect
        if let anchorView, let win = anchorView.window {
            let inWindow = anchorView.convert(anchorView.bounds, to: nil)
            anchorRect = win.convertToScreen(inWindow)
        } else {
            anchorRect = CGRect(x: visibleFrame.midX, y: visibleFrame.midY, width: 1, height: 1)
        }

        let width = min(preferredSize.width, visibleFrame.width - 16)
        let height = min(preferredSize.height, visibleFrame.height - 16)
        var x = anchorRect.midX - width / 2
        x = min(max(x, visibleFrame.minX + 8), visibleFrame.maxX - width - 8)

        let aboveY = anchorRect.maxY + 8
        let belowY = anchorRect.minY - height - 8
        let y: CGFloat
        if belowY >= visibleFrame.minY + 8 {
            y = belowY
        } else if aboveY + height <= visibleFrame.maxY - 8 {
            y = aboveY
        } else {
            y = min(max(visibleFrame.midY - height / 2, visibleFrame.minY + 8), visibleFrame.maxY - height - 8)
        }

        setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
        if allowsKeyFocus {
            NSApp.activate(ignoringOtherApps: true)
            makeKeyAndOrderFront(nil)
        } else {
            orderFrontRegardless()
        }
    }
}

/// Coordinates the Model Recommendation and Prompt Optimization popovers.
final class AdvisorPopoverCoordinator {
    enum Mode {
        case recommendation
        case optimization
    }

    private(set) var activeMode: Mode?
    private var panel: AdvisorPopoverPanel?
    private var currentTheme = HostThemeProfile(host: .codex, mode: .light, surfaceHex: nil, source: "default")
    private var currentRecommendation: ModelRecommendation?
    private var currentOptimization: PromptOptimizationResult?
    private var currentSnapshot: PromptSnapshot?
    private var appliedDraft: (original: String, replacement: String)?
    private var draftAwaitingConfirmation: String?
    private var latestRequest = 0
    private var isHiddenForHost = false

    // Shared UI callbacks wired by AppController
    var onCancelRequest: (() -> Void)?
    var onRetryRequest: ((Mode) -> Void)?
    var onApplyRecommendation: ((ModelRecommendation, TargetHostApp) -> Void)?
    var onReplaceDraft: ((String, PromptSnapshot, _ force: Bool, _ completion: @escaping (DesktopPromptBridge.DraftReplaceResult) -> Void) -> Void)?
    var onOpenSettings: (() -> Void)?

    // Active panel control references for state updates
    private weak var containerView: ThemedPopoverContainerView?
    private weak var loadingBar: AdvisorLoadingBarView?
    private weak var statusLabel: NSTextField?
    private weak var applyButton: NSButton?
    private weak var replaceButton: NSButton?
    private weak var restoreButton: NSButton?
    private weak var copyButton: NSButton?
    private weak var warningLabel: NSTextField?
    private weak var optimizationMetaLabel: NSTextField?
    private weak var scrollView: NSScrollView?
    private weak var editorTextView: NSTextView?

    var isVisible: Bool { panel?.isVisible == true }

    var primaryActionButtonTitleForTesting: String? {
        activeMode == .optimization ? replaceButton?.title : applyButton?.title
    }

    var metaLabelTextForTesting: String? { optimizationMetaLabel?.stringValue }

    var currentThemeProfileForTesting: HostThemeProfile { currentTheme }
    var currentPanelAppearanceNameForTesting: NSAppearance.Name? { panel?.appearance?.name }
    var panelForTesting: NSPanel? { panel }

    func setTheme(_ profile: HostThemeProfile) {
        currentTheme = profile
        guard let panel else { return }
        let targetAppearance = HostThemePalette.appearance(for: profile)
        if panel.appearance != targetAppearance {
            panel.appearance = targetAppearance
        }
        containerView?.themeProfile = profile
        loadingBar?.theme = profile
        let accent = HostThemePalette.accentColor(for: profile)
        (applyButton as? PrimaryPopoverButton)?.accentColor = accent
        (replaceButton as? PrimaryPopoverButton)?.accentColor = accent
        if let scrollView {
            scrollView.backgroundColor = HostThemePalette.editorBackgroundColor(for: profile)
        }
        if let editorTextView {
            editorTextView.textColor = HostThemePalette.primaryLabelColor(for: profile)
            editorTextView.insertionPointColor = accent
        }
    }

    func close() {
        latestRequest += 1
        isHiddenForHost = false
        onCancelRequest?()
        retireLoadingBar()
        panel?.orderOut(nil)
        panel = nil
        activeMode = nil
        currentSnapshot = nil
        currentRecommendation = nil
        currentOptimization = nil
        appliedDraft = nil
        draftAwaitingConfirmation = nil
    }

    /// Puts the popover away while its app is not in front; `showAgainIfHidden` brings it back.
    func hideWithoutCancelling() {
        guard let panel, panel.isVisible else { return }
        isHiddenForHost = true
        panel.orderOut(nil)
    }

    /// Brings back a popover hidden with its app, without taking keyboard focus.
    func showAgainIfHidden() {
        guard isHiddenForHost, let panel else { return }
        isHiddenForHost = false
        panel.orderFrontRegardless()
    }

    // MARK: - Requests

    /// A request first reads the prompt on the Accessibility queue, when there is no network request
    /// to cancel yet. Its ticket lets the caller drop it after Cancel, Close or a newer request.
    func beginRequest() -> Int {
        latestRequest += 1
        return latestRequest
    }

    func isCurrentRequest(_ ticket: Int) -> Bool { ticket == latestRequest }

    // MARK: - Loading Progress

    /// Shows the full bar for a moment before the result replaces it.
    func finishLoading(then present: @escaping () -> Void) {
        guard loadingBar != nil, let loadingPanel = panel, loadingPanel.isVisible else {
            present()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            // Closed, cancelled or replaced while the bar was filling: the result is no longer wanted.
            guard let self, self.panel === loadingPanel else { return }
            present()
        }
    }

    private func retireLoadingBar() {
        loadingBar?.stopAnimating()
        loadingBar = nil
    }

    private func presentLoading(
        mode: Mode,
        title: String,
        symbolName: String,
        hostLabel: String,
        message: String,
        anchor: NSView?,
        width: CGFloat,
        progress: AdvisorRunProgress
    ) {
        let header = makeHeader(title: title, symbolName: symbolName, hostLabel: hostLabel)
        let label = makeLabel(message, size: 12, color: .labelColor)
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let bar = AdvisorLoadingBarView(run: progress, theme: currentTheme)
        let cancelBtn = makeButton(title: "Cancel", style: .secondary) { [weak self] in
            self?.close()
        }
        let footer = NSStackView(views: [NSView(), cancelBtn])
        footer.orientation = .horizontal

        let stack = NSStackView(views: [header, label, bar, footer])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        // Widen to show the model name in full, but only up to a point.
        let fittedWidth = min(max(width, ceil(label.intrinsicContentSize.width) + 32), 520)
        let fittedHeight = ceil(stack.fittingSize.height) + 28

        presentPanel(mode: mode, allowsKeyFocus: false, anchor: anchor, size: CGSize(width: fittedWidth, height: fittedHeight)) { root in
            self.statusLabel = label
            self.loadingBar = bar
            root.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
                stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
                stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
                stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
                header.widthAnchor.constraint(equalTo: stack.widthAnchor),
                label.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
                bar.widthAnchor.constraint(equalTo: stack.widthAnchor),
                footer.widthAnchor.constraint(equalTo: stack.widthAnchor),
            ])
        }
    }

    // MARK: - Recommendation Popover

    func showRecommendationLoading(anchor: NSView?, host: TargetHostApp, modelName: String, progress: AdvisorRunProgress) {
        presentLoading(
            mode: .recommendation,
            title: "AI Model Recommendation",
            symbolName: "sparkles",
            hostLabel: host.shortLabel,
            message: "Analyzing unsent prompt with \(modelName)…",
            anchor: anchor,
            width: 410,
            progress: progress
        )
    }

    func showRecommendationResult(
        _ rec: ModelRecommendation,
        snapshot: PromptSnapshot,
        anchor: NSView?
    ) {
        currentRecommendation = rec
        currentSnapshot = snapshot

        let alreadySelected = snapshot.currentModelID == rec.recommendedModelID
            && (snapshot.currentEffort == nil || snapshot.currentEffort == rec.reasoningEffort)

        presentPanel(mode: .recommendation, allowsKeyFocus: false, anchor: anchor, size: CGSize(width: 430, height: 315)) { root in
            let header = makeHeader(
                title: "AI Model Recommendation",
                symbolName: "sparkles",
                hostLabel: snapshot.host.shortLabel
            )

            let grid = NSStackView()
            grid.orientation = .vertical
            grid.alignment = .leading
            grid.spacing = 7

            let effortLabel = CurrentModelMatcher.label(forEffort: rec.reasoningEffort)
            grid.addArrangedSubview(makeKeyValueRow(
                key: "Recommended model:",
                value: rec.recommendedModelName,
                badgeColor: HostThemePalette.accentColor(for: currentTheme)
            ))
            grid.addArrangedSubview(makeKeyValueRow(
                key: "Reasoning effort:",
                value: effortLabel,
                badgeColor: .systemIndigo
            ))
            grid.addArrangedSubview(makeComplexityRow(score: rec.complexityScore))
            grid.addArrangedSubview(makeKeyValueRow(
                key: "Confidence:",
                value: rec.confidence.rawValue,
                badgeColor: confidenceColor(rec.confidence)
            ))

            let explanationLabel = makeLabel(rec.explanation, size: 12, color: .labelColor, wraps: true)
            explanationLabel.isSelectable = true
            explanationLabel.maximumNumberOfLines = 6

            var subNotes: [String] = []
            if let current = snapshot.currentModelDisplayName ?? snapshot.currentModelID {
                let eff = snapshot.currentEffort.map { " \(CurrentModelMatcher.label(forEffort: $0))" } ?? ""
                subNotes.append("Current: \(current)\(eff)")
            }
            if let impact = rec.usageImpact, !impact.isEmpty {
                subNotes.append(impact)
            }
            let metaText = subNotes.joined(separator: " · ")

            let imgCount = snapshot.attachments.filter { $0.kind == .image }.count
            let hasChat = snapshot.conversationContext?.isEmpty == false
            let contextStatus: String
            if imgCount > 0 && hasChat {
                contextStatus = "\(imgCount) image\(imgCount == 1 ? "" : "s") + chat context"
            } else if imgCount > 0 {
                contextStatus = "\(imgCount) image\(imgCount == 1 ? "" : "s")"
            } else {
                contextStatus = hasChat ? "Chat context included" : "Draft only"
            }
            let footerMeta = makeLabel(
                "\(contextStatus) · \(rec.evaluatedByModel) · \(String(format: "%.1fs", rec.latencySeconds))",
                size: 10.5,
                color: .tertiaryLabelColor
            )

            let applyTitle = alreadySelected ? "Already Selected" : "Apply Recommendation"
            let applyBtn = makeButton(title: applyTitle, style: .primary) { [weak self] in
                guard let self, let rec = self.currentRecommendation else { return }
                self.applyButton?.isEnabled = false
                self.applyButton?.title = "Applying…"
                self.onApplyRecommendation?(rec, snapshot.host)
            }
            applyBtn.isEnabled = !alreadySelected
            self.applyButton = applyBtn

            let retryBtn = makeButton(title: "Retry", style: .secondary) { [weak self] in
                self?.onRetryRequest?(.recommendation)
            }
            let closeBtn = makeButton(title: "Close", style: .secondary) { [weak self] in
                self?.close()
            }

            let actions = NSStackView(views: [applyBtn, NSView(), retryBtn, closeBtn])
            actions.orientation = .horizontal
            actions.spacing = 8

            var stackViews: [NSView] = [header, grid, explanationLabel]
            if !metaText.isEmpty {
                let noteLabel = makeLabel(metaText, size: 11, color: .secondaryLabelColor, wraps: true)
                stackViews.append(noteLabel)
            }
            stackViews.append(footerMeta)
            stackViews.append(actions)

            let stack = NSStackView(views: stackViews)
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 10
            stack.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
                stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
                stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
                stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
                header.widthAnchor.constraint(equalTo: stack.widthAnchor),
                explanationLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
                actions.widthAnchor.constraint(equalTo: stack.widthAnchor),
            ])
        }
    }

    func markRecommendationApplied(success: Bool, message: String? = nil) {
        guard activeMode == .recommendation else { return }
        if success {
            applyButton?.title = "Applied ✓"
            applyButton?.isEnabled = false
            if let message {
                statusLabel?.stringValue = message
            }
        } else {
            applyButton?.title = "Apply Recommendation"
            applyButton?.isEnabled = true
            if let message {
                statusLabel?.stringValue = message
            }
        }
    }

    // MARK: - Optimization Popover

    func showOptimizationLoading(anchor: NSView?, host: TargetHostApp, modelName: String, progress: AdvisorRunProgress) {
        presentLoading(
            mode: .optimization,
            title: "AI Prompt Optimizer",
            symbolName: "wand.and.stars",
            hostLabel: host.shortLabel,
            message: "Optimizing prompt with \(modelName)…",
            anchor: anchor,
            width: 430,
            progress: progress
        )
    }

    func showOptimizationResult(
        _ result: PromptOptimizationResult,
        snapshot: PromptSnapshot,
        anchor: NSView?
    ) {
        currentOptimization = result
        currentSnapshot = snapshot
        appliedDraft = nil
        draftAwaitingConfirmation = nil

        presentPanel(mode: .optimization, allowsKeyFocus: true, anchor: anchor, size: CGSize(width: 560, height: 420)) { root in
            let header = makeHeader(
                title: "Optimized Prompt",
                symbolName: "wand.and.stars",
                hostLabel: snapshot.host.shortLabel
            )

            let accent = HostThemePalette.accentColor(for: currentTheme)
            let scrollView = NSScrollView()
            scrollView.hasVerticalScroller = true
            scrollView.borderType = .bezelBorder
            scrollView.drawsBackground = true
            scrollView.backgroundColor = HostThemePalette.editorBackgroundColor(for: currentTheme)
            scrollView.translatesAutoresizingMaskIntoConstraints = false
            self.scrollView = scrollView

            let textView = NSTextView()
            textView.isEditable = true
            textView.isSelectable = true
            textView.isRichText = false
            textView.font = .systemFont(ofSize: 12.5)
            textView.textColor = HostThemePalette.primaryLabelColor(for: currentTheme)
            textView.insertionPointColor = accent
            textView.drawsBackground = false
            textView.textContainerInset = NSSize(width: 8, height: 8)
            textView.string = result.optimizedPrompt
            textView.autoresizingMask = [.width]
            scrollView.documentView = textView
            self.editorTextView = textView

            let warning = makeLabel("", size: 12, color: .labelColor, wraps: true)
            warning.isHidden = true
            self.warningLabel = warning

            let changesText = result.changesSummary.isEmpty
                ? "Refined clarity, structure, and token efficiency while preserving intent."
                : result.changesSummary.prefix(3).map { "• \($0)" }.joined(separator: "\n")
            let changesLabel = makeLabel(changesText, size: 11, color: .secondaryLabelColor, wraps: true)
            changesLabel.maximumNumberOfLines = 4

            var metaBadges: [String] = []
            let imgCount = snapshot.attachments.filter { $0.kind == .image }.count
            let fileCount = snapshot.attachments.filter { $0.kind == .file }.count
            if imgCount > 0 {
                metaBadges.append("\(imgCount) image\(imgCount == 1 ? "" : "s")")
            }
            if fileCount > 0 {
                metaBadges.append("\(fileCount) file\(fileCount == 1 ? "" : "s")")
            }
            if snapshot.conversationContext?.isEmpty == false {
                metaBadges.append("Chat context")
            }
            let badgePrefix = metaBadges.isEmpty ? "" : "\(metaBadges.joined(separator: " · ")) · "
            let deltaInfo = "\(badgePrefix)Draft: \(result.originalPrompt.count) → \(result.optimizedPrompt.count) chars · \(result.optimizedByModel) · \(String(format: "%.1fs", result.latencySeconds))"
            let metaLabel = makeLabel(deltaInfo, size: 10.5, color: .tertiaryLabelColor)
            self.optimizationMetaLabel = metaLabel

            let applyTitle = applyDraftTitle(for: snapshot.host)
            let replaceBtn = makeButton(title: applyTitle, style: .primary) { [weak self] in
                self?.triggerReplaceDraft()
            }
            replaceBtn.toolTip = "Replace the unsent draft in \(snapshot.host.displayName) without submitting"
            self.replaceButton = replaceBtn

            let restoreBtn = makeButton(title: "Restore Original", style: .secondary) { [weak self] in
                self?.restoreDraft()
            }
            restoreBtn.isHidden = true
            self.restoreButton = restoreBtn

            let copyBtn = makeButton(title: "Copy", style: .secondary) { [weak self] in
                guard let text = self?.editorTextView?.string ?? self?.currentOptimization?.optimizedPrompt else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                self?.copyButton?.title = "Copied ✓"
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    self?.copyButton?.title = "Copy"
                }
            }
            self.copyButton = copyBtn

            let retryBtn = makeButton(title: "Re-optimize", style: .secondary) { [weak self] in
                self?.onRetryRequest?(.optimization)
            }
            let closeBtn = makeButton(title: "Close", style: .secondary) { [weak self] in
                self?.close()
            }

            let actions = NSStackView(views: [replaceBtn, restoreBtn, copyBtn, NSView(), retryBtn, closeBtn])
            actions.orientation = .horizontal
            actions.spacing = 8

            let stack = NSStackView(views: [header, scrollView, warning, changesLabel, metaLabel, actions])
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 8
            stack.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
                stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
                stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
                stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
                header.widthAnchor.constraint(equalTo: stack.widthAnchor),
                scrollView.widthAnchor.constraint(equalTo: stack.widthAnchor),
                scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 200),
                changesLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
                warning.widthAnchor.constraint(equalTo: stack.widthAnchor),
                actions.widthAnchor.constraint(equalTo: stack.widthAnchor),
            ])
        }
    }

    private func applyDraftTitle(for host: TargetHostApp) -> String {
        "Apply to \(host.shortLabel)"
    }

    private func restoreDraft() {
        guard var expected = currentSnapshot, let appliedDraft, let panel else { return }
        // Only undo the text we actually applied. The review editor can change independently.
        expected.promptText = appliedDraft.replacement
        let ticket = latestRequest
        restoreButton?.isEnabled = false
        warningLabel?.isHidden = true
        onReplaceDraft?(appliedDraft.original, expected, false) { [weak self, weak panel] result in
            guard let self, let panel, self.panel === panel, self.isCurrentRequest(ticket) else { return }
            self.restoreButton?.isEnabled = true
            switch result {
            case .replaced:
                self.currentSnapshot?.promptText = appliedDraft.original
                self.appliedDraft = nil
                self.replaceButton?.title = self.applyDraftTitle(for: expected.host)
                self.replaceButton?.isEnabled = true
                self.restoreButton?.isHidden = true
                return
            case .draftChanged:
                self.warningLabel?.stringValue = "The draft changed after Apply. Restore skipped to keep your newer edits."
            case .cancelledForTyping:
                self.warningLabel?.stringValue = "You were typing. Try Restore Original again when ready."
            case .failed(let message):
                self.warningLabel?.stringValue = message
            }
            self.warningLabel?.isHidden = false
        }
    }

    private func triggerReplaceDraft() {
        guard var snap = currentSnapshot, let panel else { return }
        let editedText = editorTextView?.string ?? currentOptimization?.optimizedPrompt ?? ""
        guard !editedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        replaceButton?.isEnabled = false
        replaceButton?.title = "Applying…"
        warningLabel?.isHidden = true

        let applyTitle = applyDraftTitle(for: snap.host)
        // Each Overwrite confirms just the draft that triggered its warning, once.
        if let draftAwaitingConfirmation { snap.promptText = draftAwaitingConfirmation }
        draftAwaitingConfirmation = nil
        let ticket = latestRequest
        onReplaceDraft?(editedText, snap, false) { [weak self, weak panel] result in
            guard let self, let panel, self.panel === panel, self.isCurrentRequest(ticket) else { return }
            switch result {
            case .replaced(let previousText):
                self.appliedDraft = (original: previousText, replacement: editedText)
                self.replaceButton?.title = "Applied to \(snap.host.shortLabel) ✓"
                self.replaceButton?.isEnabled = false
                self.restoreButton?.isHidden = false
                self.restoreButton?.isEnabled = true
                self.warningLabel?.isHidden = true
            case .draftChanged(let currentText):
                self.draftAwaitingConfirmation = currentText
                let overwriteTitle = "Overwrite in \(snap.host.shortLabel)"
                self.replaceButton?.title = overwriteTitle
                self.replaceButton?.isEnabled = true
                self.warningLabel?.stringValue = "Your draft changed. Choose ‘\(overwriteTitle)’ to replace the current draft."
                self.warningLabel?.isHidden = false
            case .cancelledForTyping:
                self.replaceButton?.title = applyTitle
                self.replaceButton?.isEnabled = true
                self.warningLabel?.stringValue = "Replacement paused while typing was active. Click '\(applyTitle)' when ready."
                self.warningLabel?.isHidden = false
            case .failed(let msg):
                self.replaceButton?.title = applyTitle
                self.replaceButton?.isEnabled = true
                self.warningLabel?.stringValue = msg
                self.warningLabel?.isHidden = false
            }
        }
    }

    // MARK: - Error / Empty Notice Popover

    func showMessage(
        mode: Mode,
        title: String,
        message: String,
        host: TargetHostApp,
        anchor: NSView?,
        allowRetry: Bool
    ) {
        presentPanel(mode: mode, allowsKeyFocus: false, anchor: anchor, size: CGSize(width: 390, height: 170)) { root in
            let header = makeHeader(
                title: title,
                symbolName: mode == .recommendation ? "sparkles" : "wand.and.stars",
                hostLabel: host.shortLabel
            )
            let msgLabel = makeLabel(message, size: 12, color: .labelColor, wraps: true)
            msgLabel.isSelectable = true

            var buttons: [NSView] = []
            if allowRetry {
                buttons.append(makeButton(title: "Retry", style: .primary) { [weak self] in
                    self?.onRetryRequest?(mode)
                })
            }
            buttons.append(makeButton(title: "Settings…", style: .secondary) { [weak self] in
                self?.close()
                self?.onOpenSettings?()
            })
            buttons.append(NSView())
            buttons.append(makeButton(title: "Close", style: .secondary) { [weak self] in
                self?.close()
            })
            let actions = NSStackView(views: buttons)
            actions.orientation = .horizontal
            actions.spacing = 8

            let stack = NSStackView(views: [header, msgLabel, actions])
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 12
            stack.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
                stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
                stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
                stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
                header.widthAnchor.constraint(equalTo: stack.widthAnchor),
                msgLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
                actions.widthAnchor.constraint(equalTo: stack.widthAnchor),
            ])
        }
    }

    func showAccessibilityGuide(
        anchor: NSView?,
        host: TargetHostApp,
        onOpenSettings: @escaping () -> Void,
        onRestartApp: @escaping () -> Void
    ) {
        presentPanel(mode: .recommendation, allowsKeyFocus: false, anchor: anchor, size: CGSize(width: 440, height: 235)) { root in
            let header = makeHeader(
                title: "Accessibility Access Required",
                symbolName: "lock.shield",
                hostLabel: host.shortLabel
            )
            let body = makeLabel(
                "Enable Codex Model Bar.app in System Settings → Privacy & Security → Device Control and Data Access (or Accessibility) so the toolbar can read drafts and switch models.\n\nAlready enabled? After an app update or signature change, macOS keeps the previous signature cached. Select Codex Model Bar.app, click – to remove the stale entry, click + to add it again, then click Restart App.",
                size: 12,
                color: .labelColor,
                wraps: true
            )
            body.isSelectable = true

            let openBtn = makeButton(title: "Open Privacy Settings", style: .primary) {
                onOpenSettings()
            }
            let restartBtn = makeButton(title: "Restart App", style: .secondary) {
                onRestartApp()
            }
            let closeBtn = makeButton(title: "Close", style: .secondary) { [weak self] in
                self?.close()
            }
            let actions = NSStackView(views: [openBtn, restartBtn, NSView(), closeBtn])
            actions.orientation = .horizontal
            actions.spacing = 8

            let stack = NSStackView(views: [header, body, actions])
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 12
            stack.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
                stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
                stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
                stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
                header.widthAnchor.constraint(equalTo: stack.widthAnchor),
                body.widthAnchor.constraint(equalTo: stack.widthAnchor),
                actions.widthAnchor.constraint(equalTo: stack.widthAnchor),
            ])
        }
    }

    // MARK: - Presentation & UI Helpers

    private func presentPanel(
        mode: Mode,
        allowsKeyFocus: Bool,
        anchor: NSView?,
        size: CGSize,
        build: (NSView) -> Void
    ) {
        retireLoadingBar()
        panel?.orderOut(nil)
        isHiddenForHost = false
        activeMode = mode

        let newPanel = AdvisorPopoverPanel(allowsKeyFocus: allowsKeyFocus)
        newPanel.appearance = HostThemePalette.appearance(for: currentTheme)
        newPanel.onClose = { [weak self] in self?.close() }

        let container = ThemedPopoverContainerView(frame: NSRect(origin: .zero, size: size))
        container.blendingMode = .behindWindow
        container.state = .active
        container.themeProfile = currentTheme
        self.containerView = container

        build(container)
        newPanel.contentView = container
        newPanel.showAnchored(to: anchor, preferredSize: size)
        panel = newPanel
    }

    private func makeHeader(title: String, symbolName: String, hostLabel: String) -> NSView {
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
        icon.contentTintColor = HostThemePalette.accentColor(for: currentTheme)
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 15),
            icon.heightAnchor.constraint(equalToConstant: 15),
        ])

        let titleField = NSTextField(labelWithString: title)
        titleField.font = .systemFont(ofSize: 13, weight: .semibold)
        titleField.textColor = HostThemePalette.primaryLabelColor(for: currentTheme)

        let hostPill = makePill(
            hostLabel,
            background: HostThemePalette.hostBadgeFill(for: currentTheme),
            textColor: HostThemePalette.secondaryLabelColor(for: currentTheme)
        )

        let gearBtn = NSButton()
        gearBtn.isBordered = false
        gearBtn.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: "Advisor Settings")
        gearBtn.toolTip = "Advisor & Provider Settings…"
        let gearAction = ActionClosure { [weak self] in
            self?.close()
            self?.onOpenSettings?()
        }
        gearBtn.target = gearAction
        gearBtn.action = #selector(ActionClosure.invoke)
        objc_setAssociatedObject(gearBtn, &ActionClosure.assocKey, gearAction, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)

        let closeBtn = NSButton()
        closeBtn.isBordered = false
        closeBtn.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Close")
        closeBtn.toolTip = "Close (Esc)"
        let closeAction = ActionClosure { [weak self] in
            self?.close()
        }
        closeBtn.target = closeAction
        closeBtn.action = #selector(ActionClosure.invoke)
        objc_setAssociatedObject(closeBtn, &ActionClosure.assocKey, closeAction, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)

        let bar = NSStackView(views: [icon, titleField, hostPill, NSView(), gearBtn, closeBtn])
        bar.orientation = .horizontal
        bar.alignment = .centerY
        bar.spacing = 6
        return bar
    }

    private func makeKeyValueRow(key: String, value: String, badgeColor: NSColor) -> NSView {
        let keyField = makeLabel(key, size: 12, color: .secondaryLabelColor)
        keyField.font = .systemFont(ofSize: 12, weight: .medium)
        let pill = makePill(value, background: badgeColor.withAlphaComponent(0.16), textColor: badgeColor)
        let row = NSStackView(views: [keyField, pill, NSView()])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        return row
    }

    private func makeComplexityRow(score: Int) -> NSView {
        let keyField = makeLabel("Complexity:", size: 12, color: .secondaryLabelColor)
        keyField.font = .systemFont(ofSize: 12, weight: .medium)
        let scoreField = NSTextField(labelWithString: "\(score)/10")
        scoreField.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        let level = NSLevelIndicator(frame: NSRect(x: 0, y: 0, width: 90, height: 12))
        level.levelIndicatorStyle = .discreteCapacity
        level.minValue = 0
        level.maxValue = 10
        level.warningValue = 7
        level.criticalValue = 9
        level.integerValue = score
        level.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([level.widthAnchor.constraint(equalToConstant: 90)])

        let row = NSStackView(views: [keyField, scoreField, level, NSView()])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    private func makePill(_ text: String, background: NSColor, textColor: NSColor) -> NSView {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: 11.5, weight: .semibold)
        field.textColor = textColor
        field.translatesAutoresizingMaskIntoConstraints = false

        let pill = ThemedPillView(backgroundColor: background)
        pill.addSubview(field)
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: pill.topAnchor, constant: 2),
            field.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -2),
            field.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 7),
            field.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -7),
        ])
        return pill
    }

    private func confidenceColor(_ confidence: RecommendationConfidence) -> NSColor {
        switch confidence {
        case .high: return .systemGreen
        case .medium: return .systemOrange
        case .low: return .systemRed
        }
    }

    private func makeLabel(_ text: String, size: CGFloat, color: NSColor, wraps: Bool = false) -> NSTextField {
        let field = wraps ? NSTextField(wrappingLabelWithString: text) : NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: size)
        field.textColor = color
        return field
    }

    private enum ButtonStyle { case primary, secondary }

    private func makeButton(title: String, style: ButtonStyle, action: @escaping () -> Void) -> NSButton {
        let btn: NSButton
        switch style {
        case .primary:
            let primary = PrimaryPopoverButton(title: title, target: nil, action: nil)
            primary.accentColor = HostThemePalette.accentColor(for: currentTheme)
            primary.setContentHuggingPriority(.required, for: .horizontal)
            primary.setContentCompressionResistancePriority(.required, for: .horizontal)
            btn = primary
        case .secondary:
            let secondary = NSButton(title: title, target: nil, action: nil)
            secondary.bezelStyle = .rounded
            secondary.controlSize = .regular
            btn = secondary
        }
        let wrapper = ActionClosure(action)
        btn.target = wrapper
        btn.action = #selector(ActionClosure.invoke)
        objc_setAssociatedObject(btn, &ActionClosure.assocKey, wrapper, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return btn
    }
}

/// Appearance-aware backdrop container for advisor popovers.
private final class ThemedPopoverContainerView: NSVisualEffectView {
    var themeProfile = HostThemeProfile(host: .codex, mode: .light, surfaceHex: nil, source: "default") {
        didSet {
            guard oldValue != themeProfile else { return }
            refreshChrome()
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        refreshChrome()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshChrome()
    }

    private func refreshChrome() {
        let profile = themeProfile
        material = HostThemePalette.popoverMaterial(for: profile)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = HostThemePalette.surfaceOverlayColor(for: profile).cgColor
            layer?.borderColor = HostThemePalette.borderColor(for: profile).cgColor
        }
    }
}

private final class ThemedPillView: NSView {
    private let fillColor: NSColor

    init(backgroundColor: NSColor) {
        self.fillColor = backgroundColor
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 5
        refreshFill()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshFill()
    }

    private func refreshFill() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = fillColor.cgColor
        }
    }
}

/// Prominent accent-filled CTA button that stays clearly highlighted inside non-activating floating panels.
private final class PrimaryPopoverButton: NSButton {
    var accentColor: NSColor = .controlAccentColor {
        didSet { updateAppearance() }
    }

    override var title: String {
        didSet { updateAppearance() }
    }

    override var isEnabled: Bool {
        didSet { updateAppearance() }
    }

    override var isHighlighted: Bool {
        didSet { updateAppearance() }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: base.width + 22, height: max(26, base.height + 6))
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func configure() {
        isBordered = false
        wantsLayer = true
        font = .systemFont(ofSize: 12.5, weight: .semibold)
        keyEquivalent = ""
        layer?.cornerRadius = 6
        updateAppearance()
    }

    private func updateAppearance() {
        let accent = accentColor
        let alpha: CGFloat = !isEnabled ? 0.45 : (isHighlighted ? 0.78 : 1.0)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = accent.withAlphaComponent(alpha).cgColor
        }

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .foregroundColor: NSColor.white.withAlphaComponent(isEnabled ? 1.0 : 0.85),
                .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
                .paragraphStyle: paragraph,
            ]
        )
        invalidateIntrinsicContentSize()
    }
}

private final class ActionClosure: NSObject {
    static var assocKey: UInt8 = 0
    private let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    @objc func invoke() { handler() }
}

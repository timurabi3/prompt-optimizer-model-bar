import AppKit
import CodexModelBarCore

/// Native configuration window allowing independent AI providers, models,
/// reasoning depths, endpoints, and Keychain credentials for Model Evaluation vs. Prompt Optimization.
final class AdvisorSettingsWindowController: NSWindowController, NSComboBoxDelegate {
    private static let timeoutPresets: [(seconds: Double, title: String)] = [
        (45, "45 seconds"),
        (60, "60 seconds"),
        (90, "90 seconds"),
        (120, "120 seconds (2 min)"),
        (180, "180 seconds (3 min)"),
        (240, "240 seconds (4 min)"),
        (300, "300 seconds (5 min)"),
    ]
    private final class FlippedDocumentView: NSView {
        override var isFlipped: Bool { true }
    }
    enum TaskSection {
        case evaluation
        case optimization
    }

    private final class TaskSectionControls {
        let section: TaskSection
        var provider: AdvisorProvider
        let providerPopup = NSPopUpButton()
        let keyButton = NSButton(title: "API Key…", target: nil, action: nil)
        let transportPopup = NSPopUpButton()
        let modelCombo = NSComboBox()
        var modelRefresh: (id: UUID, message: String)?
        let refreshButton = NSButton(title: "Refresh", target: nil, action: nil)
        let effortControl = NSSegmentedControl(
            labels: GeminiReasoningLevel.allCases.map(\.displayName),
            trackingMode: .selectOne,
            target: nil,
            action: nil
        )
        let endpointField = NSTextField()
        let timeoutPopup = NSPopUpButton()
        let testButton: NSButton

        init(section: TaskSection, defaultProvider: AdvisorProvider = .gemini, testTitle: String) {
            self.section = section
            self.provider = defaultProvider
            self.testButton = NSButton(title: testTitle, target: nil, action: nil)
        }

        var defaultModelForSection: String {
            section == .evaluation ? provider.defaultEvalModel : provider.defaultOptModel
        }
    }

    private let geminiClient: GeminiClient
    private let keyReader: (KeychainStore.Account) -> String?
    private let keyWriter: (String?, KeychainStore.Account) -> Bool
    private let keyDeleter: (KeychainStore.Account) -> Bool

    private let evalControls = TaskSectionControls(section: .evaluation, testTitle: "Test Evaluation")
    private let optControls = TaskSectionControls(section: .optimization, testTitle: "Test Optimization")

    // Credentials & shared controls
    private let keyProviderPopup = NSPopUpButton()
    private let apiKeyField = NSSecureTextField()
    private let keyStatusLabel = NSTextField(labelWithString: "")
    private let includeContextCheckbox = NSButton(checkboxWithTitle: "Include visible conversation context when accessible", target: nil, action: nil)
    private let agyPathField = NSTextField()
    private let statusLabel = NSTextField(wrappingLabelWithString: "Checking available AI providers…")
    private let testStatusLabel = NSTextField(wrappingLabelWithString: "")
    private var activeTest: (id: UUID, section: TaskSection, message: String)?
    private let scrollView = NSScrollView()
    private let settingsStack = NSStackView()

    private var promptBarCheckboxes: [TargetHostApp: NSButton] = [:]

    /// Called after Save, once the new preferences are stored, so the bars can follow them at once.
    var onSettingsSaved: (() -> Void)?

    private var discoveredGeminiModels: [String] = []
    private var discoveredOllamaModels: [String] = []

    var currentEvaluationConfigForTesting: GeminiTaskConfiguration {
        currentConfig(from: evalControls)
    }

    var currentOptimizationConfigForTesting: GeminiTaskConfiguration {
        currentConfig(from: optControls)
    }

    init(
        geminiClient: GeminiClient = GeminiClient(),
        keyReader: @escaping (KeychainStore.Account) -> String? = KeychainStore.read,
        keyWriter: @escaping (String?, KeychainStore.Account) -> Bool = KeychainStore.write,
        keyDeleter: @escaping (KeychainStore.Account) -> Bool = KeychainStore.delete
    ) {
        self.geminiClient = geminiClient
        self.keyReader = keyReader
        self.keyWriter = keyWriter
        self.keyDeleter = keyDeleter

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Prompt Advisor & Optimizer Settings"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        buildUI()
        loadValues()
        contentViewSizeFit()
        window.center()
        refreshBackendStatus()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show() {
        loadValues()
        contentViewSizeFit()
        refreshBackendStatus()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func isPromptBarCheckboxOnForTesting(_ host: TargetHostApp) -> Bool {
        promptBarCheckboxes[host]?.state == .on
    }

    func setPromptBarCheckboxForTesting(_ enabled: Bool, host: TargetHostApp) {
        promptBarCheckboxes[host]?.state = enabled ? .on : .off
    }

    var promptBarCheckboxHostsForTesting: [TargetHostApp] {
        TargetHostApp.allCases.filter { promptBarCheckboxes[$0] != nil }
    }

    func enterKeyForTesting(_ value: String, provider: AdvisorProvider) {
        selectProviderItem(provider, in: keyProviderPopup)
        apiKeyField.stringValue = value
    }

    func saveForTesting() { saveAndClose() }

    func resetDefaultsForTesting() { resetDefaults() }

    func selectProviderForTesting(_ provider: AdvisorProvider, section: TaskSection) {
        let controls = sectionControls(for: section)
        selectProviderItem(provider, in: controls.providerPopup)
        applyProviderChange(for: controls, to: provider)
    }

    func isTransportEnabledForTesting(section: TaskSection) -> Bool {
        sectionControls(for: section).transportPopup.isEnabled
    }

    func modelItemsForTesting(section: TaskSection) -> [String] {
        sectionControls(for: section).modelCombo.objectValues.compactMap { $0 as? String }
    }

    func setEndpointForTesting(_ endpoint: String, section: TaskSection) {
        sectionControls(for: section).endpointField.stringValue = endpoint
    }

    func selectModelForTesting(_ model: String, section: TaskSection) {
        let controls = sectionControls(for: section)
        controls.modelCombo.stringValue = model
        syncRecommendedTimeoutFloor(for: controls)
        updateProviderDependentControls(for: controls)
    }

    func selectEffortForTesting(_ level: GeminiReasoningLevel, section: TaskSection) {
        let controls = sectionControls(for: section)
        controls.effortControl.selectedSegment = GeminiReasoningLevel.allCases.firstIndex(of: level) ?? 1
        syncRecommendedTimeoutFloor(for: controls)
        updateProviderDependentControls(for: controls)
    }

    func selectTimeoutForTesting(_ seconds: Double, section: TaskSection) {
        let controls = sectionControls(for: section)
        selectTimeout(seconds, in: controls.timeoutPopup)
    }

    func isEffortEnabledForTesting(section: TaskSection) -> Bool {
        sectionControls(for: section).effortControl.isEnabled
    }

    func keyActionEnabledForTesting(section: TaskSection) -> Bool {
        sectionControls(for: section).keyButton.isEnabled
    }

    @discardableResult
    func saveSectionKeyForTesting(_ value: String, section: TaskSection) -> Bool {
        saveKey(value, for: sectionControls(for: section).provider)
    }

    private func sectionControls(for section: TaskSection) -> TaskSectionControls {
        section == .evaluation ? evalControls : optControls
    }

    private func contentViewSizeFit() {
        guard let window else { return }
        settingsStack.layoutSubtreeIfNeeded()
        let fitting = settingsStack.fittingSize
        if fitting.width > 0 && fitting.height > 0 {
            let availableHeight = (window.screen ?? NSScreen.main)?.visibleFrame.height ?? 800
            window.setContentSize(NSSize(width: max(700, fitting.width + 54), height: min(fitting.height + 88, availableHeight - 80)))
        }
    }

    private func buildUI() {
        guard let contentView = window?.contentView else { return }

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        contentView.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: contentView.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
        ])
        let document = FlippedDocumentView()
        scrollView.documentView = document
        document.translatesAutoresizingMaskIntoConstraints = false
        document.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor).isActive = true
        let rootStack = settingsStack
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 12
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(rootStack)
        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: document.topAnchor, constant: 16),
            rootStack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 18),
            rootStack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -18),
            rootStack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -16),
        ])

        statusLabel.font = .systemFont(ofSize: 11.5)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.preferredMaxLayoutWidth = 630
        rootStack.addArrangedSubview(makeBox(title: "Available Integrations & Keychain Status", content: statusLabel))

        rootStack.addArrangedSubview(makeBox(title: "Prompt Bar — show it in each app", content: makePromptBarSection()))

        rootStack.addArrangedSubview(makeTaskSection(
            title: "Model Evaluation (Recommend Model — prioritizes accuracy & low latency)",
            controls: evalControls
        ))

        rootStack.addArrangedSubview(makeTaskSection(
            title: "Prompt Optimization (Optimize Prompt — prioritizes intelligence & quality)",
            controls: optControls
        ))

        // Credentials & Options
        for provider in AdvisorProvider.keyConfigurableProviders {
            keyProviderPopup.addItem(withTitle: provider.apiKeyLabel)
            keyProviderPopup.lastItem?.representedObject = provider.rawValue
        }
        keyProviderPopup.target = self
        keyProviderPopup.action = #selector(keyProviderChanged)

        let saveKeyBtn = NSButton(title: "Save Key", target: self, action: #selector(saveSelectedAPIKey))
        let clearKeyBtn = NSButton(title: "Clear Key", target: self, action: #selector(clearAPIKey))
        apiKeyField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        apiKeyField.widthAnchor.constraint(equalToConstant: 265).isActive = true

        let keyEntryRow = NSStackView(views: [apiKeyField, saveKeyBtn, clearKeyBtn])
        keyEntryRow.orientation = .horizontal
        keyEntryRow.spacing = 6

        keyStatusLabel.font = .systemFont(ofSize: 11)
        keyStatusLabel.textColor = .secondaryLabelColor

        agyPathField.placeholderString = "~/.gemini/bin/agy (auto-detected if blank)"
        agyPathField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        agyPathField.widthAnchor.constraint(equalToConstant: 430).isActive = true

        let credGrid = NSGridView(views: [
            [makeFormLabel("Key Provider:"), keyProviderPopup],
            [makeFormLabel("API Key (Keychain):"), keyEntryRow],
            [makeFormLabel("Key Status:"), keyStatusLabel],
            [makeFormLabel("Antigravity CLI (agy):"), agyPathField],
        ])
        credGrid.rowSpacing = 8
        credGrid.columnSpacing = 10
        credGrid.column(at: 0).xPlacement = .trailing

        let openDBBtn = NSButton(title: "Open Model Database JSON", target: self, action: #selector(openModelDatabase))
        let resetBtn = NSButton(title: "Reset Defaults", target: self, action: #selector(resetDefaults))
        let utilRow = NSStackView(views: [openDBBtn, NSView(), resetBtn])
        utilRow.orientation = .horizontal
        utilRow.spacing = 8

        testStatusLabel.font = .systemFont(ofSize: 11)
        testStatusLabel.textColor = .secondaryLabelColor
        testStatusLabel.preferredMaxLayoutWidth = 530
        testStatusLabel.maximumNumberOfLines = 3
        testStatusLabel.cell?.truncatesLastVisibleLine = true
        testStatusLabel.isSelectable = true
        testStatusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let miscStack = NSStackView(views: [credGrid, includeContextCheckbox, utilRow])
        miscStack.orientation = .vertical
        miscStack.alignment = .leading
        miscStack.spacing = 9

        rootStack.addArrangedSubview(makeBox(title: "Provider API Keys (macOS Keychain) & Options", content: miscStack))

        let saveBtn = NSButton(title: "Save", target: self, action: #selector(saveAndClose))
        saveBtn.bezelColor = .controlAccentColor
        saveBtn.keyEquivalent = "\r"
        let cancelBtn = NSButton(title: "Cancel", target: self, action: #selector(cancelClose))
        cancelBtn.keyEquivalent = "\u{1b}"
        // Keep the result of a Test, Refresh or keyboard Save in view while scrolling.
        let bottomRow = NSStackView(views: [testStatusLabel, NSView(), cancelBtn, saveBtn])
        bottomRow.orientation = .horizontal
        bottomRow.spacing = 10
        bottomRow.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(bottomRow)
        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(separator)
        NSLayoutConstraint.activate([
            separator.topAnchor.constraint(equalTo: scrollView.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            bottomRow.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 12),
            bottomRow.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 18),
            bottomRow.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -18),
            bottomRow.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -14),
        ])

        for view in rootStack.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
        }
    }

    /// One switch per supported app. Every app starts on; turning one off hides its bar and stops watching that app.
    private func makePromptBarSection() -> NSView {
        let caption = NSTextField(wrappingLabelWithString: "The bar sits under each app's window with the model buttons, Recommend Model and Optimize Prompt. Switch it off for the apps where you don't want it.")
        caption.font = .systemFont(ofSize: 11)
        caption.textColor = .secondaryLabelColor
        caption.preferredMaxLayoutWidth = 630

        var rows: [NSView] = [caption]
        for host in TargetHostApp.allCases {
            let checkbox = NSButton(checkboxWithTitle: host.promptBarSettingTitle, target: nil, action: nil)
            checkbox.setAccessibilityIdentifier("promptBar.\(host.rawValue)")
            promptBarCheckboxes[host] = checkbox
            rows.append(checkbox)
        }
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        return stack
    }

    private func makeTaskSection(title: String, controls: TaskSectionControls) -> NSBox {
        let tag = controls.section == .evaluation ? 0 : 1

        for provider in AdvisorProvider.allCases {
            controls.providerPopup.addItem(withTitle: provider.displayName)
            controls.providerPopup.lastItem?.representedObject = provider.rawValue
        }
        controls.providerPopup.tag = tag
        controls.providerPopup.target = self
        controls.providerPopup.action = #selector(providerPopupChanged(_:))
        controls.keyButton.tag = tag
        controls.keyButton.target = self
        controls.keyButton.action = #selector(editSectionKey(_:))
        let providerRow = NSStackView(views: [controls.providerPopup, controls.keyButton])
        providerRow.orientation = .horizontal
        providerRow.spacing = 6

        for kind in GeminiTransportKind.allCases {
            controls.transportPopup.addItem(withTitle: kind.displayName)
            controls.transportPopup.lastItem?.representedObject = kind.rawValue
        }

        controls.modelCombo.usesDataSource = false
        controls.modelCombo.completes = true
        controls.modelCombo.tag = tag
        controls.modelCombo.delegate = self
        controls.modelCombo.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        controls.modelCombo.widthAnchor.constraint(equalToConstant: 345).isActive = true

        controls.effortControl.tag = tag
        controls.effortControl.target = self
        controls.effortControl.action = #selector(effortControlChanged(_:))

        for preset in Self.timeoutPresets {
            controls.timeoutPopup.addItem(withTitle: preset.title)
            controls.timeoutPopup.lastItem?.representedObject = NSNumber(value: preset.seconds)
        }

        controls.refreshButton.tag = tag
        controls.refreshButton.target = self
        controls.refreshButton.action = #selector(refreshModelsClicked(_:))
        controls.refreshButton.toolTip = "Fetch live models from this provider / local endpoint"

        controls.testButton.tag = tag
        controls.testButton.target = self
        controls.testButton.action = #selector(testSectionClicked(_:))

        let modelRow = NSStackView(views: [controls.modelCombo, controls.refreshButton, controls.testButton])
        modelRow.orientation = .horizontal
        modelRow.spacing = 6

        controls.endpointField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        controls.endpointField.widthAnchor.constraint(equalToConstant: 430).isActive = true

        let grid = NSGridView(views: [
            [makeFormLabel("Provider:"), providerRow],
            [makeFormLabel("Transport:"), controls.transportPopup],
            [makeFormLabel("Model:"), modelRow],
            [makeFormLabel("Reasoning Level:"), controls.effortControl],
            [makeFormLabel("Timeout:"), controls.timeoutPopup],
            [makeFormLabel("Endpoint URL:"), controls.endpointField],
        ])
        grid.rowSpacing = 8
        grid.columnSpacing = 10
        grid.column(at: 0).xPlacement = .trailing
        return makeBox(title: title, content: grid)
    }

    private func makeBox(title: String, content: NSView) -> NSBox {
        let box = NSBox()
        box.title = title
        box.boxType = .primary
        box.titlePosition = .atTop
        content.translatesAutoresizingMaskIntoConstraints = false
        if let container = box.contentView {
            container.addSubview(content)
            NSLayoutConstraint.activate([
                content.topAnchor.constraint(equalTo: container.topAnchor, constant: 9),
                content.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
                content.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
                content.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -9),
            ])
        } else {
            box.contentView = content
        }
        return box
    }

    private func makeFormLabel(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: 12)
        field.alignment = .right
        return field
    }

    private func loadValues() {
        activeTest = nil
        testStatusLabel.stringValue = ""
        applyConfig(AdvisorPreferences.evaluationConfig, to: evalControls)
        applyConfig(AdvisorPreferences.optimizationConfig, to: optControls)
        includeContextCheckbox.state = AdvisorPreferences.includeConversationContext ? .on : .off
        let promptBar = AdvisorPreferences.promptBarSettings
        for (host, checkbox) in promptBarCheckboxes {
            checkbox.state = promptBar.isEnabled(host) ? .on : .off
        }
        agyPathField.stringValue = AdvisorPreferences.configuredAgyBinaryPath ?? ""
        updateKeyFieldStatus()
    }

    private func applyConfig(_ config: GeminiTaskConfiguration, to controls: TaskSectionControls) {
        invalidateRefresh(for: controls)
        controls.provider = config.provider
        selectProviderItem(config.provider, in: controls.providerPopup)
        selectTransport(config.transport, in: controls.transportPopup)
        populateModelList(for: controls, extraDiscovered: discoveredModelsForProvider(config.provider))
        controls.modelCombo.stringValue = config.model
        controls.effortControl.selectedSegment = GeminiReasoningLevel.allCases.firstIndex(of: config.reasoningLevel) ?? 1
        controls.endpointField.stringValue = config.endpointURL.isEmpty ? config.provider.defaultEndpoint : config.endpointURL
        controls.endpointField.placeholderString = config.provider.defaultEndpoint
        selectTimeout(config.timeoutSeconds, in: controls.timeoutPopup)
        updateProviderDependentControls(for: controls)
    }

    private func applyProviderChange(for controls: TaskSectionControls, to newProvider: AdvisorProvider) {
        invalidateRefresh(for: controls)
        if let test = activeTest, test.section == controls.section {
            if testStatusLabel.stringValue == test.message { testStatusLabel.stringValue = "" }
            activeTest = nil
        }
        let oldProvider = controls.provider
        controls.provider = newProvider

        let currentModel = controls.modelCombo.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let shouldSwapModel = currentModel.isEmpty
            || currentModel == oldProvider.defaultEvalModel
            || currentModel == oldProvider.defaultOptModel
            || oldProvider.curatedModels.contains(currentModel)
            || newProvider != oldProvider

        populateModelList(for: controls, extraDiscovered: discoveredModelsForProvider(newProvider))
        if shouldSwapModel {
            controls.modelCombo.stringValue = controls.defaultModelForSection
            if newProvider == .gemini {
                let defaultLevel: GeminiReasoningLevel = controls.section == .evaluation ? .medium : .xhigh
                controls.effortControl.selectedSegment = GeminiReasoningLevel.allCases.firstIndex(of: defaultLevel) ?? 1
            }
        }

        let currentEndpoint = controls.endpointField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let knownDefaults = Set(AdvisorProvider.allCases.map(\.defaultEndpoint))
        if newProvider != oldProvider || currentEndpoint.isEmpty || knownDefaults.contains(currentEndpoint) {
            controls.endpointField.stringValue = newProvider.defaultEndpoint
        }
        controls.endpointField.placeholderString = newProvider.defaultEndpoint
        syncRecommendedTimeoutFloor(for: controls)
        updateProviderDependentControls(for: controls)
    }

    private func populateModelList(for controls: TaskSectionControls, extraDiscovered: [String]) {
        let current = controls.modelCombo.stringValue
        let items = GeminiClient.uniquePreservingOrder(controls.provider.curatedModels + extraDiscovered)
        controls.modelCombo.removeAllItems()
        if !items.isEmpty {
            controls.modelCombo.addItems(withObjectValues: items)
        }
        controls.modelCombo.stringValue = current
    }

    private func discoveredModelsForProvider(_ provider: AdvisorProvider) -> [String] {
        switch provider {
        case .gemini: return discoveredGeminiModels
        case .ollama: return discoveredOllamaModels
        default: return []
        }
    }

    private func updateProviderDependentControls(for controls: TaskSectionControls) {
        controls.keyButton.isEnabled = KeychainStore.account(for: controls.provider) != nil
        controls.keyButton.toolTip = "Manage the \(controls.provider.shortName) credential in macOS Keychain"
        let isGemini = controls.provider == .gemini
        controls.transportPopup.isEnabled = isGemini
        controls.transportPopup.toolTip = isGemini
            ? "Choose Antigravity CLI, local proxy, direct API, or Auto"
            : "Only used for Google Gemini (Direct HTTPS / local endpoint used automatically)"

        let trimmedModel = controls.modelCombo.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isFixedOrchestrator = controls.provider == .gemini && trimmedModel.hasPrefix("gemini-pro-orchestrator")
        let supportsEffort = controls.provider.supportsReasoningEffort && !isFixedOrchestrator
        controls.effortControl.isEnabled = supportsEffort
        if isFixedOrchestrator {
            controls.effortControl.toolTip = "Orchestrator models use fixed deep reasoning depth"
        } else {
            controls.effortControl.toolTip = supportsEffort
                ? "Reasoning effort level passed when supported by the selected model"
                : "Reasoning level selector is used for Gemini and OpenAI reasoning models"
        }
    }

    private func currentConfig(from controls: TaskSectionControls, modelOverride: String? = nil) -> GeminiTaskConfiguration {
        let transportRaw = controls.transportPopup.selectedItem?.representedObject as? String ?? GeminiTransportKind.auto.rawValue
        let effortIndex = max(0, min(GeminiReasoningLevel.allCases.count - 1, controls.effortControl.selectedSegment))
        let rawModel = modelOverride ?? controls.modelCombo.stringValue
        let trimmedModel = rawModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedModel = trimmedModel.isEmpty ? controls.defaultModelForSection : trimmedModel
        let trimmedEndpoint = controls.endpointField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        var config = GeminiTaskConfiguration(
            provider: controls.provider,
            transport: GeminiTransportKind(rawValue: transportRaw) ?? .auto,
            model: resolvedModel,
            reasoningLevel: GeminiReasoningLevel.allCases[effortIndex],
            endpointURL: trimmedEndpoint.isEmpty ? controls.provider.defaultEndpoint : trimmedEndpoint,
            timeoutSeconds: 0
        )
        let selectedTimeout = (controls.timeoutPopup.selectedItem?.representedObject as? NSNumber)?.doubleValue
        config.timeoutSeconds = selectedTimeout ?? config.recommendedMinimumTimeoutSeconds(isOptimization: controls.section == .optimization)
        return config
    }

    private func syncRecommendedTimeoutFloor(for controls: TaskSectionControls, modelOverride: String? = nil) {
        let config = currentConfig(from: controls, modelOverride: modelOverride)
        let floor = config.recommendedMinimumTimeoutSeconds(isOptimization: controls.section == .optimization)
        if config.timeoutSeconds < floor {
            selectTimeout(floor, in: controls.timeoutPopup)
        }
    }

    private func selectTimeout(_ seconds: Double, in popup: NSPopUpButton) {
        let normalized = max(1.0, seconds.rounded())
        if let idx = popup.itemArray.firstIndex(where: {
            (($0.representedObject as? NSNumber)?.doubleValue ?? -1) == normalized
        }) {
            popup.selectItem(at: idx)
            return
        }
        let customTitle = "\(Int(normalized)) seconds"
        popup.addItem(withTitle: customTitle)
        popup.lastItem?.representedObject = NSNumber(value: normalized)
        if let idx = popup.itemArray.indices.last {
            popup.selectItem(at: idx)
        }
    }

    private func selectProviderItem(_ provider: AdvisorProvider, in popup: NSPopUpButton) {
        if let idx = popup.itemArray.firstIndex(where: { ($0.representedObject as? String) == provider.rawValue }) {
            popup.selectItem(at: idx)
        }
    }

    private func selectTransport(_ kind: GeminiTransportKind, in popup: NSPopUpButton) {
        if let idx = popup.itemArray.firstIndex(where: { ($0.representedObject as? String) == kind.rawValue }) {
            popup.selectItem(at: idx)
        }
    }

    private var selectedKeyProvider: AdvisorProvider {
        guard let raw = keyProviderPopup.selectedItem?.representedObject as? String,
              let provider = AdvisorProvider(rawValue: raw) else {
            return .gemini
        }
        return provider
    }

    private func updateKeyFieldStatus() {
        let provider = selectedKeyProvider
        let hasKey: Bool
        if let account = KeychainStore.account(for: provider) {
            hasKey = keyReader(account) != nil
        } else {
            hasKey = false
        }
        apiKeyField.stringValue = ""
        apiKeyField.placeholderString = hasKey
            ? "•••••••• (stored in Keychain — enter new key to replace)"
            : "Enter \(provider.apiKeyLabel) (stored in macOS Keychain)"
        keyStatusLabel.stringValue = hasKey
            ? "Stored in macOS Keychain for \(provider.shortName)"
            : "Not set for \(provider.shortName)"
    }

    private func refreshBackendStatus() {
        let endpoints = [evalControls.endpointField.stringValue, optControls.endpointField.stringValue]
        geminiClient.inspectAvailableBackends(extraEndpoints: endpoints) { [weak self] status in
            guard let self else { return }
            self.discoveredGeminiModels = status.discoveredGeminiModels
            self.discoveredOllamaModels = status.ollamaModels

            var parts: [String] = []
            parts.append(status.agyPath.map { "Antigravity CLI: Ready (\($0))" } ?? "Antigravity CLI: Not detected")
            if status.reachableProxies.isEmpty {
                parts.append("Local Proxies: None reachable")
            } else {
                let desc = status.reachableProxies.map { "\($0.endpoint) (\($0.models.count) models)" }.joined(separator: ", ")
                parts.append("Local Proxies: \(desc)")
            }
            if !status.ollamaModels.isEmpty {
                parts.append("Ollama Local: Ready (\(status.ollamaModels.count) models)")
            } else {
                parts.append("Ollama Local: Offline / none detected")
            }
            let keyNames = status.configuredKeyProviders.map(\.shortName)
            parts.append("Saved Keychain Keys: \(keyNames.isEmpty ? "None" : keyNames.joined(separator: ", "))")
            self.statusLabel.stringValue = parts.joined(separator: "\n")

            if self.evalControls.provider == .gemini || self.evalControls.provider == .ollama {
                self.populateModelList(for: self.evalControls, extraDiscovered: self.discoveredModelsForProvider(self.evalControls.provider))
            }
            if self.optControls.provider == .gemini || self.optControls.provider == .ollama {
                self.populateModelList(for: self.optControls, extraDiscovered: self.discoveredModelsForProvider(self.optControls.provider))
            }
            self.contentViewSizeFit()
        }
    }

    @objc private func providerPopupChanged(_ sender: NSPopUpButton) {
        let controls = sender.tag == 0 ? evalControls : optControls
        guard let raw = sender.selectedItem?.representedObject as? String,
              let provider = AdvisorProvider(rawValue: raw) else { return }
        applyProviderChange(for: controls, to: provider)
    }

    @objc private func effortControlChanged(_ sender: NSSegmentedControl) {
        let controls = sender.tag == 0 ? evalControls : optControls
        syncRecommendedTimeoutFloor(for: controls)
        updateProviderDependentControls(for: controls)
    }

    func comboBoxSelectionDidChange(_ notification: Notification) {
        guard let combo = notification.object as? NSComboBox else { return }
        let controls = combo.tag == 0 ? evalControls : optControls
        let idx = combo.indexOfSelectedItem
        let selected = idx >= 0 ? (combo.itemObjectValue(at: idx) as? String ?? combo.stringValue) : combo.stringValue
        if idx >= 0 {
            combo.stringValue = selected
        }
        syncRecommendedTimeoutFloor(for: controls, modelOverride: selected)
        updateProviderDependentControls(for: controls)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let combo = obj.object as? NSComboBox else { return }
        let controls = combo.tag == 0 ? evalControls : optControls
        syncRecommendedTimeoutFloor(for: controls)
        updateProviderDependentControls(for: controls)
    }

    private func invalidateRefresh(for controls: TaskSectionControls) {
        if let pending = controls.modelRefresh, testStatusLabel.stringValue == pending.message {
            testStatusLabel.stringValue = ""
        }
        controls.modelRefresh = nil
    }

    @objc private func refreshModelsClicked(_ sender: NSButton) {
        let controls = sender.tag == 0 ? evalControls : optControls
        let sectionName = controls.section == .evaluation ? "Evaluation" : "Optimization"
        let provider = controls.provider
        let endpoint = controls.endpointField.stringValue
        let requestID = UUID()
        let message = "Fetching \(provider.shortName) models for \(sectionName)…"
        controls.modelRefresh = (requestID, message)
        testStatusLabel.stringValue = message
        geminiClient.inspectProviderModels(provider: provider, endpointURL: endpoint) { [weak self] models in
            guard let self, controls.modelRefresh?.id == requestID else { return }
            let showResult = self.testStatusLabel.stringValue == message
            self.invalidateRefresh(for: controls)
            guard controls.provider == provider, controls.endpointField.stringValue == endpoint else { return }
            self.populateModelList(for: controls, extraDiscovered: models)
            if showResult {
                self.testStatusLabel.stringValue = "Loaded \(models.count) \(provider.shortName) model option(s) for \(sectionName)."
            }
        }
    }

    @objc private func testSectionClicked(_ sender: NSButton) {
        let controls = sender.tag == 0 ? evalControls : optControls
        let config = currentConfig(from: controls)
        let label = controls.section == .evaluation ? "Evaluation" : "Optimization"
        let requestID = UUID()
        let message = "Testing \(label) (\(config.provider.shortName) · \(config.resolvedModelID))…"
        activeTest = (requestID, controls.section, message)
        testStatusLabel.stringValue = message
        let req = GeminiCompletionRequest(
            systemPrompt: "Respond with JSON: {\"status\":\"ok\"}",
            userPrompt: "Health check. Return {\"status\":\"ok\"}.",
            configuration: config,
            temperature: 0.0,
            expectJSON: true
        )
        geminiClient.complete(req) { [weak self] result in
            guard let self, self.activeTest?.id == requestID else { return }
            self.activeTest = nil
            guard self.testStatusLabel.stringValue == message else { return }
            guard self.currentConfig(from: controls) == config else {
                self.testStatusLabel.stringValue = ""
                return
            }
            switch result {
            case .success(let resp):
                self.testStatusLabel.stringValue = "\(label) OK: \(resp.modelUsed) via \(resp.transportUsed) in \(String(format: "%.2fs", resp.latencySeconds))"
            case .failure(let err):
                self.testStatusLabel.stringValue = "\(label) Failed: \(err.localizedDescription)"
            }
            self.activeTest = (requestID, controls.section, self.testStatusLabel.stringValue)
        }
    }

    @objc private func keyProviderChanged() {
        updateKeyFieldStatus()
    }

    @discardableResult
    private func saveKey(_ value: String, for provider: AdvisorProvider) -> Bool {
        let entered = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !entered.isEmpty, let account = KeychainStore.account(for: provider) else { return false }
        return keyWriter(entered, account)
    }

    @objc private func editSectionKey(_ sender: NSButton) {
        let provider = (sender.tag == 0 ? evalControls : optControls).provider
        guard let account = KeychainStore.account(for: provider), let window else { return }
        let alert = NSAlert()
        alert.messageText = provider.apiKeyLabel
        alert.informativeText = keyReader(account) == nil
            ? "Enter the credential to save it in macOS Keychain."
            : "A credential is already stored. Enter a replacement, or remove it."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        field.placeholderString = provider.apiKeyLabel
        alert.accessoryView = field
        alert.addButton(withTitle: "Save Key")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Remove Key")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            if response == .alertFirstButtonReturn {
                guard self.saveKey(field.stringValue, for: provider) else {
                    self.testStatusLabel.stringValue = "Could not save \(provider.shortName) key. Enter a key and check Keychain access."
                    return
                }
                self.testStatusLabel.stringValue = "Saved \(provider.shortName) key to macOS Keychain."
            } else if response == .alertThirdButtonReturn {
                guard self.keyDeleter(account) else {
                    self.testStatusLabel.stringValue = "Could not remove \(provider.shortName) key from Keychain."
                    return
                }
                self.testStatusLabel.stringValue = "Removed \(provider.shortName) key from macOS Keychain."
            } else { return }
            self.updateKeyFieldStatus()
            self.refreshBackendStatus()
        }
    }

    @objc private func saveSelectedAPIKey() {
        let provider = selectedKeyProvider
        guard let account = KeychainStore.account(for: provider) else { return }
        let entered = apiKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !entered.isEmpty else {
            testStatusLabel.stringValue = "Enter a \(provider.shortName) API key before clicking Save Key."
            return
        }
        guard keyWriter(entered, account) else {
            testStatusLabel.stringValue = "Could not save \(provider.shortName) key to macOS Keychain."
            return
        }
        updateKeyFieldStatus()
        testStatusLabel.stringValue = "Saved \(provider.shortName) API key to macOS Keychain."
        refreshBackendStatus()
    }

    @objc private func saveAndClose() {
        // A failed credential write must leave the other preferences untouched.
        let enteredKey = apiKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !enteredKey.isEmpty, let account = KeychainStore.account(for: selectedKeyProvider) {
            guard keyWriter(enteredKey, account) else {
                testStatusLabel.stringValue = "Could not save \(selectedKeyProvider.shortName) key to macOS Keychain. Settings were not saved."
                return
            }
        }
        AdvisorPreferences.evaluationConfig = currentConfig(from: evalControls)
        AdvisorPreferences.optimizationConfig = currentConfig(from: optControls)
        AdvisorPreferences.includeConversationContext = includeContextCheckbox.state == .on
        AdvisorPreferences.configuredAgyBinaryPath = agyPathField.stringValue
        var promptBar = PromptBarSettings()
        for (host, checkbox) in promptBarCheckboxes {
            promptBar.setEnabled(checkbox.state == .on, for: host)
        }
        AdvisorPreferences.promptBarSettings = promptBar
        activeTest = nil
        window?.close()
        onSettingsSaved?()
    }

    @objc private func cancelClose() {
        activeTest = nil
        window?.close()
    }

    @objc private func clearAPIKey() {
        let provider = selectedKeyProvider
        if let account = KeychainStore.account(for: provider) {
            guard keyDeleter(account) else {
                testStatusLabel.stringValue = "Could not remove \(provider.shortName) key from macOS Keychain."
                return
            }
        }
        updateKeyFieldStatus()
        testStatusLabel.stringValue = "Cleared Keychain entry for \(provider.shortName)."
        refreshBackendStatus()
    }

    @objc private func openModelDatabase() {
        ModelKnowledgeBase.ensureDefaultDatabaseFile()
        NSWorkspace.shared.activateFileViewerSelecting([ModelKnowledgeBase.defaultOverrideURL])
    }

    @objc private func resetDefaults() {
        AdvisorPreferences.resetDefaults()
        loadValues()
        testStatusLabel.stringValue = "Reset evaluation, optimization and prompt bar settings to defaults."
        onSettingsSaved?()
    }
}

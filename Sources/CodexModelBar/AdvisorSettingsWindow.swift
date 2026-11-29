import AppKit
import CodexModelBarCore

/// Native configuration window allowing separate Gemini models, reasoning levels,
/// transports, and credentials for Model Evaluation vs. Prompt Optimization.
final class AdvisorSettingsWindowController: NSWindowController {
    private let geminiClient: GeminiClient

    // Evaluation controls
    private let evalTransportPopup = NSPopUpButton()
    private let evalModelCombo = NSComboBox()
    private let evalEffortControl = NSSegmentedControl(labels: GeminiReasoningLevel.allCases.map(\.displayName), trackingMode: .selectOne, target: nil, action: nil)
    private let evalEndpointField = NSTextField()

    // Optimization controls
    private let optTransportPopup = NSPopUpButton()
    private let optModelCombo = NSComboBox()
    private let optEffortControl = NSSegmentedControl(labels: GeminiReasoningLevel.allCases.map(\.displayName), trackingMode: .selectOne, target: nil, action: nil)
    private let optEndpointField = NSTextField()

    // Shared controls
    private let includeContextCheckbox = NSButton(checkboxWithTitle: "Include visible conversation context when accessible", target: nil, action: nil)
    private let agyPathField = NSTextField()
    private let apiKeyField = NSSecureTextField()
    private let statusLabel = NSTextField(wrappingLabelWithString: "Checking authorized Gemini integrations…")
    private let testStatusLabel = NSTextField(wrappingLabelWithString: "")

    init(geminiClient: GeminiClient = GeminiClient()) {
        self.geminiClient = geminiClient
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 660, height: 640),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Gemini Prompt Advisor & Optimizer Settings"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        buildUI()
        contentViewSizeFit()
        window.center()
        loadValues()
        refreshBackendStatus()
    }

    private func contentViewSizeFit() {
        guard let window, let contentView = window.contentView else { return }
        contentView.layoutSubtreeIfNeeded()
        let fitting = contentView.fittingSize
        if fitting.width > 0 && fitting.height > 0 {
            window.setContentSize(NSSize(width: max(660, fitting.width), height: fitting.height))
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show() {
        loadValues()
        refreshBackendStatus()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func buildUI() {
        guard let contentView = window?.contentView else { return }

        let rootStack = NSStackView()
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 14
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(rootStack)
        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 18),
            rootStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            rootStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
            rootStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -18),
            contentView.widthAnchor.constraint(greaterThanOrEqualToConstant: 660),
        ])

        statusLabel.font = .systemFont(ofSize: 11.5)
        statusLabel.textColor = .secondaryLabelColor
        rootStack.addArrangedSubview(makeBox(title: "Authorized Gemini Integrations", content: statusLabel))

        rootStack.addArrangedSubview(makeTaskSection(
            title: "Model Evaluation (Recommend Model — prioritizes accuracy & low latency)",
            transportPopup: evalTransportPopup,
            modelCombo: evalModelCombo,
            effortControl: evalEffortControl,
            endpointField: evalEndpointField
        ))

        rootStack.addArrangedSubview(makeTaskSection(
            title: "Prompt Optimization (Optimize Prompt — prioritizes intelligence & quality)",
            transportPopup: optTransportPopup,
            modelCombo: optModelCombo,
            effortControl: optEffortControl,
            endpointField: optEndpointField
        ))

        // Credentials & Advanced Options
        let credGrid = NSGridView(views: [
            [makeFormLabel("Antigravity CLI (agy):"), agyPathField],
            [makeFormLabel("Gemini API Key (Keychain):"), apiKeyField],
        ])
        credGrid.rowSpacing = 8
        credGrid.columnSpacing = 10
        credGrid.column(at: 0).xPlacement = .trailing
        agyPathField.placeholderString = "~/.gemini/bin/agy (auto-detected if blank)"
        apiKeyField.placeholderString = "Optional — stored securely in macOS Keychain"
        agyPathField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        apiKeyField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        agyPathField.widthAnchor.constraint(equalToConstant: 410).isActive = true
        apiKeyField.widthAnchor.constraint(equalToConstant: 410).isActive = true

        let clearKeyBtn = NSButton(title: "Clear API Key", target: self, action: #selector(clearAPIKey))
        let openDBBtn = NSButton(title: "Open Model Database JSON", target: self, action: #selector(openModelDatabase))
        let resetBtn = NSButton(title: "Reset Defaults", target: self, action: #selector(resetDefaults))
        let testBtn = NSButton(title: "Test Evaluation Connection", target: self, action: #selector(testEvaluation))

        let utilRow = NSStackView(views: [clearKeyBtn, openDBBtn, testBtn, NSView(), resetBtn])
        utilRow.orientation = .horizontal
        utilRow.spacing = 8

        let miscStack = NSStackView(views: [credGrid, includeContextCheckbox, utilRow, testStatusLabel])
        miscStack.orientation = .vertical
        miscStack.alignment = .leading
        miscStack.spacing = 10
        testStatusLabel.font = .systemFont(ofSize: 11)
        testStatusLabel.textColor = .secondaryLabelColor

        rootStack.addArrangedSubview(makeBox(title: "Credentials, Context & Model Database", content: miscStack))

        let saveBtn = NSButton(title: "Save", target: self, action: #selector(saveAndClose))
        saveBtn.bezelColor = .controlAccentColor
        saveBtn.keyEquivalent = "\r"
        let cancelBtn = NSButton(title: "Cancel", target: self, action: #selector(cancelClose))
        cancelBtn.keyEquivalent = "\u{1b}"
        let bottomRow = NSStackView(views: [NSView(), cancelBtn, saveBtn])
        bottomRow.orientation = .horizontal
        bottomRow.spacing = 10
        rootStack.addArrangedSubview(bottomRow)

        for view in rootStack.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
        }
    }

    private func makeTaskSection(
        title: String,
        transportPopup: NSPopUpButton,
        modelCombo: NSComboBox,
        effortControl: NSSegmentedControl,
        endpointField: NSTextField
    ) -> NSBox {
        for kind in GeminiTransportKind.allCases {
            transportPopup.addItem(withTitle: kind.displayName)
            transportPopup.lastItem?.representedObject = kind.rawValue
        }
        modelCombo.usesDataSource = false
        modelCombo.completes = true
        modelCombo.addItems(withObjectValues: GeminiTaskConfiguration.knownBaseModels.map(\.id))

        endpointField.placeholderString = "http://127.0.0.1:8099/v1"
        endpointField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        modelCombo.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        endpointField.widthAnchor.constraint(equalToConstant: 410).isActive = true
        modelCombo.widthAnchor.constraint(equalToConstant: 410).isActive = true

        let grid = NSGridView(views: [
            [makeFormLabel("Transport:"), transportPopup],
            [makeFormLabel("Gemini Model:"), modelCombo],
            [makeFormLabel("Reasoning Level:"), effortControl],
            [makeFormLabel("Proxy Endpoint:"), endpointField],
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
                content.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
                content.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
                content.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
                content.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10),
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
        let eval = AdvisorPreferences.evaluationConfig
        selectTransport(eval.transport, in: evalTransportPopup)
        evalModelCombo.stringValue = eval.model
        evalEffortControl.selectedSegment = GeminiReasoningLevel.allCases.firstIndex(of: eval.reasoningLevel) ?? 1
        evalEndpointField.stringValue = eval.endpointURL

        let opt = AdvisorPreferences.optimizationConfig
        selectTransport(opt.transport, in: optTransportPopup)
        optModelCombo.stringValue = opt.model
        optEffortControl.selectedSegment = GeminiReasoningLevel.allCases.firstIndex(of: opt.reasoningLevel) ?? 3
        optEndpointField.stringValue = opt.endpointURL

        includeContextCheckbox.state = AdvisorPreferences.includeConversationContext ? .on : .off
        agyPathField.stringValue = AdvisorPreferences.configuredAgyBinaryPath ?? ""
        apiKeyField.stringValue = ""
        apiKeyField.placeholderString = KeychainStore.read(.geminiAPIKey) != nil
            ? "•••••••• (stored in Keychain — enter new key to replace)"
            : "Optional — stored securely in macOS Keychain"
    }

    private func currentEvaluationFromFields() -> GeminiTaskConfiguration {
        let transportRaw = evalTransportPopup.selectedItem?.representedObject as? String ?? GeminiTransportKind.auto.rawValue
        let effortIndex = max(0, min(GeminiReasoningLevel.allCases.count - 1, evalEffortControl.selectedSegment))
        return GeminiTaskConfiguration(
            transport: GeminiTransportKind(rawValue: transportRaw) ?? .auto,
            model: evalModelCombo.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            reasoningLevel: GeminiReasoningLevel.allCases[effortIndex],
            endpointURL: evalEndpointField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            timeoutSeconds: 45
        )
    }

    private func currentOptimizationFromFields() -> GeminiTaskConfiguration {
        let transportRaw = optTransportPopup.selectedItem?.representedObject as? String ?? GeminiTransportKind.auto.rawValue
        let effortIndex = max(0, min(GeminiReasoningLevel.allCases.count - 1, optEffortControl.selectedSegment))
        return GeminiTaskConfiguration(
            transport: GeminiTransportKind(rawValue: transportRaw) ?? .auto,
            model: optModelCombo.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            reasoningLevel: GeminiReasoningLevel.allCases[effortIndex],
            endpointURL: optEndpointField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            timeoutSeconds: 120
        )
    }

    private func selectTransport(_ kind: GeminiTransportKind, in popup: NSPopUpButton) {
        if let idx = popup.itemArray.firstIndex(where: { ($0.representedObject as? String) == kind.rawValue }) {
            popup.selectItem(at: idx)
        }
    }

    private func refreshBackendStatus() {
        let endpoints = [evalEndpointField.stringValue, optEndpointField.stringValue]
        geminiClient.inspectAvailableBackends(extraEndpoints: endpoints) { [weak self] status in
            guard let self else { return }
            var parts: [String] = []
            parts.append(status.agyPath.map { "Antigravity CLI: Ready (\($0))" } ?? "Antigravity CLI: Not detected")
            if status.reachableProxies.isEmpty {
                parts.append("Local Proxies: None reachable")
            } else {
                let desc = status.reachableProxies.map { "\($0.endpoint) (\($0.models.count) models)" }.joined(separator: ", ")
                parts.append("Local Proxies: \(desc)")
            }
            parts.append("Keychain Gemini API Key: \(status.hasAPIKey ? "Configured" : "Not set")")
            self.statusLabel.stringValue = parts.joined(separator: "\n")

            if !status.discoveredGeminiModels.isEmpty {
                let existing = Set(GeminiTaskConfiguration.knownBaseModels.map(\.id))
                for combo in [self.evalModelCombo, self.optModelCombo] {
                    let current = combo.stringValue
                    combo.removeAllItems()
                    combo.addItems(withObjectValues: GeminiTaskConfiguration.knownBaseModels.map(\.id) + status.discoveredGeminiModels.filter { !existing.contains($0) })
                    combo.stringValue = current
                }
            }
        }
    }

    @objc private func saveAndClose() {
        AdvisorPreferences.evaluationConfig = currentEvaluationFromFields()
        AdvisorPreferences.optimizationConfig = currentOptimizationFromFields()
        AdvisorPreferences.includeConversationContext = includeContextCheckbox.state == .on
        AdvisorPreferences.configuredAgyBinaryPath = agyPathField.stringValue
        let enteredKey = apiKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !enteredKey.isEmpty {
            _ = KeychainStore.write(enteredKey, for: .geminiAPIKey)
        }
        window?.close()
    }

    @objc private func cancelClose() {
        window?.close()
    }

    @objc private func clearAPIKey() {
        _ = KeychainStore.delete(.geminiAPIKey)
        apiKeyField.stringValue = ""
        apiKeyField.placeholderString = "Cleared from Keychain"
        refreshBackendStatus()
    }

    @objc private func openModelDatabase() {
        ModelKnowledgeBase.ensureDefaultDatabaseFile()
        NSWorkspace.shared.activateFileViewerSelecting([ModelKnowledgeBase.defaultOverrideURL])
    }

    @objc private func resetDefaults() {
        AdvisorPreferences.resetDefaults()
        loadValues()
        testStatusLabel.stringValue = "Reset evaluation & optimization settings to defaults."
    }

    @objc private func testEvaluation() {
        let config = currentEvaluationFromFields()
        testStatusLabel.stringValue = "Testing \(config.resolvedModelID)…"
        let req = GeminiCompletionRequest(
            systemPrompt: "Respond with JSON: {\"status\":\"ok\"}",
            userPrompt: "Health check. Return {\"status\":\"ok\"}.",
            configuration: config,
            temperature: 0.0,
            expectJSON: true
        )
        geminiClient.complete(req) { [weak self] result in
            switch result {
            case .success(let resp):
                self?.testStatusLabel.stringValue = "OK: \(resp.modelUsed) via \(resp.transportUsed) in \(String(format: "%.2fs", resp.latencySeconds))"
            case .failure(let err):
                self?.testStatusLabel.stringValue = "Failed: \(err.localizedDescription)"
            }
        }
    }
}

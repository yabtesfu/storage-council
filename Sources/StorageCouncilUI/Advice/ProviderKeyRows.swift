import SwiftUI

/// The API key rows of one provider's section in Settings.
///
/// With a saved key they show its status and what can be done with it. The
/// box for a key appears only when there is one to enter.
struct ProviderKeyRows: View {
    let advisor: AdvisorModel
    let provider: AdviceProvider
    // Cleared as soon as the key is handed over to be saved.
    @State private var keyText = ""
    @State private var isReplacing = false
    @State private var confirmsRemoval = false
    @FocusState private var boxIsFocused: Bool

    init(advisor: AdvisorModel, provider: AdviceProvider, isReplacing: Bool = false) {
        self.advisor = advisor
        self.provider = provider
        _isReplacing = State(initialValue: isReplacing)
    }

    private var status: AdvisorModel.KeyStatus { advisor.keyStatus[provider.id] ?? .unknown }
    private var isChanging: Bool { advisor.changingKey.contains(provider.id) }
    private var saveFailure: String? { advisor.saveFailures[provider.id] }
    private var isChecking: Bool { advisor.isCheckingKey(for: provider) }
    private var showsBox: Bool {
        switch status {
        // A failure that came after the user left brings the box back.
        case .saved: isReplacing || saveFailure != nil
        case .missing, .failed: true
        case .unknown: false
        }
    }

    var body: some View {
        LabeledContent("API key") { KeyStatusLabel(message: message) }
            // The answer comes later and elsewhere than the button that asked.
            .onChange(of: isChecking) {
                if !isChecking, advisor.keyCheck(for: provider) != nil {
                    AccessibilityNotification.Announcement(message.text).post()
                }
            }
        if showsBox {
            box
        } else if status == .saved {
            HStack {
                Button("Check Key") { Task { await advisor.checkKey(for: provider) } }
                    .disabled(isChecking || isChanging)
                    .help("Asks \(provider.id.company) whether the key works with \(modelName). Free. Sends only the key, the model's name, this app's name and technical settings, and does not show whether the account has credit.")
                    .accessibilityLabel("Check the \(provider.name) API key")
                Spacer()
                Button("Replace Key…") { isReplacing = true }
                    .disabled(isChanging)
                    .accessibilityLabel("Replace the \(provider.name) API key")
                Button("Remove Key…") { confirmsRemoval = true }
                    .disabled(isChanging)
                    .accessibilityLabel("Remove the \(provider.name) API key")
                    .confirmationDialog("Remove the \(provider.name) API key from this Mac?", isPresented: $confirmsRemoval) {
                        Button("Remove Key", role: .destructive) { Task { await advisor.deleteKey(for: provider.id) } }
                    } message: {
                        Text("Storage Council can no longer ask \(provider.name) until you add a key again. The key itself stays valid with \(provider.name).")
                    }
            }
        }
    }

    private var message: KeyStatusMessage {
        KeyStatusMessage(status: status, check: advisor.keyCheck(for: provider), isChecking: isChecking,
                         provider: provider, modelName: modelName)
    }

    private var box: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SecureField("\(provider.name) API key", text: $keyText, prompt: Text("Paste your key here"))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .focused($boxIsFocused)
                    .onAppear { if isReplacing { boxIsFocused = true } }
                    .onSubmit(save)
                // The system's paste button, which reads the clipboard only
                // when pressed and without a permission prompt.
                PasteButton(payloadType: String.self) { texts in
                    guard let text = texts.first else { return }
                    keyText = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    advisor.dismissSaveFailure(for: provider.id)
                    // Without the failure only this keeps the box open.
                    isReplacing = status == .saved
                }
                .labelStyle(.titleOnly)
                .accessibilityLabel("Paste the \(provider.name) API key")
            }
            .disabled(isChanging)
            if let saveFailure {
                Label(saveFailure, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .font(.callout)
            }
            HStack {
                Link(destination: provider.id.keysPage) {
                    Text("Get a key from \(provider.id.company) \(Image(systemName: "arrow.up.right"))")
                }
                .accessibilityLabel("Get a key from \(provider.id.company), opens in the browser")
                Spacer()
                if status == .saved {
                    Button("Cancel") {
                        keyText = ""
                        advisor.dismissSaveFailure(for: provider.id)
                        isReplacing = false
                    }
                    // A save that has started cannot be taken back.
                    .disabled(isChanging)
                    .accessibilityLabel("Cancel replacing the \(provider.name) API key")
                }
                Button("Save and Check", action: save)
                    .disabled(keyText.isEmpty || isChanging)
                    .accessibilityLabel("Save and check the \(provider.name) API key")
                    .help("Stores the key in your Mac's Keychain, then asks \(provider.id.company) whether it works. The check sends only the key, the model's name, this app's name and technical settings.")
            }
        }
    }

    private var modelName: String {
        let id = advisor.model(for: provider)
        return AdviceModelList.models(for: provider).all.first { $0.id == id }?.name ?? id
    }

    private func save() {
        guard !keyText.isEmpty, !isChanging else { return }
        let text = keyText
        keyText = ""
        // Saving clears the last failure, which may be what holds the box open.
        isReplacing = status == .saved
        // After a failure the box stays, ready for another try.
        Task { await advisor.saveAndCheckKey(text, for: provider) { isReplacing = false } }
    }
}

/// The one line that says how the key is doing.
struct KeyStatusMessage: Equatable {
    enum Tone: Equatable {
        case busy, neutral, good, warning, problem
    }

    let text: String
    let tone: Tone

    init(status: AdvisorModel.KeyStatus, check: AdvisorModel.KeyCheckResult?, isChecking: Bool,
         provider: AdviceProvider, modelName: String) {
        let company = provider.id.company
        (text, tone) = switch status {
        case .unknown: ("Looking for a saved key…", .busy)
        case .missing: ("Not added", .neutral)
        case .failed(let message): (message, .problem)
        case .saved where isChecking: ("Asking \(company)…", .busy)
        case .saved:
            switch check {
            case nil: ("Saved, not checked", .neutral)
            case .checked(.works): ("Key works with \(modelName)", .good)
            case .checked(.modelUnavailable): ("Key works, but not for this model", .warning)
            case .checked(.notAccepted): ("\(company) did not accept this key", .problem)
            case .checked(.forbidden): ("\(company) refused the check. The key may be limited, or not allowed from this network or region.", .warning)
            case .failed(let message): ("Could not check the key. \(message)", .warning)
            }
        }
    }
}

private struct KeyStatusLabel: View {
    let message: KeyStatusMessage

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Group {
                switch message.tone {
                case .busy: ProgressView().controlSize(.small)
                case .neutral: Image(systemName: "key").foregroundStyle(.secondary)
                case .good: Image(systemName: "checkmark.circle.fill").foregroundStyle(.primary)
                case .warning: Image(systemName: "exclamationmark.triangle").foregroundStyle(.primary)
                case .problem: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                }
            }
            .accessibilityHidden(true)
            Text(message.text)
                .foregroundStyle(style)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var style: AnyShapeStyle {
        switch message.tone {
        case .busy, .neutral: AnyShapeStyle(.secondary)
        case .good, .warning: AnyShapeStyle(.primary)
        case .problem: AnyShapeStyle(.red)
        }
    }
}

extension AdviceProviderID {
    /// Who issues the key, as opposed to the product's name.
    var company: String {
        switch self {
        case .anthropic: "Anthropic"
        case .openAI: "OpenAI"
        }
    }

    /// Where a signed-in user creates a key.
    var keysPage: URL {
        switch self {
        case .anthropic: URL(string: "https://platform.claude.com/settings/keys")!
        case .openAI: URL(string: "https://platform.openai.com/settings/organization/api-keys")!
        }
    }
}

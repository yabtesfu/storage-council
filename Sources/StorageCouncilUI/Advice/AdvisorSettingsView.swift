import SwiftUI

/// Settings for the AI providers: which one to ask, its model, and its API key.
struct AdvisorSettingsView: View {
    @Bindable var advisor: AdvisorModel

    var body: some View {
        Form {
            Section {
                Picker("Provider", selection: $advisor.preferences.provider) {
                    ForEach(advisor.providers) { provider in
                        Text(provider.name).tag(provider.id)
                    }
                }
            } footer: {
                Text("Built-in rules work without a network. The provider is asked only when you press Ask, and only after you confirm exactly what is sent.")
                    .foregroundStyle(.secondary)
            }
            // Only the provider in use, to keep the pane to one key and one
            // model. The identity gives each provider its own key field.
            if let provider = advisor.selectedProvider {
                ProviderSection(advisor: advisor, provider: provider)
                    .id(provider.id)
            }
        }
        .formStyle(.grouped)
        .task { await advisor.refreshKeyStatus() }
    }
}

private struct ProviderSection: View {
    @Bindable var advisor: AdvisorModel
    let provider: AdviceProvider
    // Cleared as soon as the pasted key is handed over to be saved.
    @State private var keyText = ""
    @State private var saveFailure: String?
    @State private var confirmsRemoval = false
    @State private var isReplacing = false

    private var status: AdvisorModel.KeyStatus { advisor.keyStatus[provider.id] ?? .unknown }

    private var isChanging: Bool { advisor.changingKey.contains(provider.id) }

    private var choiceBinding: Binding<AdviceModelChoice> {
        Binding(
            get: { advisor.modelChoice(for: provider) },
            set: { advisor.chooseModel($0, for: provider) })
    }

    private var modelBinding: Binding<String> {
        Binding(
            get: { advisor.preferences.models[provider.id] ?? "" },
            set: { advisor.typeModel($0, for: provider) })
    }

    var body: some View {
        Section {
            LabeledContent("API key") {
                HStack(spacing: 10) {
                    StatusLabel(status: status)
                    if status == .saved, !isReplacing {
                        Button("Replace…") { isReplacing = true }
                            .disabled(isChanging)
                        Button("Remove…") { confirmsRemoval = true }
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
            // The field appears only when there is a key to enter.
            if status != .saved || isReplacing {
                HStack {
                    SecureField("New key", text: $keyText, prompt: Text("Paste the key here"))
                        .textContentType(.password)
                        .accessibilityLabel("\(provider.name) API key")
                        .onSubmit(save)
                    if isReplacing {
                        Button("Cancel") {
                            keyText = ""
                            isReplacing = false
                        }
                    }
                    Button("Save Key", action: save)
                        .disabled(keyText.isEmpty || isChanging)
                }
            }
            if let saveFailure {
                Label(saveFailure, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .font(.callout)
            }
            Picker("Model", selection: choiceBinding) {
                let models = AdviceModelList.models(for: provider)
                Section("Current models") { ModelRows(options: models.current) }
                Section("Earlier models") { ModelRows(options: models.earlier) }
                Section { Text("Other…").tag(AdviceModelChoice.other) }
            }
            .accessibilityLabel("\(provider.name) model")
            .help("The confirmation sheet always shows the exact model that will be used.")
            if advisor.modelChoice(for: provider) == .other {
                TextField("Model ID", text: modelBinding, prompt: Text(provider.defaultModel))
                    .accessibilityLabel("\(provider.name) model ID")
                    .help("Leave empty to use \(provider.defaultModel).")
            }
        } header: {
            Text(provider.name)
        } footer: {
            Text("The key stays in your Mac's Keychain, is never shown again, and is sent only to \(provider.name) with requests you confirm.\n\nPrices are in US dollars per million tokens, for input and output. Checked on \(AdviceModelList.checked); they may have changed.")
                .foregroundStyle(.secondary)
        }
    }

    private func save() {
        guard !keyText.isEmpty, !isChanging else { return }
        let text = keyText
        keyText = ""
        saveFailure = nil
        Task {
            saveFailure = await advisor.saveKey(text, for: provider.id)
            // After a failure the field stays, ready for another try.
            if saveFailure == nil { isReplacing = false }
        }
    }
}

private struct ModelRows: View {
    let options: [AdviceModelOption]

    var body: some View {
        ForEach(options) { option in
            Text(option.title).tag(AdviceModelChoice.listed(option.id))
        }
    }
}

private struct StatusLabel: View {
    let status: AdvisorModel.KeyStatus

    var body: some View {
        switch status {
        case .unknown:
            ProgressView().controlSize(.small).accessibilityLabel("Checking for a saved key")
        case .saved:
            Label("Saved", systemImage: "checkmark").foregroundStyle(.secondary)
        case .missing:
            Label("Not added", systemImage: "key").foregroundStyle(.secondary)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
        }
    }
}

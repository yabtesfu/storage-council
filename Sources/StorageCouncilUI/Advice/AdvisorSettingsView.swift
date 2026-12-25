import SwiftUI

/// Settings for the AI providers: which one to ask, its model, and its API key.
public struct AdvisorSettingsView: View {
    @Bindable var advisor: AdvisorModel

    public init(advisor: AdvisorModel) {
        self.advisor = advisor
    }

    public var body: some View {
        Form {
            Section {
                Picker("Ask", selection: $advisor.preferences.provider) {
                    ForEach(advisor.providers) { provider in
                        Text(provider.name).tag(provider.id)
                    }
                }
            } footer: {
                Text("Built-in rules judge items on this Mac without a network. A provider is asked only when you press Ask, and only after you confirm exactly what will be sent.")
                    .foregroundStyle(.secondary)
            }
            ForEach(advisor.providers) { provider in
                ProviderSection(advisor: advisor, provider: provider)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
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
                StatusLabel(status: status)
            }
            SecureField(status == .saved ? "Replace key" : "New key", text: $keyText, prompt: Text("Paste the key here"))
                .textContentType(.password)
                .accessibilityLabel("\(provider.name) API key")
                .onSubmit(save)
            if let saveFailure {
                Label(saveFailure, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .font(.callout)
            }
            HStack {
                if status == .saved {
                    Button("Remove Key…", role: .destructive) { confirmsRemoval = true }
                        .disabled(isChanging)
                        .confirmationDialog("Remove the \(provider.name) API key from this Mac?", isPresented: $confirmsRemoval) {
                            Button("Remove Key", role: .destructive) { Task { await advisor.deleteKey(for: provider.id) } }
                        } message: {
                            Text("Storage Council can no longer ask \(provider.name) until you add a key again. The key itself stays valid with \(provider.name).")
                        }
                }
                Spacer()
                Button("Save Key", action: save)
                    .disabled(keyText.isEmpty || isChanging)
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
            Text("The key is stored in your Mac's Keychain and is sent only to \(provider.name), with requests you confirm. It is never shown again.\n\nModel prices are for input and output, in US dollars per million tokens. They were checked on \(AdviceModelList.checked) and may have changed since.")
                .foregroundStyle(.secondary)
        }
    }

    private func save() {
        guard !keyText.isEmpty, !isChanging else { return }
        let text = keyText
        keyText = ""
        saveFailure = nil
        Task { saveFailure = await advisor.saveKey(text, for: provider.id) }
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
            Label("Saved in the Keychain", systemImage: "key.fill").foregroundStyle(.green)
        case .missing:
            Label("Not added", systemImage: "key").foregroundStyle(.secondary)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
        }
    }
}

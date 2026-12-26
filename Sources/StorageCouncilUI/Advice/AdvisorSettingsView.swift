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
                Text("Built-in rules work without a network. After you press Ask, you confirm exactly what is sent to the provider. File contents are never sent.")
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
            ProviderKeyRows(advisor: advisor, provider: provider)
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
            Text("The key stays in your Mac's Keychain and goes only to \(provider.name): with requests you confirm, and when you save or check it. A check is free and sends only the key, the model's name, this app's name and technical settings. It does not show whether you have credit.\nPrices are in US dollars per million tokens, as of \(AdviceModelList.checked).")
                .foregroundStyle(.secondary)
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

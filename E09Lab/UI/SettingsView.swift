import E09Core
import SwiftUI

/// Scan filter, behaviour toggles, language and AI keys.
///
/// API keys are typed once, kept in the Keychain and never shown again, logged or put in a report: the screen only
/// shows how many keys are stored per provider. Enter several keys separated by commas to let the app fail over
/// between them.
struct SettingsView: View {
    @Environment(LabEnvironment.self) private var env
    @State private var drafts: [AIProvider: String] = [:]

    var body: some View {
        @Bindable var settings = env.settings
        Form {
            Section("Glasses") {
                TextField("Name filter", text: $settings.namePrefix).autocorrectionDisabled().textInputAutocapitalization(.never)
                Toggle("Send the clock on connect (TIME 0x59)", isOn: $settings.syncClockOnConnect)
                Toggle("Reconnect automatically", isOn: $settings.autoReconnect)
            }
            Section("Assistant") {
                TextField("Language code", text: $settings.language).autocorrectionDisabled().textInputAutocapitalization(.never)
            }
            Section {
                ForEach(LabSettings.aiProviders, id: \.self) { provider in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(provider.rawValue.capitalized) — \(settings.keyCount(for: provider)) key(s) stored")
                        SecureField("Paste key(s), comma-separated", text: Binding(
                            get: { drafts[provider] ?? "" }, set: { drafts[provider] = $0 }))
                        HStack {
                            Button("Save") {
                                settings.setKeys(drafts[provider] ?? "", for: provider)
                                drafts[provider] = ""
                            }
                            Button("Delete", role: .destructive) { settings.setKeys("", for: provider) }
                        }.buttonStyle(.borderless)
                    }
                }
            } header: {
                Text("AI provider keys")
            } footer: {
                Text("Stored in the iOS Keychain on this device only. Speech-to-text and chat use Cohere or Gemini; text-to-speech uses OpenRouter or Gemini.")
            }
            Section("About") {
                LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")
                LabeledContent("Commit", value: Bundle.main.infoDictionary?["E09BuildCommit"] as? String ?? "dev")
                Text("Reports and photos are in the Files app under On My iPhone → E09 Lab.").font(.footnote)
            }
        }
        .navigationTitle("Settings")
    }
}

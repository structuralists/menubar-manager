import FrostCore
import ServiceManagement
import SwiftUI

/// Behavior tab: keeping icons in their sections, launch at login. Grouped form sections like System Settings.
struct BehaviorView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var preferences = model.preferences

        Form {
            Section {
                SettingRow(title: "Keep icons in their sections",
                           subtitle: "Moves an app’s icon back when macOS puts it elsewhere.") {
                    Toggle("Keep icons in their sections", isOn: $preferences.keepItemSections)
                        .labelsHidden().toggleStyle(.switch)
                }
            } header: {
                Text("Menu Bar")
            } footer: {
                // Unsupported macOS: the settings are kept for a version that supports it, but change nothing now.
                if !model.isMenuBarSupported {
                    Text(RunningOS.detail)
                }
            }
            .disabled(!model.isMenuBarSupported)

            Section("General") {
                LaunchAtLoginRow()
            }
        }
        .formStyle(.grouped)
    }
}

/// Launch at login (`SMAppService.mainApp`). The system is the source of truth: the status is re-read after every
/// change, and failures show an inline error.
private struct LaunchAtLoginRow: View {
    @State private var status = SMAppService.mainApp.status
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Launch at login", isOn: Binding(get: { status == .enabled }, set: setEnabled))
                .toggleStyle(.switch)
            if let errorMessage {
                InlineNotice(text: errorMessage)
            } else if status == .requiresApproval {
                HStack(spacing: 8) {
                    InlineNotice(text: String(localized: "Allow Menubar Manager to launch at login in System Settings."),
                                 symbol: "exclamationmark.circle.fill",
                                 tint: .secondary)
                    Button("Open Login Items Settings") { SMAppService.openSystemSettingsLoginItems() }
                        .buttonStyle(.link)
                        .font(.subheadline)
                }
            }
        }
        .animation(.snappy, value: errorMessage)
        .onAppear { status = SMAppService.mainApp.status }
    }

    private func setEnabled(_ enabled: Bool) {
        let service = SMAppService.mainApp
        do {
            if enabled { try service.register() } else { try service.unregister() }
            errorMessage = nil
        } catch {
            let reason = error.localizedDescription
            errorMessage = enabled
                ? String(localized: "Couldn’t turn on launch at login: \(reason)")
                : String(localized: "Couldn’t turn off launch at login: \(reason)")
        }
        status = service.status
    }
}

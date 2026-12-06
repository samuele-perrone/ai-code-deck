import RemoteKit
import SwiftUI
import UIKit

/// "iPhone" or "iPad".
let deviceKind = UIDevice.current.model

struct SettingsView: View {
    @EnvironmentObject private var model: PhoneModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                        .onSubmit { save() }
                } header: {
                    Text("This \(deviceKind)")
                } footer: {
                    Text("Your Macs show this name in their list of linked devices.")
                }

                Section {
                    Toggle("Fit Terminals to This \(deviceKind)", isOn: Binding(
                        get: { model.fitToPhone }, set: { model.setFitToPhone($0) }))
                } footer: {
                    Text("While you look at a terminal here, the Mac sizes it for this screen so the text is readable; it goes back to the Mac's size when you move on. Pinch to change the text size. Off shows the Mac's full width, scaled down.")
                }

                Section {
                    if model.macs.isEmpty {
                        Text("No Macs linked yet.").foregroundStyle(.secondary)
                    }
                    ForEach(model.macs) { mac in
                        MacRow(mac: mac)
                    }
                    .onDelete { offsets in
                        offsets.map { model.macs[$0] }.forEach(model.unlink)
                    }
                } header: {
                    Text("Linked Macs")
                } footer: {
                    Text("Removing a Mac here forgets it on this \(deviceKind). Remove the \(deviceKind) in the Mac's Settings too, to stop it connecting.")
                }

                Section {
                    Text("Everything between this \(deviceKind) and your Macs is encrypted end to end. When a Mac is not on the same network, the connection goes through a relay that only passes encrypted data along and cannot read it.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { save(); dismiss() } }
            }
            .onAppear { name = model.phoneName }
        }
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty, trimmed != model.phoneName { model.rename(to: trimmed) }
    }

    private struct MacRow: View {
        @ObservedObject var mac: MacConnection

        var body: some View {
            HStack {
                Image(systemName: "laptopcomputer")
                VStack(alignment: .leading) {
                    Text(mac.mac.name)
                    Text("Linked \(mac.mac.linkedAt.formatted(date: .abbreviated, time: .omitted))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                RouteBadge(state: mac.state)
                    .font(.caption)
            }
        }
    }
}

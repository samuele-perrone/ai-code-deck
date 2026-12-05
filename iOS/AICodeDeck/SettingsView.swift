import SwiftUI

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
                    Text("This iPhone")
                } footer: {
                    Text("Your Macs show this name in their list of linked iPhones.")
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
                    Text("Removing a Mac here forgets it on this iPhone. Remove the iPhone in the Mac's Settings too, to stop it connecting.")
                }

                Section {
                    Text("Everything between this iPhone and your Macs is encrypted end to end. When a Mac is not on the same network, the connection goes through a relay that only passes encrypted data along and cannot read it.")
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

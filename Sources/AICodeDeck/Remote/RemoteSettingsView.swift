import SwiftUI

/// Settings → Remote Access.
struct RemoteSettingsView: View {
    @ObservedObject var remote: RemoteController

    var body: some View {
        Form {
            Section {
                Toggle("Allow Remote Access", isOn: $remote.enabled)
                Text("Linked iPhones, iPads and other Macs can see this Mac's sessions and type into its tabs. Every connection is encrypted end to end, and only devices you link here can connect.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if remote.enabled {
                    LabeledContent("Status") {
                        Text(statusText)
                            .foregroundStyle(remote.connected.isEmpty ? Color.secondary : Color.green)
                    }
                    LabeledContent("Reachable") {
                        Text(reachText)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if remote.enabled {
                Section("Link a Device") {
                    if let image = remote.qrImage, let expires = remote.inviteExpires {
                        HStack(alignment: .top, spacing: 16) {
                            Image(nsImage: image)
                                .interpolation(.none)
                                .resizable()
                                .frame(width: 180, height: 180)
                                .accessibilityLabel("QR code for linking a device")
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Scan this code with AI Code Deck on your iPhone or iPad.")
                                Text("For another Mac, copy the link and paste it in that Mac's File → Remote Macs.")
                                    .foregroundStyle(.secondary)
                                Text("It links one device and stops working \(expires, format: .relative(presentation: .named)).")
                                    .foregroundStyle(.secondary)
                                HStack {
                                    Button("Copy Link") { remote.copyInviteLink() }
                                    Button("Done") { remote.endLinking() }
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    } else {
                        HStack {
                            Text("Show a code for an iPhone or iPad to scan, or a link for another Mac.")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Show QR Code") { remote.beginLinking() }
                        }
                    }
                }
            }

            Section("Linked Devices") {
                if remote.phones.isEmpty {
                    Text("Nothing linked yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(remote.phones) { phone in
                        HStack {
                            Image(systemName: Self.symbol(for: phone.name))
                                .foregroundStyle(remote.connected.contains(phone.name) ? Color.green : Color.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(phone.name)
                                Text(detail(for: phone))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Remove", role: .destructive) { remote.remove(phone) }
                                .help("Unlink this device. It is disconnected at once and needs a new code to come back.")
                        }
                    }
                }
            }

            Section {
                Toggle("Keep this Mac awake while Remote Access is on", isOn: $remote.keepAwake)
                Text("A sleeping Mac cannot be reached. The display can still turn off.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .frame(minHeight: 420)
    }

    private var reachText: String {
        if RemoteController.relayURL == nil { return "On this Mac's network only" }
        return remote.relayConnected ? "From anywhere, through the relay" : "On this Mac's network (connecting to the relay…)"
    }

    private var statusText: String {
        if !remote.listening { return "Starting…" }
        if remote.connected.isEmpty { return "Ready for linked devices" }
        return "Connected: " + remote.connected.joined(separator: ", ")
    }

    /// Devices only send a name, which says what they are often enough.
    static func symbol(for name: String) -> String {
        let lower = name.lowercased()
        if lower.contains("ipad") { return "ipad" }
        if lower.contains("iphone") { return "iphone" }
        if lower.contains("mac") || lower.contains("imac") { return "desktopcomputer" }
        return "iphone"
    }

    private func detail(for phone: LinkedPhone) -> String {
        if remote.connected.contains(phone.name) { return "Connected now" }
        if let seen = phone.lastSeen { return "Last connected \(seen.formatted(.relative(presentation: .named)))" }
        return "Linked \(phone.linkedAt.formatted(.relative(presentation: .named)))"
    }
}

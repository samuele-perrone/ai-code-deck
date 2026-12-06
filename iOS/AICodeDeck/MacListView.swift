import RemoteKit
import SwiftUI

/// The sidebar: each linked Mac with its open tabs and its sessions.
struct MacListView: View {
    @EnvironmentObject private var model: PhoneModel
    @Binding var showTerminals: Bool
    @Binding var showLink: Bool

    var body: some View {
        List {
            if model.macs.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Link a Mac to get started")
                            .font(.headline)
                        Text("On your Mac, open AI Code Deck → Settings → Remote Access, turn it on and click Show QR Code. Then scan the code.")
                            .foregroundStyle(.secondary)
                        Button("Scan the Code") { showLink = true }
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(.vertical, 8)
                }
            }
            ForEach(model.macs) { mac in
                MacSection(mac: mac, showTerminals: $showTerminals)
            }
        }
        .refreshable { model.retryAll() }
    }
}

private struct MacSection: View {
    @EnvironmentObject private var model: PhoneModel
    @ObservedObject var mac: MacConnection
    @Binding var showTerminals: Bool
    @State private var showAll = false
    /// The session waiting for the user to confirm deleting it.
    @State private var toDelete: RemoteSession?

    private static let shortList = 12

    var body: some View {
        Section {
            if !mac.isConnected && mac.sessions.isEmpty {
                HStack {
                    Text(stateText)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if case .offline = mac.state {
                        Button("Try Again") { mac.retryNow() }
                            .buttonStyle(.borderless)
                    } else {
                        ProgressView()
                    }
                }
            }
            if mac.isConnected {
                NewSessionMenu(mac: mac) { showTerminals = true } label: {
                    Label("New Session", systemImage: "plus.circle.fill")
                        .foregroundStyle(Color.accentColor)
                }
            }
            ForEach(mac.tabs) { tab in
                VStack(alignment: .leading, spacing: 4) {
                    Button {
                        model.show(tab, on: mac)
                        showTerminals = true
                    } label: {
                        TabRow(tab: tab, onPhone: model.tabs.contains(RemoteTabRef(mac: mac.id, tab: tab.id)))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.primary)
                    LinkList(links: mac.sessions.first { $0.id == tab.session }?.links ?? [])
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if let session = mac.sessions.first(where: { $0.id == tab.session }), mac.isConnected {
                        Button("Delete", role: .destructive) { toDelete = session }
                    }
                }
            }
            ForEach(visibleSessions) { session in
                SessionRow(session: session) {
                    model.open(session, on: mac)
                    showTerminals = true
                }
                .disabled(!mac.isConnected)
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button("Delete", role: .destructive) { toDelete = session }
                    if session.status == "completed" {
                        Button("Active") { model.setStatus("active", for: session, on: mac) }
                            .tint(.blue)
                    } else {
                        Button("Done") { model.setStatus("completed", for: session, on: mac) }
                            .tint(.green)
                    }
                    Button("Archive") { model.setStatus("archived", for: session, on: mac) }
                        .tint(.gray)
                }
            }
            if sessions.count > Self.shortList {
                Button(showAll ? "Show Fewer" : "Show All \(sessions.count) Sessions") {
                    withAnimation { showAll.toggle() }
                }
                .buttonStyle(.borderless)
            }
        } header: {
            HStack(spacing: 6) {
                Image(systemName: "laptopcomputer")
                Text(mac.mac.name)
                Spacer()
                RouteBadge(state: mac.state)
            }
        }
        .confirmationDialog("Delete “\(toDelete?.title ?? "")”?", isPresented: Binding(
            get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }
        ), titleVisibility: .visible, presenting: toDelete) { session in
            Button("Move to Trash", role: .destructive) { model.delete(session, on: mac) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its transcript goes to the Trash on \(mac.mac.name), so it can still be put back from Finder. A tab open on the Mac closes.")
        }
    }

    /// Sessions without a tab on the Mac, newest first; archived ones are left out.
    private var sessions: [RemoteSession] {
        let inTabs = Set(mac.tabs.map(\.session))
        return mac.sessions
            .filter { $0.status != "archived" && !inTabs.contains($0.id) }
            .sorted { $0.modified > $1.modified }
    }

    private var visibleSessions: [RemoteSession] {
        showAll ? sessions : Array(sessions.prefix(Self.shortList))
    }

    private var stateText: String {
        switch mac.state {
        case .connecting: return "Connecting…"
        case .offline(let reason): return reason ?? "Not connected"
        case .connected: return "Connected"
        }
    }
}

/// Where the connection goes: nearby, through the relay, or nowhere.
struct RouteBadge: View {
    let state: MacConnection.State

    var body: some View {
        switch state {
        case .connected(.local):
            Label("Nearby", systemImage: "wifi").foregroundStyle(.green)
        case .connected(.relay):
            Label("Remote", systemImage: "globe").foregroundStyle(.blue)
        case .connecting:
            Label("Connecting", systemImage: "ellipsis").foregroundStyle(.secondary)
        case .offline:
            Label("Offline", systemImage: "moon.zzz").foregroundStyle(.secondary)
        }
    }
}

private struct TabRow: View {
    let tab: RemoteTab
    let onPhone: Bool

    var body: some View {
        HStack(spacing: 10) {
            StatusDot(busy: tab.busy, stopped: tab.stopped != nil)
            VStack(alignment: .leading, spacing: 2) {
                Text(tab.title).lineLimit(1)
                Text(tab.stopped ?? (tab.busy ? "Working" : "Waiting for you"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: onPhone ? "terminal.fill" : "terminal")
                .foregroundStyle(.secondary)
        }
    }
}

struct StatusDot: View {
    let busy: Bool
    let stopped: Bool

    var body: some View {
        Circle()
            .fill(stopped ? Color.gray : busy ? Color.orange : Color.green)
            .frame(width: 8, height: 8)
            .accessibilityLabel(stopped ? "Stopped" : busy ? "Working" : "Waiting for you")
    }
}

private struct SessionRow: View {
    let session: RemoteSession
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(action: open) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(session.title)
                            .lineLimit(1)
                            .foregroundStyle(session.status == "completed" ? .secondary : .primary)
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    if session.runningElsewhere {
                        Image(systemName: "rectangle.on.rectangle")
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Running in another terminal on the Mac")
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.primary)
            LinkList(links: session.links)
        }
    }

    private var subtitle: String {
        let folder = (session.folder as NSString).lastPathComponent
        return "\(folder) · \(session.modified.formatted(.relative(presentation: .named)))"
    }
}

/// The claude.ai artifacts and docs linked to a session; they open in Safari.
private struct LinkList: View {
    let links: [RemoteLink]
    @Environment(\.openURL) private var openURL

    var body: some View {
        ForEach(links, id: \.url) { link in
            Button {
                if let url = URL(string: link.url) { openURL(url) }
            } label: {
                Label(link.title, systemImage: "link")
                    .font(.caption)
                    .lineLimit(1)
            }
            .buttonStyle(.borderless)
            .padding(.leading, 18)
        }
    }
}

/// Starts a new session on a Mac in one of its recent folders.
struct NewSessionMenu<Label: View>: View {
    @EnvironmentObject private var model: PhoneModel
    @ObservedObject var mac: MacConnection
    var started: () -> Void = {}
    @ViewBuilder var label: () -> Label

    var body: some View {
        Menu {
            let folders = mac.recentFolders
            if folders.isEmpty {
                Text("No recent folders on \(mac.mac.name) yet. Start one session there first.")
            } else {
                Section("New session on \(mac.mac.name) in") {
                    ForEach(folders, id: \.self) { folder in
                        Button {
                            model.newSession(in: folder, on: mac)
                            started()
                        } label: {
                            Text((folder as NSString).lastPathComponent)
                            Text(folder.replacingOccurrences(of: #"^/Users/[^/]+"#, with: "~", options: .regularExpression))
                        }
                    }
                }
            }
        } label: {
            label()
        }
    }
}

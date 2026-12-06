import RemoteKit
import SwiftUI

/// The Remote Macs window: other Macs' sessions and tabs on the left, the
/// terminals open here on the right.
struct RemoteMacsView: View {
    @EnvironmentObject private var model: RemoteMacsModel
    @State private var showLink = false

    var body: some View {
        NavigationSplitView {
            RemoteMacList(showLink: $showLink)
                .navigationSplitViewColumnWidth(min: 240, ideal: 300, max: 440)
        } detail: {
            VStack(spacing: 0) {
                if !model.tabs.isEmpty {
                    RemoteTabBar()
                    Divider()
                }
                if let ref = model.selected {
                    RemoteTerminalPane(terminal: model.terminal(for: ref))
                        .id(ref)
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "desktopcomputer")
                            .font(.system(size: 40))
                            .foregroundStyle(.secondary)
                        Text(model.macs.isEmpty ? "Link another Mac" : "No terminal open")
                            .font(.title3)
                        Text(model.macs.isEmpty
                             ? "Work in another Mac's sessions from here, like a Mac mini at home."
                             : "Click a tab or a session on the left to open it here.")
                            .foregroundStyle(.secondary)
                        if model.macs.isEmpty {
                            Button("Link a Mac…") { showLink = true }
                                .keyboardShortcut(.defaultAction)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .environment(\.colorScheme, .dark)
                }
            }
            .background(Color(nsColor: Theme.terminalBackground))
        }
        .toolbar {
            ToolbarItem {
                Button { showLink = true } label: { Label("Link a Mac", systemImage: "plus") }
                    .help("Link another Mac")
            }
        }
        .sheet(isPresented: $showLink) { RemoteLinkSheet() }
        .overlay(alignment: .top) { RemoteBanner() }
        .onAppear { model.setActive(true) }
        .onDisappear { model.setActive(false) }
        .onChange(of: model.linking) { wasLinking, linking in
            if wasLinking, !linking, model.linkError == nil { showLink = false }
        }
    }
}

// MARK: - Sidebar

private struct RemoteMacList: View {
    @EnvironmentObject private var model: RemoteMacsModel
    @Binding var showLink: Bool

    var body: some View {
        List {
            if model.macs.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("No Macs linked")
                        .font(.headline)
                    Text("On the other Mac, open AI Code Deck → Settings → Remote Access, turn it on, click Show QR Code, then Copy Link.")
                        .foregroundStyle(.secondary)
                    Button("Link a Mac…") { showLink = true }
                }
                .padding(.vertical, 6)
            }
            ForEach(model.macs) { mac in
                RemoteMacSection(mac: mac)
            }
        }
        .listStyle(.sidebar)
    }
}

private struct RemoteMacSection: View {
    @EnvironmentObject private var model: RemoteMacsModel
    @ObservedObject var mac: MacConnection
    @State private var expanded = true
    @State private var showAll = false
    @State private var toDelete: RemoteSession?
    @State private var confirmUnlink = false

    private static let shortList = 15

    var body: some View {
        Section(isExpanded: $expanded) {
            if !mac.isConnected {
                HStack {
                    Text(stateText).foregroundStyle(.secondary)
                    Spacer()
                    if case .offline = mac.state {
                        Button("Try Again") { mac.retryNow() }
                            .buttonStyle(.borderless)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
            } else {
                Menu {
                    if mac.recentFolders.isEmpty {
                        Text("No recent folders on \(mac.mac.name) yet")
                    } else {
                        Section("New Session on \(mac.mac.name) In") {
                            ForEach(mac.recentFolders, id: \.self) { folder in
                                Button(folder.replacingOccurrences(of: #"^/Users/[^/]+"#, with: "~", options: .regularExpression)) {
                                    model.newSession(in: folder, on: mac)
                                }
                            }
                        }
                    }
                } label: {
                    Label("New Session", systemImage: "plus.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
            }
            ForEach(mac.tabs) { tab in
                let session = mac.sessions.first { $0.id == tab.session }
                Button {
                    model.show(tab, on: mac)
                } label: {
                    HStack(spacing: 8) {
                        StatusDotView(busy: tab.busy, stopped: tab.stopped != nil)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(tab.title).lineLimit(1)
                            Text(tab.stopped ?? (tab.busy ? "Working" : "Waiting for you"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    if let session, mac.isConnected {
                        Button("Delete Session…", role: .destructive) { toDelete = session }
                    }
                }
            }
            ForEach(visibleSessions) { session in
                Button {
                    model.open(session, on: mac)
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(session.title)
                            .lineLimit(1)
                            .foregroundStyle(session.status == "completed" ? .secondary : .primary)
                        Text("\((session.folder as NSString).lastPathComponent) · \(session.modified.formatted(.relative(presentation: .named)))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!mac.isConnected)
                .help(session.runningElsewhere ? "Running in another terminal on \(mac.mac.name)" : session.folder)
                .contextMenu {
                    if session.status == "completed" {
                        Button("Mark as Active") { model.setStatus("active", for: session, on: mac) }
                    } else {
                        Button("Mark as Completed") { model.setStatus("completed", for: session, on: mac) }
                    }
                    Button("Archive") { model.setStatus("archived", for: session, on: mac) }
                    Divider()
                    Button("Delete…", role: .destructive) { toDelete = session }
                }
            }
            if sessions.count > Self.shortList {
                Button(showAll ? "Show Fewer" : "Show All \(sessions.count) Sessions") { showAll.toggle() }
                    .buttonStyle(.borderless)
            }
        } header: {
            HStack(spacing: 6) {
                Text(mac.mac.name)
                Spacer()
                RemoteRouteLabel(state: mac.state)
            }
            .contextMenu {
                Button("Reconnect") { mac.retryNow() }
                Button("Unlink \(mac.mac.name)…", role: .destructive) { confirmUnlink = true }
            }
        }
        .confirmationDialog("Delete “\(toDelete?.title ?? "")”?", isPresented: Binding(
            get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }
        ), presenting: toDelete) { session in
            Button("Move to Trash", role: .destructive) { model.delete(session, on: mac) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its transcript goes to the Trash on \(mac.mac.name), so it can still be put back from Finder there.")
        }
        .confirmationDialog("Unlink \(mac.mac.name)?", isPresented: $confirmUnlink) {
            Button("Unlink", role: .destructive) { model.unlink(mac) }
        } message: {
            Text("This Mac forgets it. Remove this Mac in \(mac.mac.name)'s Settings → Remote Access too, to stop it connecting.")
        }
    }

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

private struct RemoteRouteLabel: View {
    let state: MacConnection.State

    var body: some View {
        switch state {
        case .connected(.local):
            Label("Nearby", systemImage: "wifi").foregroundStyle(.green)
                .help("Connected directly, on the same network")
        case .connected(.relay):
            Label("Remote", systemImage: "globe").foregroundStyle(.blue)
                .help("Connected through the relay, encrypted end to end")
        case .connecting:
            Label("Connecting", systemImage: "ellipsis").foregroundStyle(.secondary)
        case .offline:
            Label("Offline", systemImage: "moon.zzz").foregroundStyle(.secondary)
        }
    }
}

private struct StatusDotView: View {
    let busy: Bool
    let stopped: Bool

    var body: some View {
        Circle()
            .fill(stopped ? Color.gray : busy ? Color.orange : Color.green)
            .frame(width: 8, height: 8)
            .accessibilityLabel(stopped ? "Stopped" : busy ? "Working" : "Waiting for you")
    }
}

// MARK: - Tabs and terminal

private struct RemoteTabBar: View {
    @EnvironmentObject private var model: RemoteMacsModel

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(model.tabs, id: \.self) { ref in
                    RemoteTabChip(ref: ref)
                }
            }
            .padding(.horizontal, 6)
        }
        .frame(height: 34)
        .background(.bar)
    }
}

private struct RemoteTabChip: View {
    @EnvironmentObject private var model: RemoteMacsModel
    let ref: RemoteTabRef
    @State private var hovering = false

    var body: some View {
        let selected = model.selected == ref
        let tab = model.remoteTab(ref)
        HStack(spacing: 6) {
            StatusDotView(busy: tab?.busy ?? false, stopped: tab == nil || tab?.stopped != nil)
            VStack(alignment: .leading, spacing: 0) {
                Text(model.title(ref)).lineLimit(1)
                if model.macs.count > 1, let mac = model.mac(ref.mac) {
                    Text(mac.mac.name).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: 200, alignment: .leading)
            Button {
                model.close(ref)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(.borderless)
            .opacity(hovering || selected ? 1 : 0)
            .help("Close here. The tab stays open on the other Mac.")
        }
        .padding(.leading, 9)
        .padding(.trailing, 5)
        .frame(height: 26)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(selected ? Color.primary.opacity(0.14) : (hovering ? Color.primary.opacity(0.06) : .clear))
        )
        .contentShape(Rectangle())
        .onTapGesture { model.selected = ref }
        .onHover { hovering = $0 }
        .draggable(ref.dragText) {
            Text(model.title(ref)).padding(6).background(.bar, in: RoundedRectangle(cornerRadius: 6))
        }
        .dropDestination(for: String.self) { items, _ in
            guard let moved = items.first.flatMap(RemoteTabRef.init(dragText:)) else { return false }
            withAnimation(.easeInOut(duration: 0.15)) { model.move(moved, to: ref) }
            return true
        }
    }
}

private struct RemoteTerminalPane: View {
    @EnvironmentObject private var model: RemoteMacsModel
    @ObservedObject var terminal: RemoteTerminal

    var body: some View {
        RemoteTerminalHost(terminal: terminal)
            .padding(6)
            .overlay(alignment: .top) {
                if let mac = model.mac(terminal.ref.mac) {
                    RemoteTerminalStatus(mac: mac, terminal: terminal)
                }
            }
    }
}

/// Says why a terminal is not live, or that another device sized it.
private struct RemoteTerminalStatus: View {
    @ObservedObject var mac: MacConnection
    @ObservedObject var terminal: RemoteTerminal

    var body: some View {
        Group {
            switch mac.state {
            case .connected:
                if !terminal.live {
                    pill { ProgressView().controlSize(.small); Text("Loading…") }
                } else if terminal.sizedElsewhere {
                    pill { Image(systemName: "iphone"); Text("Sized for another device. Type here to take it back.") }
                }
            case .connecting:
                pill { ProgressView().controlSize(.small); Text("Connecting to \(mac.mac.name)…") }
            case .offline(let reason):
                pill {
                    Image(systemName: "moon.zzz")
                    Text(reason ?? "\(mac.mac.name) is offline")
                    Button("Retry") { mac.retryNow() }
                }
            }
        }
        .padding(.top, 10)
    }

    private func pill<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 8, content: content)
            .font(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.regularMaterial, in: Capsule())
    }
}

private struct RemoteTerminalHost: NSViewRepresentable {
    let terminal: RemoteTerminal

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ container: NSView, context: Context) {
        let view = terminal.view
        guard view.superview !== container else { return }
        container.subviews.forEach { $0.removeFromSuperview() }
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            view.topAnchor.constraint(equalTo: container.topAnchor),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
    }
}

// MARK: - Linking and messages

private struct RemoteLinkSheet: View {
    @EnvironmentObject private var model: RemoteMacsModel
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Link a Mac").font(.title2.bold())
            VStack(alignment: .leading, spacing: 6) {
                Text("1. On the other Mac (your Mac mini, say), open AI Code Deck → Settings → Remote Access and turn it on.")
                Text("2. Click Show QR Code, then Copy Link.")
                Text("3. Paste the link here. With Universal Clipboard it's already on this Mac's clipboard.")
            }
            .foregroundStyle(.secondary)
            TextField("aicodedeck://link?…", text: $code)
                .textFieldStyle(.roundedBorder)
                .onSubmit(link)
            if let error = model.linkError {
                Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            Text("The other Mac should stay awake: turn on Keep this Mac awake in its Remote Access settings.")
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack {
                if model.linking { ProgressView().controlSize(.small); Text("Linking…").foregroundStyle(.secondary) }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Link", action: link)
                    .keyboardShortcut(.defaultAction)
                    .disabled(code.trimmingCharacters(in: .whitespaces).isEmpty || model.linking)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear {
            model.linkError = nil
            if let pasted = NSPasteboard.general.string(forType: .string), pasted.hasPrefix("aicodedeck://link") {
                code = pasted
            }
        }
    }

    private func link() { model.link(url: code) }
}

private struct RemoteBanner: View {
    @EnvironmentObject private var model: RemoteMacsModel

    var body: some View {
        if let text = model.banner {
            Text(text)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule())
                .padding(.top, 8)
                .task(id: text) {
                    try? await Task.sleep(for: .seconds(4))
                    model.banner = nil
                }
                .onTapGesture { model.banner = nil }
        }
    }
}

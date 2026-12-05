import RemoteKit
import SwiftUI

/// The open terminals: a tab strip (drag a tab to reorder) over the selected
/// terminal.
struct TerminalsView: View {
    @EnvironmentObject private var model: PhoneModel

    var body: some View {
        VStack(spacing: 0) {
            TabStrip()
            Divider()
            ZStack(alignment: .top) {
                TerminalScreenView(terminal: model.selectedTerminal)
                    .ignoresSafeArea(.container, edges: .bottom)
                if let ref = model.selected {
                    TerminalStatus(ref: ref)
                } else {
                    ContentUnavailableView("No Terminal", systemImage: "terminal",
                                           description: Text("Open a session or a Mac tab from the list."))
                }
            }
        }
        .background(Color(red: 0.07, green: 0.08, blue: 0.11))
        .navigationTitle(model.selected.map(model.title) ?? "Terminals")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if let mac = model.selected.flatMap({ model.mac($0.mac) }) ?? model.macs.first(where: \.isConnected) {
                    NewSessionMenu(mac: mac) {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("New session")
                }
                AttachMenu()
                if !model.fitToPhone && model.zoom > 1.01 {
                    Button { model.setZoom(1) } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                        .accessibilityLabel("Fit the width")
                }
                Button {
                    guard let view = model.selectedTerminal?.view else { return }
                    if view.isFirstResponder { _ = view.resignFirstResponder() } else { _ = view.becomeFirstResponder() }
                } label: {
                    Image(systemName: "keyboard")
                }
                .accessibilityLabel("Show or hide the keyboard")
                .disabled(model.selected == nil)
            }
        }
        .onChange(of: model.selected) { _, _ in model.selectionChanged() }
        .onDisappear { model.leftTerminals() }
    }
}

/// Says why a terminal is not live: the Mac is away, or the tab is loading.
private struct TerminalStatus: View {
    @EnvironmentObject private var model: PhoneModel
    let ref: PhoneTabRef

    var body: some View {
        if let mac = model.mac(ref.mac) {
            StatusContent(mac: mac, terminal: model.terminal(for: ref))
        }
    }

    private struct StatusContent: View {
        @ObservedObject var mac: MacConnection
        @ObservedObject var terminal: PhoneTerminal

        var body: some View {
            Group {
                switch mac.state {
                case .connected:
                    if !terminal.live { pill { ProgressView(); Text("Loading…") } }
                case .connecting:
                    pill { ProgressView(); Text("Connecting to \(mac.mac.name)…") }
                case .offline(let reason):
                    pill {
                        Image(systemName: "moon.zzz")
                        Text(reason ?? "\(mac.mac.name) is offline")
                        Button("Retry") { mac.retryNow() }
                    }
                }
            }
            .padding(.top, 8)
        }

        private func pill<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
            HStack(spacing: 8, content: content)
                .font(.footnote)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.regularMaterial, in: Capsule())
        }
    }
}

private struct TabStrip: View {
    @EnvironmentObject private var model: PhoneModel

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(model.tabs, id: \.self) { ref in
                        TabChip(ref: ref)
                            .id(ref)
                            .draggable(ref.dragText) {
                                Text(model.title(ref)).padding(6).background(.regularMaterial, in: Capsule())
                            }
                            .dropDestination(for: String.self) { items, _ in
                                guard let moved = items.first.flatMap(PhoneTabRef.init(dragText:)) else { return false }
                                withAnimation { model.move(moved, to: ref) }
                                return true
                            }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .onChange(of: model.selected) { _, ref in
                if let ref { withAnimation { proxy.scrollTo(ref, anchor: .center) } }
            }
        }
        .background(.bar)
    }
}

private struct TabChip: View {
    @EnvironmentObject private var model: PhoneModel
    let ref: PhoneTabRef

    var body: some View {
        let selected = model.selected == ref
        let tab = model.remoteTab(ref)
        HStack(spacing: 6) {
            StatusDot(busy: tab?.busy ?? false, stopped: tab == nil || tab?.stopped != nil)
            VStack(alignment: .leading, spacing: 0) {
                Text(model.title(ref))
                    .font(.footnote.weight(selected ? .semibold : .regular))
                    .lineLimit(1)
                if model.macs.count > 1, let mac = model.mac(ref.mac) {
                    Text(mac.mac.name)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: 160, alignment: .leading)
            Button {
                withAnimation { model.close(ref) }
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close on this iPhone")
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .padding(.vertical, 6)
        .background(selected ? Color.accentColor.opacity(0.25) : Color.secondary.opacity(0.12), in: Capsule())
        .contentShape(Capsule())
        .onTapGesture { model.selected = ref }
    }
}

extension PhoneTabRef {
    /// What a dragged tab carries.
    var dragText: String { "aicodedeck-tab:\(mac)|\(tab.uuidString)" }

    init?(dragText: String) {
        guard dragText.hasPrefix("aicodedeck-tab:") else { return nil }
        let parts = dragText.dropFirst("aicodedeck-tab:".count).split(separator: "|")
        guard parts.count == 2, let tab = UUID(uuidString: String(parts[1])) else { return nil }
        self.init(mac: String(parts[0]), tab: tab)
    }
}

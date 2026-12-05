import SwiftUI

@main
struct PhoneApp: App {
    @StateObject private var model = PhoneModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                // Scanning the Mac's code with the Camera app opens this.
                .onOpenURL { model.link(url: $0.absoluteString) }
                .onChange(of: phase, initial: true) { _, phase in
                    // Inactive (Control Center, an alert, the app switcher)
                    // keeps the connections; only the background closes them.
                    switch phase {
                    case .active: model.setActive(true)
                    case .background: model.setActive(false)
                    default: break
                    }
                }
        }
    }
}

struct ContentView: View {
    @EnvironmentObject private var model: PhoneModel
    @State private var showTerminals = false
    @State private var showLink = false
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            MacListView(showTerminals: $showTerminals, showLink: $showLink)
                .navigationTitle("AI Code Deck")
                .navigationDestination(isPresented: $showTerminals) { TerminalsView() }
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { showSettings = true } label: { Image(systemName: "gearshape") }
                            .accessibilityLabel("Settings")
                    }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button { showLink = true } label: { Image(systemName: "qrcode.viewfinder") }
                            .accessibilityLabel("Link a Mac")
                        if !model.tabs.isEmpty {
                            Button { showTerminals = true } label: {
                                Label("\(model.tabs.count)", systemImage: "terminal")
                                    .labelStyle(.titleAndIcon)
                            }
                            .accessibilityLabel("Open terminals")
                        }
                    }
                }
        }
        .sheet(isPresented: $showLink) { LinkView() }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .overlay(alignment: .top) { BannerView() }
        .onChange(of: model.wantsTerminals) { _, wanted in
            if wanted { showTerminals = true; model.wantsTerminals = false }
        }
        .onChange(of: model.linking) { wasLinking, linking in
            // The link sheet closes itself once a link succeeds.
            if wasLinking, !linking, model.linkError == nil { showLink = false }
        }
    }
}

/// A short message at the top that goes away by itself.
struct BannerView: View {
    @EnvironmentObject private var model: PhoneModel

    var body: some View {
        if let text = model.banner {
            Text(text)
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule())
                .padding(.top, 4)
                .transition(.move(edge: .top).combined(with: .opacity))
                .task(id: text) {
                    try? await Task.sleep(for: .seconds(3))
                    withAnimation { model.banner = nil }
                }
                .onTapGesture { model.banner = nil }
        }
    }
}

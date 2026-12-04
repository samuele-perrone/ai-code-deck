import SwiftUI
import AppKit
import AVFoundation
import ApplicationServices
import CoreGraphics
import SQLite3

enum PermissionState {
    case allowed, denied, notGranted, unknown

    var label: String {
        switch self {
        case .allowed: return "Allowed"
        case .denied: return "Denied"
        case .notGranted: return "Not granted"
        case .unknown: return "Unknown"
        }
    }

    var color: Color {
        switch self {
        case .allowed: return .green
        case .denied: return .red
        case .notGranted, .unknown: return .secondary
        }
    }

    var symbol: String {
        switch self {
        case .allowed: return "checkmark.circle.fill"
        case .denied: return "xmark.circle.fill"
        case .notGranted: return "circle"
        case .unknown: return "questionmark.circle"
        }
    }
}

struct PermissionRow: Identifiable {
    var id: String
    var name: String
    var detail: String
    var symbol: String
    var pane: String
    var state: PermissionState
    var probe: String?
}

/// Works out which macOS privacy permissions this app holds.
///
/// macOS keeps the full list in its privacy database, which an app may only
/// read when it has Full Disk Access. Without that, only a few permissions
/// can be asked about directly; folder access can only be found out by
/// trying to read the folder, which is what "Check" does.
@MainActor
final class PermissionsModel: ObservableObject {
    @Published var rows: [PermissionRow] = []
    @Published var hasFullDisk = false

    private var probed: [String: PermissionState] = [:]

    private struct Definition {
        var service: String
        var name: String
        var detail: String
        var symbol: String
        var pane: String
        var probe: String?
    }

    private static let home = NSHomeDirectory()
    private static let definitions: [Definition] = [
        .init(service: "kTCCServiceSystemPolicyAllFiles", name: "Full Disk Access",
              detail: "Every file on this Mac, including other apps' data.",
              symbol: "internaldrive", pane: "Privacy_AllFiles"),
        .init(service: "kTCCServiceSystemPolicyDesktopFolder", name: "Desktop folder",
              detail: "Asked when an agent reads or lists something in ~/Desktop.",
              symbol: "menubar.dock.rectangle", pane: "Privacy_FilesAndFolders", probe: home + "/Desktop"),
        .init(service: "kTCCServiceSystemPolicyDocumentsFolder", name: "Documents folder",
              detail: "Asked when an agent reads or lists something in ~/Documents.",
              symbol: "doc", pane: "Privacy_FilesAndFolders", probe: home + "/Documents"),
        .init(service: "kTCCServiceSystemPolicyDownloadsFolder", name: "Downloads folder",
              detail: "Asked when an agent reads or lists something in ~/Downloads.",
              symbol: "arrow.down.circle", pane: "Privacy_FilesAndFolders", probe: home + "/Downloads"),
        .init(service: "kTCCServiceSystemPolicyRemovableVolumes", name: "Removable volumes",
              detail: "External disks and USB sticks.",
              symbol: "externaldrive", pane: "Privacy_FilesAndFolders"),
        .init(service: "kTCCServiceSystemPolicyNetworkVolumes", name: "Network volumes",
              detail: "Mounted file shares.",
              symbol: "network", pane: "Privacy_FilesAndFolders"),
        .init(service: "kTCCServiceSystemPolicyAppData", name: "Data from other apps",
              detail: "Files inside other apps' private containers.",
              symbol: "square.stack.3d.up", pane: "Privacy"),
        .init(service: "kTCCServiceSystemPolicyAppBundles", name: "App Management",
              detail: "Updating or changing other apps.",
              symbol: "app.badge", pane: "Privacy_AppBundles"),
        .init(service: "kTCCServiceAppleEvents", name: "Automation",
              detail: "Controlling other apps, for example through osascript.",
              symbol: "gearshape.2", pane: "Privacy_Automation"),
        .init(service: "kTCCServiceAccessibility", name: "Accessibility",
              detail: "Controlling the Mac through the accessibility interface.",
              symbol: "accessibility", pane: "Privacy_Accessibility"),
        .init(service: "kTCCServiceScreenCapture", name: "Screen recording",
              detail: "Seeing the contents of the screen, for example with screencapture.",
              symbol: "rectangle.dashed.badge.record", pane: "Privacy_ScreenCapture"),
        .init(service: "kTCCServiceCamera", name: "Camera",
              detail: "Using the camera.", symbol: "camera", pane: "Privacy_Camera"),
        .init(service: "kTCCServiceMicrophone", name: "Microphone",
              detail: "Using the microphone.", symbol: "mic", pane: "Privacy_Microphone"),
        .init(service: "kTCCServiceDeveloperTool", name: "Developer Tools",
              detail: "Running software that does not meet the system's security policy.",
              symbol: "hammer", pane: "Privacy_DevTools"),
    ]

    func refresh() {
        let bundleID = Bundle.main.bundleIdentifier ?? "local.aicodedeck"
        let bundlePath = Bundle.main.bundlePath
        let userDB = Self.home + "/Library/Application Support/com.apple.TCC/TCC.db"
        let systemDB = "/Library/Application Support/com.apple.TCC/TCC.db"

        let userRecords = Self.readRecords(userDB, bundleID: bundleID, bundlePath: bundlePath)
        hasFullDisk = userRecords != nil
        var records = userRecords ?? []
        records += Self.readRecords(systemDB, bundleID: bundleID, bundlePath: bundlePath) ?? []

        var result: [PermissionRow] = []
        var known = Set<String>()
        for def in Self.definitions {
            known.insert(def.service)
            let matching = records.filter { $0.service == def.service }

            // Automation is granted per controlled app, so it gets one row each.
            if def.service == "kTCCServiceAppleEvents", !matching.isEmpty {
                for record in matching {
                    result.append(PermissionRow(
                        id: def.service + ":" + record.target,
                        name: "Automation: \(record.target)",
                        detail: def.detail, symbol: def.symbol, pane: def.pane,
                        state: record.state, probe: nil))
                }
                continue
            }

            let state: PermissionState
            if def.service == "kTCCServiceSystemPolicyAllFiles" {
                state = hasFullDisk ? .allowed : .notGranted
            } else if hasFullDisk {
                state = matching.first?.state ?? .notGranted
            } else {
                state = directState(def.service)
            }
            result.append(PermissionRow(
                id: def.service, name: def.name, detail: def.detail, symbol: def.symbol,
                pane: def.pane, state: state, probe: hasFullDisk ? nil : def.probe))
        }
        // Anything else macOS has on record for this app.
        for record in records where !known.contains(record.service) {
            let name = record.service.replacingOccurrences(of: "kTCCService", with: "")
            result.append(PermissionRow(
                id: record.service + ":" + record.target, name: name,
                detail: "Recorded by macOS for this app.", symbol: "lock.shield",
                pane: "Privacy", state: record.state, probe: nil))
        }
        rows = result
    }

    /// What can be learned without the privacy database and without making
    /// macOS show a prompt.
    private func directState(_ service: String) -> PermissionState {
        switch service {
        case "kTCCServiceAccessibility":
            return AXIsProcessTrusted() ? .allowed : .notGranted
        case "kTCCServiceScreenCapture":
            return CGPreflightScreenCaptureAccess() ? .allowed : .notGranted
        case "kTCCServiceCamera":
            return Self.capture(.video)
        case "kTCCServiceMicrophone":
            return Self.capture(.audio)
        default:
            return probed[service] ?? .unknown
        }
    }

    private static func capture(_ type: AVMediaType) -> PermissionState {
        switch AVCaptureDevice.authorizationStatus(for: type) {
        case .authorized: return .allowed
        case .denied, .restricted: return .denied
        default: return .notGranted
        }
    }

    /// Tries to list the folder. If macOS has not asked about it yet, this is
    /// what makes the prompt appear.
    func check(_ row: PermissionRow) {
        guard let path = row.probe else { return }
        do {
            _ = try FileManager.default.contentsOfDirectory(atPath: path)
            probed[row.id] = .allowed
        } catch {
            probed[row.id] = .denied
        }
        refresh()
    }

    func openSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Privacy database

    private struct Record {
        var service: String
        var state: PermissionState
        var target: String
    }

    /// Returns nil when the database cannot be read, which is the normal case
    /// without Full Disk Access.
    private static func readRecords(_ path: String, bundleID: String, bundlePath: String) -> [Record]? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        defer { sqlite3_close(db) }

        let sql = "SELECT service, auth_value, indirect_object_identifier FROM access WHERE client = ?1 OR client = ?2"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, bundleID, -1, transient)
        sqlite3_bind_text(statement, 2, bundlePath, -1, transient)

        var records: [Record] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { return nil }
            guard let service = sqlite3_column_text(statement, 0) else { continue }
            let auth = sqlite3_column_int(statement, 1)
            let target = sqlite3_column_text(statement, 2).map { String(cString: $0) } ?? ""
            let state: PermissionState
            switch auth {
            case 2, 3: state = .allowed
            case 0: state = .denied
            default: state = .unknown
            }
            records.append(Record(service: String(cString: service), state: state,
                                  target: target == "UNUSED" ? "" : target))
        }
        return records
    }
}

struct PermissionsView: View {
    @StateObject private var model = PermissionsModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("The coding agents and the commands they run live inside AI Code Deck, so macOS counts their file and system access as AI Code Deck's. That is why the prompts you saw named this app.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !model.hasFullDisk {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "info.circle.fill").foregroundStyle(.blue)
                    Text("macOS only shows an app its complete permission list when the app has Full Disk Access. Without it, some rows read “Unknown”. Press Check on a folder to find out; if macOS has not asked about that folder yet, the prompt will appear.")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.blue.opacity(0.1)))
            }

            List(model.rows) { row in
                HStack(spacing: 10) {
                    Image(systemName: row.symbol)
                        .frame(width: 22)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(row.name)
                        Text(row.detail).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Label(row.state.label, systemImage: row.state.symbol)
                        .foregroundStyle(row.state.color)
                        .font(.callout)
                    if row.probe != nil, row.state == .unknown {
                        Button("Check") { model.check(row) }
                    }
                    Button {
                        model.openSettings(row.pane)
                    } label: {
                        Image(systemName: "arrow.up.forward.app")
                    }
                    .buttonStyle(.borderless)
                    .help("Open this in System Settings")
                }
                .padding(.vertical, 2)
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            .clipShape(RoundedRectangle(cornerRadius: 8))

            HStack {
                Text("To change a permission, use System Settings › Privacy & Security.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Refresh") { model.refresh() }
                Button("Open Privacy & Security") { model.openSettings("Privacy") }
            }
        }
        .padding(16)
        .frame(width: 640, height: 600)
        .onAppear { model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refresh()
        }
    }
}

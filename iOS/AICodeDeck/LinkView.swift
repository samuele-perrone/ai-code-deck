import SwiftUI
import VisionKit

/// Links a Mac: scan the QR code from the Mac's Settings, or paste its link.
struct LinkView: View {
    @EnvironmentObject private var model: PhoneModel
    @Environment(\.dismiss) private var dismiss
    @State private var pasted = ""

    private var canScan: Bool { DataScannerViewController.isSupported && DataScannerViewController.isAvailable }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("On your Mac, open AI Code Deck → Settings → Remote Access, turn it on and click Show QR Code.")
                        .foregroundStyle(.secondary)
                }
                if canScan {
                    Section {
                        QRScanner { code in
                            guard !model.linking else { return }
                            model.link(url: code)
                        }
                        .frame(height: 300)
                        .listRowInsets(EdgeInsets())
                        .overlay {
                            if model.linking {
                                ProgressView("Linking…")
                                    .padding()
                                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                            }
                        }
                    }
                }
                Section(canScan ? "Or paste the link" : "Paste the link") {
                    TextField("aicodedeck://link?d=…", text: $pasted, axis: .vertical)
                        .lineLimit(1...3)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.footnote.monospaced())
                    HStack {
                        Button("Paste") { pasted = UIPasteboard.general.string ?? "" }
                            .buttonStyle(.borderless)
                        Spacer()
                        Button("Link") { model.link(url: pasted) }
                            .buttonStyle(.borderless)
                            .disabled(pasted.isEmpty || model.linking)
                    }
                }
                if let error = model.linkError {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                }
                if model.linking && !canScan {
                    Section { ProgressView("Linking…") }
                }
            }
            .navigationTitle("Link a Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .onAppear { model.linkError = nil }
        }
    }
}

/// The camera, looking for QR codes.
private struct QRScanner: UIViewControllerRepresentable {
    let found: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                qualityLevel: .balanced, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        context.coordinator.found = found
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(found: found) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var found: (String) -> Void
        init(found: @escaping (String) -> Void) { self.found = found }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in items {
                if case .barcode(let code) = item, let text = code.payloadStringValue, text.hasPrefix("aicodedeck://") {
                    found(text)
                    return
                }
            }
        }
    }
}

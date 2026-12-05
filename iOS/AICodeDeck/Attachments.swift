import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The paperclip above a terminal: send a photo or a file to the Mac, which
/// saves it and pastes its path into the tab for the agent to read.
struct AttachMenu: View {
    @EnvironmentObject private var model: PhoneModel
    @State private var photo: PhotosPickerItem?
    @State private var choosingPhoto = false
    @State private var takingPhoto = false
    @State private var choosingFile = false

    var body: some View {
        Menu {
            Button { choosingPhoto = true } label: { Label("Photo Library", systemImage: "photo.on.rectangle") }
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button { takingPhoto = true } label: { Label("Take Photo", systemImage: "camera") }
            }
            Button { choosingFile = true } label: { Label("Choose File", systemImage: "folder") }
        } label: {
            Image(systemName: model.uploading.isEmpty ? "paperclip" : "arrow.up.circle")
        }
        .accessibilityLabel("Attach a photo or file")
        .photosPicker(isPresented: $choosingPhoto, selection: $photo, matching: .images)
        .onChange(of: photo) { _, item in
            guard let item else { return }
            photo = nil
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self) else {
                    model.banner = "That photo could not be read."
                    return
                }
                send(image: UIImage(data: data), original: data)
            }
        }
        .fullScreenCover(isPresented: $takingPhoto) {
            CameraPicker { image in send(image: image, original: nil) }
                .ignoresSafeArea()
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.item]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else {
                model.banner = "That file could not be read."
                return
            }
            model.upload(data, name: url.lastPathComponent)
        }
        .disabled(model.selected == nil)
    }

    /// Photos go as JPEG at most 2048 pixels across, which agents read well
    /// and which keeps them quick to send.
    private func send(image: UIImage?, original: Data?) {
        guard let image, let jpeg = Self.jpeg(image) else {
            if let original { model.upload(original, name: "photo-\(Self.stamp()).jpg") }
            return
        }
        model.upload(jpeg, name: "photo-\(Self.stamp()).jpg")
    }

    static func jpeg(_ image: UIImage, longestSide: CGFloat = 2048) -> Data? {
        let size = image.size
        let scale = min(1, longestSide / max(size.width, size.height, 1))
        let target = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return resized.jpegData(compressionQuality: 0.85)
    }

    static func stamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter.string(from: Date())
    }
}

/// The camera, for taking a photo to send.
private struct CameraPicker: UIViewControllerRepresentable {
    let taken: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { parent.taken(image) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}

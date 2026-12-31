import SwiftUI
import VisionKit
import PhotosUI
import UniformTypeIdentifiers
import CsKit

/// Anhänge vorbereiten: Fotos verkleinern und ohne Metadaten (Aufnahmeort!) ablegen, andere Dateien unverändert übernehmen.
enum Attach {
    static let maxEdge: CGFloat = 2560

    private static func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("anhang/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func safe(_ name: String) -> String {
        let s = String(name.map { $0.isLetter || $0.isNumber || ". _-".contains($0) ? $0 : "_" }.suffix(80))
        return s.isEmpty ? "datei" : s
    }

    private static func check(_ url: URL, _ maxBytes: Int) throws -> URL {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        if size > maxBytes {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            throw ApiError(413, "„\(url.lastPathComponent)“ ist zu groß (höchstens \(Fmt.size(maxBytes))).")
        }
        return url
    }

    /// Bild neu kodieren: JPEG (PNG bleibt PNG), lange Kante höchstens 2560 px, keine EXIF-/GPS-Daten.
    static func photo(_ image: UIImage, name: String, png: Bool = false, maxBytes: Int) throws -> URL {
        let size = image.size
        let scale = min(1, maxEdge / max(size.width, size.height, 1))
        let target = CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: target, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
        guard let data = png ? resized.pngData() : resized.jpegData(compressionQuality: 0.85) else { throw ApiError(0, "Das Bild lässt sich nicht lesen.") }
        let base = (safe(name) as NSString).deletingPathExtension
        let url = try folder().appendingPathComponent(base + (png ? ".png" : ".jpg"))
        try data.write(to: url)
        return try check(url, maxBytes)
    }

    static func file(_ source: URL, maxBytes: Int) throws -> URL {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let url = try folder().appendingPathComponent(safe(source.lastPathComponent))
        do { try FileManager.default.copyItem(at: source, to: url) } catch { throw ApiError(0, "Die Datei lässt sich nicht lesen.") }
        return try check(url, maxBytes)
    }
}

/// Auswahl von Fotos und Dateien; `files` enthält Dateien im Zwischenspeicher der App.
struct AttachmentPicker: View {
    @Binding var files: [URL]
    @Environment(Repo.self) private var repo
    @State private var photos: [PhotosPickerItem] = []
    @State private var importing = false
    @State private var camera = false
    @State private var scanning = false
    @State private var busy = false

    private var maxBytes: Int { repo.session?.maxFileBytes ?? 10_000_000 }

    var body: some View {
        HStack {
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button { camera = true } label: { Label("Foto", systemImage: "camera") }
            }
            if VNDocumentCameraViewController.isSupported {
                Button { scanning = true } label: { Label("Scannen", systemImage: "doc.viewfinder") }
            }
            PhotosPicker(selection: $photos, maxSelectionCount: 10, matching: .images) { Label("Bilder", systemImage: "photo") }
            Button { importing = true } label: { Label("Datei", systemImage: "paperclip") }
            if busy { ProgressView() }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .onChange(of: photos) { _, items in
            guard !items.isEmpty else { return }
            photos = []
            let limit = maxBytes
            perform($busy) {
                for (n, item) in items.enumerated() {
                    guard let data = try await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else { throw ApiError(0, "Das Bild lässt sich nicht lesen.") }
                    let png = item.supportedContentTypes.contains(.png)
                    files.append(try Attach.photo(image, name: "Bild-\(Fmt.stamp(Date()).filter(\.isNumber))-\(n + 1)", png: png, maxBytes: limit))
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                do { for u in urls { files.append(try Attach.file(u, maxBytes: maxBytes)) } } catch { say(error.localizedDescription) }
            case .failure(let e): say(e.localizedDescription)
            }
        }
        .fullScreenCover(isPresented: $scanning) {
            DocumentScanner { pdf in
                scanning = false
                guard let pdf else { return }
                do { files.append(try Attach.file(pdf, maxBytes: maxBytes)) } catch { say(error.localizedDescription) }
            }
            .ignoresSafeArea()
        }
        .fullScreenCover(isPresented: $camera) {
            Camera { image in
                camera = false
                guard let image else { return }
                do { files.append(try Attach.photo(image, name: "Foto-\(Int(Date().timeIntervalSince1970))", maxBytes: maxBytes)) } catch { say(error.localizedDescription) }
            }
            .ignoresSafeArea()
        }
        ForEach(files, id: \.self) { f in
            HStack {
                Image(systemName: Api.mime(f.lastPathComponent).hasPrefix("image/") ? "photo" : "doc").foregroundStyle(.secondary)
                let size = (try? FileManager.default.attributesOfItem(atPath: f.path)[.size] as? Int) ?? 0
                Text("\(f.lastPathComponent) (\(Fmt.size(size)))").lineLimit(1)
                Spacer()
                Button { files.removeAll { $0 == f } } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("\(f.lastPathComponent) entfernen")
            }
        }
    }
}

/// Kamera des Systems
struct Camera: UIViewControllerRepresentable {
    let done: (UIImage?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let p = UIImagePickerController()
        p.sourceType = .camera
        p.delegate = context.coordinator
        return p
    }

    func updateUIViewController(_ vc: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(done) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let done: (UIImage?) -> Void
        init(_ done: @escaping (UIImage?) -> Void) { self.done = done }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            done(info[.originalImage] as? UIImage)
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { done(nil) }
    }
}

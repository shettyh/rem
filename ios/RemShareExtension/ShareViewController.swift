import ImageIO
import PDFKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// System & Safari Share Sheet extension entry point.
///
/// Memory discipline:
/// - Never links `RemCore.xcframework` or opens SQLite directly, staying far below iOS's
///   ~120 MB Share Extension ceiling.
/// - Reads only the lightweight `decks-snapshot.json` from the App Group container.
/// - Downscales shared images using `CGImageSourceCreateThumbnailAtIndex` (avoiding full
///   uncompressed bitmap decode in RAM) before writing atomic queue items into
///   `pending-captures/` for `RemApp` to ingest cleanly into SQLite.
@objc(ShareViewController)
final class ShareViewController: UIViewController {
    private var model = ShareCaptureViewModel()
    private var hostingController: UIHostingController<ShareCaptureView>?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        loadDeckOptions()

        let rootView = ShareCaptureView(
            model: model,
            onCancel: { [weak self] in self?.cancelShare() },
            onSave: { [weak self] in self?.saveCapture() }
        )

        let host = UIHostingController(rootView: rootView)
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        host.didMove(toParent: self)
        self.hostingController = host

        Task { @MainActor [weak self] in
            await self?.extractSharedItems()
        }
    }

    private func loadDeckOptions() {
        if let container = RemSharedContainer.live(),
           let snapshot = DeckListSnapshotStore.read(from: container)
        {
            model.decks = snapshot.decks
            let lastDeckId = RemAppGroup.sharedDefaults?.string(forKey: RemAppGroup.lastShareDeckIdKey)
            if let lastDeckId, snapshot.decks.contains(where: { $0.id == lastDeckId }) {
                model.selectedDeckId = lastDeckId
            } else if let defaultId = snapshot.defaultDeckId,
                      snapshot.decks.contains(where: { $0.id == defaultId })
            {
                model.selectedDeckId = defaultId
            } else {
                model.selectedDeckId = snapshot.decks.first?.id
            }
        } else {
            model.decks = []
            model.selectedDeckId = nil
        }
    }

    @MainActor
    private func extractSharedItems() async {
        model.isExtracting = true
        defer { model.isExtracting = false }

        guard let extensionItems = extensionContext?.inputItems as? [NSExtensionItem] else {
            return
        }

        var extractedText: String?
        var extractedURL: URL?
        var extractedTitle: String?
        var extractedImages: [ShareDraftImage] = []

        for item in extensionItems {
            if extractedTitle == nil,
               let title = item.attributedTitle?.string.trimmingCharacters(in: .whitespacesAndNewlines),
               !title.isEmpty
            {
                extractedTitle = title
            }
            if extractedText == nil,
               let content = item.attributedContentText?.string.trimmingCharacters(in: .whitespacesAndNewlines),
               !content.isEmpty
            {
                extractedText = content
            }

            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
                   extractedImages.count < 4
                {
                    if let image = await Self.loadImage(from: provider) {
                        extractedImages.append(image)
                    }
                    continue
                }

                if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) {
                    if let pdfResult = await Self.loadPDF(from: provider) {
                        if extractedTitle == nil { extractedTitle = pdfResult.title }
                        if extractedText == nil { extractedText = pdfResult.text }
                    }
                    continue
                }

                if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    if let url = await Self.loadURL(from: provider) {
                        if url.isFileURL {
                            if url.pathExtension.lowercased() == "pdf" {
                                if let pdfResult = Self.extractPDFMetadata(from: url) {
                                    if extractedTitle == nil { extractedTitle = pdfResult.title }
                                    if extractedText == nil { extractedText = pdfResult.text }
                                }
                            } else if let fileImage = Self.downscaleImage(at: url), extractedImages.count < 4 {
                                extractedImages.append(fileImage)
                            }
                        } else if extractedURL == nil {
                            extractedURL = url
                        }
                    }
                    continue
                }

                if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    if let text = await Self.loadPlainText(from: provider), !text.isEmpty {
                        if extractedText == nil {
                            extractedText = text
                        } else if extractedText != text {
                            extractedText = (extractedText ?? "") + "\n\n" + text
                        }
                    }
                }
            }
        }

        let draft = ShareCaptureDraftFormatter.buildInitialDraft(
            text: extractedText,
            url: extractedURL,
            pageTitle: extractedTitle,
            hasImage: !extractedImages.isEmpty
        )
        model.front = draft.front
        model.back = draft.back
        model.sourceURL = draft.sourceURL
        model.sourceTitle = draft.sourceTitle
        model.images = extractedImages
    }

    @MainActor
    private func saveCapture() {
        guard model.canSave else { return }
        guard let container = RemSharedContainer.live() else {
            model.errorMessage = "Could not access rem's shared storage container."
            return
        }

        model.isSaving = true
        model.errorMessage = nil

        let selectedDeck = model.decks.first(where: { $0.id == model.selectedDeckId })
        if let deckId = selectedDeck?.id {
            RemAppGroup.sharedDefaults?.set(deckId, forKey: RemAppGroup.lastShareDeckIdKey)
        }

        let imagePayloads = model.images.map { image in
            ShareImagePayload(
                data: image.data,
                mimeType: image.mimeType,
                altText: image.altText,
                placement: model.imagePlacement
            )
        }

        do {
            try ShareCaptureQueue.enqueue(
                front: model.front,
                back: model.back,
                deckId: selectedDeck?.id,
                deckName: selectedDeck?.name ?? "Inbox",
                tags: [],
                sourceURL: model.includeSourceLink ? model.sourceURL : nil,
                sourceTitle: model.includeSourceLink ? model.sourceTitle : nil,
                images: imagePayloads,
                in: container
            )
            model.didSave = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.extensionContext?.completeRequest(returningItems: nil)
            }
        } catch {
            model.isSaving = false
            model.errorMessage = "Could not save card: \(error.localizedDescription)"
        }
    }

    private func cancelShare() {
        let error = NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)
        extensionContext?.cancelRequest(withError: error)
    }

    // MARK: - Memory-Safe Attachment Loaders

    private static let maxImageDimension: CGFloat = 1600

    private static func loadURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                if let url = item as? URL {
                    continuation.resume(returning: url)
                } else if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    continuation.resume(returning: url)
                } else if let str = item as? String, let url = URL(string: str) {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private static func loadPlainText(from provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                if let str = item as? String {
                    continuation.resume(returning: str.trimmingCharacters(in: .whitespacesAndNewlines))
                } else if let attributed = item as? NSAttributedString {
                    continuation.resume(returning: attributed.string.trimmingCharacters(in: .whitespacesAndNewlines))
                } else if let data = item as? Data, let str = String(data: data, encoding: .utf8) {
                    continuation.resume(returning: str.trimmingCharacters(in: .whitespacesAndNewlines))
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private static func loadImage(from provider: NSItemProvider) async -> ShareDraftImage? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.image.identifier, options: nil) { item, _ in
                if let url = item as? URL {
                    continuation.resume(returning: downscaleImage(at: url))
                } else if let data = item as? Data {
                    continuation.resume(returning: downscaleImage(data: data))
                } else if let image = item as? UIImage {
                    continuation.resume(returning: downscaleImage(uiImage: image))
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private static func loadPDF(from provider: NSItemProvider) async -> (title: String?, text: String?)? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.pdf.identifier, options: nil) { item, _ in
                if let url = item as? URL {
                    continuation.resume(returning: extractPDFMetadata(from: url))
                } else if let data = item as? Data, let doc = PDFDocument(data: data) {
                    continuation.resume(returning: extractPDFMetadata(from: doc, fallbackTitle: nil))
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private static func extractPDFMetadata(from url: URL) -> (title: String?, text: String?)? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let doc = PDFDocument(url: url) else { return nil }
        let filenameTitle = url.deletingPathExtension().lastPathComponent
        return extractPDFMetadata(from: doc, fallbackTitle: filenameTitle)
    }

    private static func extractPDFMetadata(
        from document: PDFDocument,
        fallbackTitle: String?
    ) -> (title: String?, text: String?) {
        let attrTitle = document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String
        let title = (attrTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? attrTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
            : fallbackTitle
        let firstPageText = document.page(at: 0)?.string?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let boundedText: String? = firstPageText.map { raw in
            raw.count > 1200 ? String(raw.prefix(1200)) + "…" : raw
        }
        return (title, boundedText)
    }

    /// Downscales an image directly from disk via ImageIO without decoding full-res pixels into RAM.
    private static func downscaleImage(at url: URL) -> ShareDraftImage? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return encodeThumbnail(from: source, altText: url.deletingPathExtension().lastPathComponent)
    }

    private static func downscaleImage(data: Data) -> ShareDraftImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return encodeThumbnail(from: source, altText: nil)
    }

    private static func downscaleImage(uiImage: UIImage) -> ShareDraftImage? {
        let maxSide = max(uiImage.size.width, uiImage.size.height)
        let targetImage: UIImage
        if maxSide > maxImageDimension, maxSide > 0 {
            let scale = maxImageDimension / maxSide
            let newSize = CGSize(
                width: floor(uiImage.size.width * scale),
                height: floor(uiImage.size.height * scale)
            )
            let renderer = UIGraphicsImageRenderer(size: newSize)
            targetImage = renderer.image { _ in
                uiImage.draw(in: CGRect(origin: .zero, size: newSize))
            }
        } else {
            targetImage = uiImage
        }
        guard let jpegData = targetImage.jpegData(compressionQuality: 0.84) else { return nil }
        let preview = makePreviewThumbnail(from: targetImage)
        return ShareDraftImage(data: jpegData, mimeType: "image/jpeg", altText: nil, preview: preview)
    }

    private static func encodeThumbnail(from source: CGImageSource, altText: String?) -> ShareDraftImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: false,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxImageDimension),
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let uiImage = UIImage(cgImage: cgImage)
        guard let jpegData = uiImage.jpegData(compressionQuality: 0.84) else { return nil }
        let preview = makePreviewThumbnail(from: uiImage)
        return ShareDraftImage(data: jpegData, mimeType: "image/jpeg", altText: altText, preview: preview)
    }

    private static func makePreviewThumbnail(from image: UIImage) -> UIImage {
        let maxThumb: CGFloat = 160
        let maxSide = max(image.size.width, image.size.height)
        guard maxSide > maxThumb, maxSide > 0 else { return image }
        let scale = maxThumb / maxSide
        let size = CGSize(width: floor(image.size.width * scale), height: floor(image.size.height * scale))
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }
}

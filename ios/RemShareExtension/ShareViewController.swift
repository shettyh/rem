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
/// - Prefers `loadFileRepresentation(forTypeIdentifier:)` for images and PDFs, downscaling
///   images directly from disk via `CGImageSourceCreateThumbnailAtIndex` synchronously inside
///   the callback before the temporary file is removed, and using explicit `scale = 1` pixel
///   dimensions when re-rendering `UIImage` fallbacks.
@objc(ShareViewController)
final class ShareViewController: UIViewController {
    private static let maxImages = 4
    private nonisolated static let maxImageDimension: CGFloat = 1600
    private nonisolated static let maxTextFileBytes = 64 * 1024

    private var model = ShareCaptureViewModel()
    private var hostingController: UIHostingController<ShareCaptureView>?
    private var extractionTask: Task<Void, Never>?

    deinit {
        extractionTask?.cancel()
    }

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

        extractionTask?.cancel()
        extractionTask = Task { @MainActor [weak self] in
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
        model.noticeMessage = nil
        defer { model.isExtracting = false }

        guard let extensionItems = extensionContext?.inputItems as? [NSExtensionItem] else {
            model.noticeMessage = "Nothing could be extracted from the shared item. You can type a card manually or cancel."
            return
        }

        var extractedText: String?
        var extractedURL: URL?
        var extractedTitle: String?
        var extractedImages: [ShareDraftImage] = []

        for item in extensionItems {
            if Task.isCancelled { return }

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
                if Task.isCancelled { return }

                if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    if extractedImages.count < Self.maxImages,
                       let image = await Self.loadImage(from: provider)
                    {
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

                var consumedURLAsMediaOrDocument = false
                if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    if let url = await Self.loadURL(from: provider) {
                        if url.isFileURL {
                            let ext = url.pathExtension.lowercased()
                            let fileType = UTType(filenameExtension: ext)
                            if ext == "pdf" || fileType?.conforms(to: .pdf) == true {
                                let pdfResult = await Task.detached(priority: .userInitiated) {
                                    Self.extractPDFMetadata(from: url)
                                }.value
                                if let pdfResult {
                                    if extractedTitle == nil { extractedTitle = pdfResult.title }
                                    if extractedText == nil { extractedText = pdfResult.text }
                                    consumedURLAsMediaOrDocument = true
                                }
                            } else if Self.isTextFileExtension(ext) || fileType?.conforms(to: .plainText) == true {
                                let textResult = await Task.detached(priority: .userInitiated) {
                                    Self.loadTextFile(at: url)
                                }.value
                                if let textResult {
                                    if extractedTitle == nil { extractedTitle = textResult.title }
                                    if extractedText == nil {
                                        extractedText = textResult.text
                                    } else if let extra = textResult.text, extractedText != extra {
                                        extractedText = (extractedText ?? "") + "\n\n" + extra
                                    }
                                    consumedURLAsMediaOrDocument = true
                                }
                            } else if extractedImages.count < Self.maxImages {
                                let fileImage = await Task.detached(priority: .userInitiated) {
                                    Self.downscaleImage(at: url)
                                }.value
                                if let fileImage {
                                    extractedImages.append(fileImage)
                                    consumedURLAsMediaOrDocument = true
                                }
                            }
                        } else if extractedURL == nil {
                            extractedURL = url
                        }
                    }
                    if consumedURLAsMediaOrDocument {
                        continue
                    }
                }

                if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    if let text = await Self.loadPlainText(from: provider), !text.isEmpty {
                        if text != extractedURL?.absoluteString {
                            if extractedText == nil {
                                extractedText = text
                            } else if extractedText != text {
                                extractedText = (extractedText ?? "") + "\n\n" + text
                            }
                        }
                    }
                }
            }
        }

        if Task.isCancelled { return }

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

        if draft.front.isEmpty && draft.back.isEmpty && draft.sourceURL == nil && extractedImages.isEmpty {
            model.noticeMessage = "Couldn’t extract supported content from the shared item. You can still type a card below or cancel."
        }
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

    @MainActor
    private func cancelShare() {
        guard !model.isSaving, !model.didSave else { return }
        extractionTask?.cancel()
        extractionTask = nil
        let error = NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)
        extensionContext?.cancelRequest(withError: error)
    }

    // MARK: - Memory-Safe Attachment Loaders

    private nonisolated static func isTextFileExtension(_ ext: String) -> Bool {
        switch ext {
        case "txt", "md", "markdown", "text":
            return true
        default:
            return false
        }
    }

    private nonisolated static func loadURL(from provider: NSItemProvider) async -> URL? {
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

    private nonisolated static func loadPlainText(from provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                if let str = item as? String {
                    continuation.resume(returning: str.trimmingCharacters(in: .whitespacesAndNewlines))
                } else if let attributed = item as? NSAttributedString {
                    continuation.resume(returning: attributed.string.trimmingCharacters(in: .whitespacesAndNewlines))
                } else if let url = item as? URL, url.isFileURL {
                    continuation.resume(returning: loadTextFile(at: url)?.text)
                } else if let data = item as? Data, let str = String(data: data, encoding: .utf8) {
                    continuation.resume(returning: str.trimmingCharacters(in: .whitespacesAndNewlines))
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private nonisolated static func loadTextFile(at url: URL) -> (title: String?, text: String?)? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: maxTextFileBytes)) ?? Data()
        guard !data.isEmpty,
              let raw = String(data: data, encoding: .utf8)?
                  .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty
        else {
            return nil
        }
        let filenameTitle = url.deletingPathExtension().lastPathComponent
        let title = filenameTitle.isEmpty ? nil : filenameTitle
        return (title, raw)
    }

    private nonisolated static func loadImage(from provider: NSItemProvider) async -> ShareDraftImage? {
        if let fromFile = await loadImageViaFileRepresentation(from: provider) {
            return fromFile
        }
        return await loadImageViaItem(from: provider)
    }

    private nonisolated static func loadImageViaFileRepresentation(from provider: NSItemProvider) async -> ShareDraftImage? {
        await withCheckedContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, _ in
                // Must downscale synchronously before returning because the system deletes `url`
                // as soon as this completion handler exits.
                guard let url else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: downscaleImage(at: url))
            }
        }
    }

    private nonisolated static func loadImageViaItem(from provider: NSItemProvider) async -> ShareDraftImage? {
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

    private nonisolated static func loadPDF(from provider: NSItemProvider) async -> (title: String?, text: String?)? {
        if let fromFile = await loadPDFViaFileRepresentation(from: provider) {
            return fromFile
        }
        return await loadPDFViaItem(from: provider)
    }

    private nonisolated static func loadPDFViaFileRepresentation(from provider: NSItemProvider) async -> (title: String?, text: String?)? {
        await withCheckedContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: UTType.pdf.identifier) { url, _ in
                // Must parse PDF synchronously before returning while the temporary file is alive.
                guard let url else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: extractPDFMetadata(from: url))
            }
        }
    }

    private nonisolated static func loadPDFViaItem(from provider: NSItemProvider) async -> (title: String?, text: String?)? {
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

    private nonisolated static func extractPDFMetadata(from url: URL) -> (title: String?, text: String?)? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let doc = PDFDocument(url: url) else { return nil }
        let filenameTitle = url.deletingPathExtension().lastPathComponent
        return extractPDFMetadata(from: doc, fallbackTitle: filenameTitle)
    }

    private nonisolated static func extractPDFMetadata(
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
    private nonisolated static func downscaleImage(at url: URL) -> ShareDraftImage? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return encodeThumbnail(from: source, altText: url.deletingPathExtension().lastPathComponent)
    }

    private nonisolated static func downscaleImage(data: Data) -> ShareDraftImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return encodeThumbnail(from: source, altText: nil)
    }

    private nonisolated static func downscaleImage(uiImage: UIImage) -> ShareDraftImage? {
        // Compute true pixel dimensions (`size * scale`) and force renderer `scale = 1`
        // so `@3x` iPhones never skip downscaling or allocate 3× oversized RGBA bitmaps.
        let imageScale = max(uiImage.scale, 1)
        let pixelWidth = uiImage.size.width * imageScale
        let pixelHeight = uiImage.size.height * imageScale
        let maxSide = max(pixelWidth, pixelHeight)

        let targetImage: UIImage
        if maxSide > maxImageDimension, maxSide > 0 {
            let ratio = maxImageDimension / maxSide
            let newSize = CGSize(
                width: max(1, floor(pixelWidth * ratio)),
                height: max(1, floor(pixelHeight * ratio))
            )
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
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

    private nonisolated static func encodeThumbnail(from source: CGImageSource, altText: String?) -> ShareDraftImage? {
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

    private nonisolated static func makePreviewThumbnail(from image: UIImage) -> UIImage {
        let maxThumb: CGFloat = 160
        let imageScale = max(image.scale, 1)
        let pixelWidth = image.size.width * imageScale
        let pixelHeight = image.size.height * imageScale
        let maxSide = max(pixelWidth, pixelHeight)
        guard maxSide > maxThumb, maxSide > 0 else { return image }
        let ratio = maxThumb / maxSide
        let size = CGSize(
            width: max(1, floor(pixelWidth * ratio)),
            height: max(1, floor(pixelHeight * ratio))
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }
}

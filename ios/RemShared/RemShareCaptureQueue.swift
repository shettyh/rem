import Foundation

public enum ShareAttachmentPlacement: String, Codable, Equatable, Sendable {
    case front
    case back
}

public struct PendingShareAttachment: Codable, Equatable, Sendable {
    public let filename: String
    public let mimeType: String
    public let altText: String?
    public let placement: ShareAttachmentPlacement

    public init(
        filename: String,
        mimeType: String,
        altText: String? = nil,
        placement: ShareAttachmentPlacement = .front
    ) {
        self.filename = filename
        self.mimeType = mimeType
        self.altText = altText
        self.placement = placement
    }
}

public struct ShareImagePayload: Equatable, Sendable {
    public let data: Data
    public let mimeType: String
    public let altText: String?
    public let placement: ShareAttachmentPlacement

    public init(
        data: Data,
        mimeType: String,
        altText: String? = nil,
        placement: ShareAttachmentPlacement = .front
    ) {
        self.data = data
        self.mimeType = mimeType
        self.altText = altText
        self.placement = placement
    }
}

/// Atomic queue item persisted by `RemShareExtension` and ingested into SQLite by `RemApp`.
public struct PendingShareCapture: Codable, Equatable, Identifiable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let id: String
    public let createdAtMs: Int64
    public let deckId: String?
    public let deckName: String?
    public let front: String
    public let back: String
    public let tags: [String]
    public let sourceURL: String?
    public let sourceTitle: String?
    public let attachments: [PendingShareAttachment]

    public init(
        schemaVersion: Int = PendingShareCapture.currentSchemaVersion,
        id: String = UUID().uuidString,
        createdAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        deckId: String?,
        deckName: String?,
        front: String,
        back: String,
        tags: [String] = [],
        sourceURL: String? = nil,
        sourceTitle: String? = nil,
        attachments: [PendingShareAttachment] = []
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.createdAtMs = createdAtMs
        self.deckId = deckId
        self.deckName = deckName
        self.front = front
        self.back = back
        self.tags = tags
        self.sourceURL = sourceURL
        self.sourceTitle = sourceTitle
        self.attachments = attachments
    }
}

/// Result returned when `RemApp` ingests queued Share Extension captures into the SQLite collection.
public struct ShareCaptureIngestionResult: Equatable, Sendable {
    public let ingestedCaptures: Int
    public let createdCards: Int
    public let failedCaptures: Int

    public static let empty = ShareCaptureIngestionResult(
        ingestedCaptures: 0,
        createdCards: 0,
        failedCaptures: 0
    )

    public init(ingestedCaptures: Int, createdCards: Int, failedCaptures: Int) {
        self.ingestedCaptures = ingestedCaptures
        self.createdCards = createdCards
        self.failedCaptures = failedCaptures
    }
}

/// File-backed atomic FIFO queue in `<AppGroup>/rem/pending-captures/`.
///
/// Media blobs are written atomically to `pending-captures/media/` *before* the small JSON
/// envelope is written to `pending-captures/<id>.json`. This keeps extension memory low and
/// guarantees the main app never reads a capture whose attachment file is incomplete.
public enum ShareCaptureQueue {
    @discardableResult
    public static func enqueue(
        front: String,
        back: String,
        deckId: String?,
        deckName: String?,
        tags: [String] = [],
        sourceURL: String? = nil,
        sourceTitle: String? = nil,
        images: [ShareImagePayload] = [],
        in container: RemSharedContainer,
        id: String = UUID().uuidString,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        fileManager: FileManager = .default
    ) throws -> PendingShareCapture {
        try container.ensureDirectoriesExist(fileManager: fileManager)

        var savedAttachments: [PendingShareAttachment] = []
        var writtenMediaURLs: [URL] = []

        do {
            for (index, image) in images.enumerated() {
                let ext = fileExtension(forMimeType: image.mimeType)
                let filename = "\(id)-\(index).\(ext)"
                let targetURL = container.pendingCapturesMediaDirectory.appendingPathComponent(
                    filename,
                    isDirectory: false
                )
                try image.data.write(to: targetURL, options: .atomic)
                writtenMediaURLs.append(targetURL)
                savedAttachments.append(
                    PendingShareAttachment(
                        filename: filename,
                        mimeType: image.mimeType,
                        altText: image.altText,
                        placement: image.placement
                    )
                )
            }

            let capture = PendingShareCapture(
                id: id,
                createdAtMs: nowMs,
                deckId: deckId,
                deckName: deckName,
                front: front,
                back: back,
                tags: tags,
                sourceURL: sourceURL,
                sourceTitle: sourceTitle,
                attachments: savedAttachments
            )

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let payload = try encoder.encode(capture)
            let envelopeURL = envelopeURL(forId: id, in: container)
            try payload.write(to: envelopeURL, options: .atomic)
            return capture
        } catch {
            for mediaURL in writtenMediaURLs {
                try? fileManager.removeItem(at: mediaURL)
            }
            throw error
        }
    }

    public static func listPending(
        in container: RemSharedContainer,
        fileManager: FileManager = .default
    ) -> [PendingShareCapture] {
        guard let urls = try? fileManager.contentsOfDirectory(
            at: container.pendingCapturesDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let decoder = JSONDecoder()
        var items: [PendingShareCapture] = []
        for url in urls where url.pathExtension.lowercased() == "json" {
            guard let data = try? Data(contentsOf: url),
                  let capture = try? decoder.decode(PendingShareCapture.self, from: data),
                  capture.schemaVersion == PendingShareCapture.currentSchemaVersion
            else {
                continue
            }
            items.append(capture)
        }

        return items.sorted { lhs, rhs in
            if lhs.createdAtMs != rhs.createdAtMs {
                return lhs.createdAtMs < rhs.createdAtMs
            }
            return lhs.id < rhs.id
        }
    }

    /// Returns a validated media URL inside `pending-captures/media/`, rejecting path traversal.
    public static func mediaURL(
        for attachment: PendingShareAttachment,
        in container: RemSharedContainer
    ) -> URL? {
        let name = attachment.filename
        guard !name.isEmpty,
              !name.contains("/"),
              !name.contains("\\"),
              !name.contains(".."),
              name == (name as NSString).lastPathComponent
        else {
            return nil
        }
        return container.pendingCapturesMediaDirectory.appendingPathComponent(name, isDirectory: false)
    }

    public static func remove(
        capture: PendingShareCapture,
        in container: RemSharedContainer,
        fileManager: FileManager = .default
    ) {
        let envelope = envelopeURL(forId: capture.id, in: container)
        try? fileManager.removeItem(at: envelope)
        for attachment in capture.attachments {
            if let mediaURL = mediaURL(for: attachment, in: container) {
                try? fileManager.removeItem(at: mediaURL)
            }
        }
    }

    public static func envelopeURL(forId id: String, in container: RemSharedContainer) -> URL {
        container.pendingCapturesDirectory.appendingPathComponent("\(id).json", isDirectory: false)
    }

    private static func fileExtension(forMimeType mimeType: String) -> String {
        switch mimeType.lowercased() {
        case "image/png":
            return "png"
        case "image/gif":
            return "gif"
        case "image/webp":
            return "webp"
        case "image/heic":
            return "heic"
        default:
            return "jpg"
        }
    }
}

/// Pure formatting helpers for turning shared text, URLs, quotes, and images into clean Markdown cards.
public enum ShareCaptureDraftFormatter {
    public struct InitialDraft: Equatable, Sendable {
        public let front: String
        public let back: String
        public let sourceURL: String?
        public let sourceTitle: String?
    }

    public static func buildInitialDraft(
        text: String?,
        url: URL?,
        pageTitle: String?,
        hasImage: Bool
    ) -> InitialDraft {
        let cleanedText = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nonEmptyText = (cleanedText?.isEmpty == false) ? cleanedText : nil

        let cleanedTitle = pageTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nonEmptyTitle = (cleanedTitle?.isEmpty == false) ? cleanedTitle : nil

        let urlString = url?.absoluteString
        let linkMarkdown: String? = {
            guard let urlString else { return nil }
            let label = nonEmptyTitle ?? url?.host ?? urlString
            return "[\(escapeMarkdownLinkLabel(label))](\(urlString))"
        }()

        // Text + URL (e.g. Safari selected quote or Notes excerpt with link)
        if let quote = nonEmptyText, let linkMarkdown {
            // If the shared text IS the URL itself, treat as URL-only.
            if quote == urlString {
                return InitialDraft(
                    front: nonEmptyTitle ?? url?.host ?? quote,
                    back: linkMarkdown,
                    sourceURL: urlString,
                    sourceTitle: nonEmptyTitle
                )
            }
            if let title = nonEmptyTitle, title != quote {
                return InitialDraft(
                    front: title,
                    back: "> \(quote.replacingOccurrences(of: "\n", with: "\n> "))\n\n\(linkMarkdown)",
                    sourceURL: urlString,
                    sourceTitle: title
                )
            }
            return InitialDraft(
                front: quote,
                back: linkMarkdown,
                sourceURL: urlString,
                sourceTitle: nonEmptyTitle
            )
        }

        // Text only
        if let text = nonEmptyText {
            return InitialDraft(
                front: text,
                back: "",
                sourceURL: nil,
                sourceTitle: nonEmptyTitle
            )
        }

        // URL only
        if let linkMarkdown, let urlString {
            return InitialDraft(
                front: nonEmptyTitle ?? url?.host ?? urlString,
                back: linkMarkdown,
                sourceURL: urlString,
                sourceTitle: nonEmptyTitle
            )
        }

        // Image only
        if hasImage {
            return InitialDraft(
                front: nonEmptyTitle ?? "Captured image",
                back: "",
                sourceURL: nil,
                sourceTitle: nonEmptyTitle
            )
        }

        return InitialDraft(front: "", back: "", sourceURL: nil, sourceTitle: nil)
    }

    /// Composes final `front` and `back` Markdown during ingestion, attaching uploaded
    /// `asset:<sha256>` images and preserving a source link if not already present.
    public static func composeCardMarkdown(
        front: String,
        back: String,
        sourceURL: String?,
        sourceTitle: String?,
        uploadedAssets: [(hash: String, altText: String?, placement: ShareAttachmentPlacement)]
    ) -> (front: String, back: String) {
        var resolvedFront = front.trimmingCharacters(in: .whitespacesAndNewlines)
        var resolvedBack = back.trimmingCharacters(in: .whitespacesAndNewlines)

        let frontImages = uploadedAssets
            .filter { $0.placement == .front }
            .map { "![\(escapeMarkdownLinkLabel($0.altText ?? ""))](asset:\($0.hash))" }
        let backImages = uploadedAssets
            .filter { $0.placement == .back }
            .map { "![\(escapeMarkdownLinkLabel($0.altText ?? ""))](asset:\($0.hash))" }

        if !frontImages.isEmpty {
            let block = frontImages.joined(separator: "\n")
            resolvedFront = resolvedFront.isEmpty ? block : "\(resolvedFront)\n\n\(block)"
        }
        if !backImages.isEmpty {
            let block = backImages.joined(separator: "\n")
            resolvedBack = resolvedBack.isEmpty ? block : "\(resolvedBack)\n\n\(block)"
        }

        if let sourceURL = sourceURL?.trimmingCharacters(in: .whitespacesAndNewlines),
           !sourceURL.isEmpty,
           !resolvedFront.contains(sourceURL),
           !resolvedBack.contains(sourceURL)
        {
            let label = sourceTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayLabel = (label?.isEmpty == false ? label! : sourceURL)
            let link = "Source: [\(escapeMarkdownLinkLabel(displayLabel))](\(sourceURL))"
            resolvedBack = resolvedBack.isEmpty ? link : "\(resolvedBack)\n\n\(link)"
        }

        if resolvedFront.isEmpty {
            resolvedFront = "Captured note"
        }

        return (resolvedFront, resolvedBack)
    }

    private static func escapeMarkdownLinkLabel(_ text: String) -> String {
        text
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
    }
}

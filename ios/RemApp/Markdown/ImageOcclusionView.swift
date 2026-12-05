import Observation
import PhotosUI
import SwiftUI
import UIKit

enum OcclusionMode: String, Codable, Equatable {
    case hideAll = "hide-all"
    case hideOne = "hide-one"
}

enum OcclusionShapeType: String, Codable, Equatable {
    case rect
    case ellipse
}

struct OcclusionMask: Codable, Equatable {
    var id: UInt32
    var type: OcclusionShapeType
    var x: Double
    var y: Double
    var w: Double
    var h: Double
    var label: String?

    enum CodingKeys: String, CodingKey {
        case id, type, x, y, w, h, label
    }

    init(
        id: UInt32,
        type: OcclusionShapeType = .rect,
        x: Double,
        y: Double,
        w: Double,
        h: Double,
        label: String? = nil
    ) {
        self.id = id
        self.type = type
        self.x = x
        self.y = y
        self.w = w
        self.h = h
        self.label = label
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UInt32.self, forKey: .id)
        let rawType = (try? c.decode(String.self, forKey: .type)) ?? "rect"
        self.type = OcclusionShapeType(rawValue: rawType) ?? .rect
        self.x = try c.decode(Double.self, forKey: .x)
        self.y = try c.decode(Double.self, forKey: .y)
        self.w = try c.decode(Double.self, forKey: .w)
        self.h = try c.decode(Double.self, forKey: .h)
        self.label = try c.decodeIfPresent(String.self, forKey: .label)
    }
}

struct OcclusionBlock: Codable, Equatable {
    var v: Int
    var image: String
    var mode: OcclusionMode
    var alt: String?
    var masks: [OcclusionMask]

    enum CodingKeys: String, CodingKey {
        case v, image, mode, alt, masks
    }

    init(
        v: Int = 1,
        image: String,
        mode: OcclusionMode = .hideAll,
        alt: String? = nil,
        masks: [OcclusionMask] = []
    ) {
        self.v = v
        self.image = image
        self.mode = mode
        self.alt = alt
        self.masks = masks
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.v = try c.decode(Int.self, forKey: .v)
        self.image = try c.decode(String.self, forKey: .image)
        let rawMode = (try? c.decode(String.self, forKey: .mode)) ?? "hide-all"
        self.mode = OcclusionMode(rawValue: rawMode) ?? .hideAll
        self.alt = try c.decodeIfPresent(String.self, forKey: .alt)
        self.masks = (try? c.decode([OcclusionMask].self, forKey: .masks)) ?? []
    }

    var assetHash: String? {
        guard image.hasPrefix("asset:") else { return nil }
        let hash = String(image.dropFirst("asset:".count))
        guard hash.count == 64,
              hash.utf8.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) })
        else { return nil }
        return hash
    }
}

struct OcclusionDocument: Equatable {
    var header: String
    var block: OcclusionBlock
    var footer: String
}

enum ImageOcclusionParser {
    static let fenceLang = "rem-occlusion"
    static let maxMasks = 200
    static let minExtent = 0.002

    private static func round4(_ value: Double) -> Double {
        (value * 10_000.0).rounded() / 10_000.0
    }

    private static func clamp(_ value: Double, min lo: Double, max hi: Double) -> Double {
        Swift.min(hi, Swift.max(lo, value))
    }

    static func sanitizeMask(_ mask: OcclusionMask) -> OcclusionMask? {
        guard mask.id >= 1 else { return nil }
        guard mask.x.isFinite, mask.y.isFinite, mask.w.isFinite, mask.h.isFinite else { return nil }
        guard mask.w >= minExtent, mask.h >= minExtent else { return nil }
        let x = clamp(mask.x, min: 0.0, max: 1.0 - minExtent)
        let y = clamp(mask.y, min: 0.0, max: 1.0 - minExtent)
        let w = clamp(mask.w, min: minExtent, max: Swift.max(minExtent, 1.0 - x))
        let h = clamp(mask.h, min: minExtent, max: Swift.max(minExtent, 1.0 - y))
        let trimmedLabel = mask.label?.trimmingCharacters(in: .whitespacesAndNewlines)
        return OcclusionMask(
            id: mask.id,
            type: mask.type,
            x: round4(x),
            y: round4(y),
            w: round4(w),
            h: round4(h),
            label: (trimmedLabel?.isEmpty == false) ? trimmedLabel : nil
        )
    }

    static func parseJson(_ raw: String) -> OcclusionBlock? {
        guard let data = raw.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        guard let versionNum = json["v"] as? NSNumber,
              !isJSONBool(versionNum),
              versionNum.intValue == 1,
              versionNum.doubleValue == 1.0,
              let rawImage = json["image"] as? String
        else { return nil }
        let image = rawImage.trimmingCharacters(in: .whitespacesAndNewlines)
        let mode: OcclusionMode = (json["mode"] as? String) == "hide-one" ? .hideOne : .hideAll
        let trimmedAlt = (json["alt"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let alt = (trimmedAlt?.isEmpty == false) ? trimmedAlt : nil

        var masks: [OcclusionMask] = []
        if let rawMasks = json["masks"] as? [Any] {
            for item in rawMasks {
                if masks.count >= maxMasks { break }
                guard let dict = item as? [String: Any],
                      let mask = parseMaskDictionary(dict)
                else { continue }
                masks.append(mask)
            }
        }

        let block = OcclusionBlock(v: 1, image: image, mode: mode, alt: alt, masks: masks)
        guard block.assetHash != nil else { return nil }
        return block
    }

    private static func isJSONBool(_ num: NSNumber) -> Bool {
        CFGetTypeID(num) == CFBooleanGetTypeID()
    }

    private static func parseMaskDictionary(_ dict: [String: Any]) -> OcclusionMask? {
        guard let idNum = dict["id"] as? NSNumber, !isJSONBool(idNum) else { return nil }
        let idDouble = idNum.doubleValue
        guard idDouble.isFinite,
              idDouble >= 1,
              idDouble <= Double(UInt32.max),
              idDouble.rounded() == idDouble
        else { return nil }
        guard let xNum = dict["x"] as? NSNumber, !isJSONBool(xNum),
              let yNum = dict["y"] as? NSNumber, !isJSONBool(yNum),
              let wNum = dict["w"] as? NSNumber, !isJSONBool(wNum),
              let hNum = dict["h"] as? NSNumber, !isJSONBool(hNum)
        else { return nil }

        let shapeType: OcclusionShapeType = (dict["type"] as? String) == "ellipse" ? .ellipse : .rect
        let label = dict["label"] as? String
        return sanitizeMask(OcclusionMask(
            id: UInt32(idDouble),
            type: shapeType,
            x: xNum.doubleValue,
            y: yNum.doubleValue,
            w: wNum.doubleValue,
            h: hNum.doubleValue,
            label: label
        ))
    }

    static func serializeBlock(_ block: OcclusionBlock) -> String {
        let trimmedAlt = block.alt?.trimmingCharacters(in: .whitespacesAndNewlines)
        let sanitized = OcclusionBlock(
            v: 1,
            image: block.image.trimmingCharacters(in: .whitespacesAndNewlines),
            mode: block.mode,
            alt: (trimmedAlt?.isEmpty == false) ? trimmedAlt : nil,
            masks: Array(block.masks.compactMap(sanitizeMask).prefix(maxMasks))
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let json = (try? encoder.encode(sanitized)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return "```\(fenceLang)\n\(json)\n```"
    }

    private struct Span {
        let startLine: Int
        let endLine: Int // exclusive
        let block: OcclusionBlock
    }

    static func parseFenceOpener(_ line: String) -> (Character, Int, String)? {
        var idx = line.startIndex
        var spaces = 0
        while idx < line.endIndex && spaces < 3 && line[idx] == " " {
            idx = line.index(after: idx)
            spaces += 1
        }
        guard idx < line.endIndex else { return nil }
        let ch = line[idx]
        guard ch == "`" || ch == "~" else { return nil }
        var count = 0
        var scan = idx
        while scan < line.endIndex && line[scan] == ch {
            scan = line.index(after: scan)
            count += 1
        }
        guard count >= 3 else { return nil }
        let rest = String(line[scan...]).trimmingCharacters(in: .whitespaces)
        if ch == "`" && rest.contains("`") { return nil }
        let info = rest.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        return (ch, count, info)
    }

    static func isFenceCloser(_ line: String, ch: Character, minLen: Int) -> Bool {
        var idx = line.startIndex
        var spaces = 0
        while idx < line.endIndex && spaces < 3 && line[idx] == " " {
            idx = line.index(after: idx)
            spaces += 1
        }
        var count = 0
        var scan = idx
        while scan < line.endIndex && line[scan] == ch {
            scan = line.index(after: scan)
            count += 1
        }
        guard count >= minLen else { return false }
        return line[scan...].trimmingCharacters(in: .whitespaces).isEmpty
    }

    private static func findSpans(in lines: [String]) -> [Span] {
        var spans: [Span] = []
        var i = 0
        while i < lines.count {
            if let (ch, len, info) = parseFenceOpener(lines[i]) {
                var j = i + 1
                var closedAt: Int? = nil
                while j < lines.count {
                    if isFenceCloser(lines[j], ch: ch, minLen: len) {
                        closedAt = j
                        break
                    }
                    j += 1
                }
                guard let closedAt else { break }
                if info.lowercased() == fenceLang {
                    let body = lines[(i + 1)..<closedAt].joined(separator: "\n")
                    if let block = parseJson(body) {
                        spans.append(Span(startLine: i, endLine: closedAt + 1, block: block))
                    }
                }
                i = closedAt + 1
                continue
            }
            i += 1
        }
        return spans
    }

    static func parseBlocks(_ markdown: String) -> [OcclusionBlock] {
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        return findSpans(in: normalized.components(separatedBy: "\n")).map(\.block)
    }

    static func hasOcclusion(_ markdown: String) -> Bool {
        !parseBlocks(markdown).isEmpty
    }

    static func extractIndices(_ markdown: String) -> [UInt32] {
        var set = Set<UInt32>()
        for block in parseBlocks(markdown) {
            for mask in block.masks {
                set.insert(mask.id)
            }
        }
        return set.sorted()
    }

    static func extractDocument(_ markdown: String) -> OcclusionDocument? {
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        guard let first = findSpans(in: lines).first else { return nil }
        let header = lines[0..<first.startLine]
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let footer = (first.endLine < lines.count ? lines[first.endLine..<lines.count] : [])
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return OcclusionDocument(header: header, block: first.block, footer: footer)
    }

    private static func sanitizeHeaderBeforeOcclusion(_ header: String) -> String {
        let normalized = header
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var openFence: (Character, Int)? = nil
        for line in normalized.components(separatedBy: "\n") {
            if let (ch, len) = openFence {
                if isFenceCloser(line, ch: ch, minLen: len) {
                    openFence = nil
                }
            } else if let (ch, len, _) = parseFenceOpener(line) {
                openFence = (ch, len)
            }
        }
        guard let (ch, len) = openFence else { return normalized }
        return "\(normalized.trimmingCharacters(in: .whitespacesAndNewlines))\n\(String(repeating: ch, count: len))"
    }

    static func composeDocument(
        header: String,
        block: OcclusionBlock,
        footer: String = "",
        syncAltFromHeader: Bool = false
    ) -> String {
        let sanitizedHeader = sanitizeHeaderBeforeOcclusion(header)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedFooter = footer.trimmingCharacters(in: .whitespacesAndNewlines)
        var updatedBlock = block
        let derivedAlt: String? = {
            guard !sanitizedHeader.isEmpty else { return nil }
            let firstLine = sanitizedHeader.components(separatedBy: "\n").first ?? ""
            let cleaned = firstLine.drop(while: { $0 == "#" || $0 == " " }).trimmingCharacters(in: .whitespaces)
            return cleaned.isEmpty ? nil : cleaned
        }()
        if syncAltFromHeader {
            updatedBlock.alt = derivedAlt
        } else if let derivedAlt {
            updatedBlock.alt = derivedAlt
        }
        var parts: [String] = []
        if !sanitizedHeader.isEmpty { parts.append(sanitizedHeader) }
        parts.append(serializeBlock(updatedBlock))
        if !trimmedFooter.isEmpty { parts.append(trimmedFooter) }
        return parts.joined(separator: "\n\n")
    }

    struct CardBadgeDescriptor: Equatable {
        let text: String
        let isEmphasized: Bool
    }

    static func stripMarkup(_ markdown: String) -> String {
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        let spans = findSpans(in: lines)
        guard !spans.isEmpty else { return markdown }

        var surroundingChunks: [String] = []
        var scanCursor = 0
        for span in spans {
            if span.startLine > scanCursor {
                surroundingChunks.append(contentsOf: lines[scanCursor..<span.startLine])
            }
            scanCursor = span.endLine
        }
        if scanCursor < lines.count {
            surroundingChunks.append(contentsOf: lines[scanCursor..<lines.count])
        }
        let surroundingText = surroundingChunks
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let hasSurroundingText = !surroundingText.isEmpty

        var out: [String] = []
        var cursor = 0
        for span in spans {
            if span.startLine > cursor {
                out.append(contentsOf: lines[cursor..<span.startLine])
            }
            let alt = span.block.alt?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let alt, !alt.isEmpty {
                if !hasSurroundingText || surroundingText.range(of: alt, options: .caseInsensitive) == nil {
                    out.append(alt)
                }
            } else if !hasSurroundingText {
                out.append(maskCountSummary(span.block.masks.count))
            }
            cursor = span.endLine
        }
        if cursor < lines.count {
            out.append(contentsOf: lines[cursor..<lines.count])
        }
        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func maskCountSummary(_ maskCount: Int) -> String {
        if maskCount == 1 {
            return "Image occlusion · 1 mask"
        } else if maskCount > 1 {
            return "Image occlusion · \(maskCount) masks"
        }
        return "Image occlusion"
    }

    /// Resolves a clean user-facing preview string for an image occlusion card:
    /// header text → footer text → alt text → back/remarks plain-text preview → mask-count fallback.
    static func cardPreviewText(front: String, back: String) -> String? {
        guard let doc = extractDocument(front) else { return nil }
        if !doc.header.isEmpty {
            let headerPlain = MarkdownBlockParser.plainTextPreview(doc.header)
            if !headerPlain.isEmpty { return headerPlain }
        }
        if !doc.footer.isEmpty {
            let footerPlain = MarkdownBlockParser.plainTextPreview(doc.footer)
            if !footerPlain.isEmpty { return footerPlain }
        }
        if let alt = doc.block.alt?.trimmingCharacters(in: .whitespacesAndNewlines), !alt.isEmpty {
            return alt
        }
        if !back.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let backPlain = MarkdownBlockParser.plainTextPreview(back)
            if !backPlain.isEmpty { return backPlain }
        }
        return maskCountSummary(doc.block.masks.count)
    }

    /// Resolves the compact cloze / image-occlusion badge for a card row.
    /// Shows `"IO <idx>"` only for multi-group native occlusion cards (or `clozeIndex > 1`),
    /// while single-card Anki IO Enhanced notes and single-group IO notes show a subtle `"IO"` badge.
    static func badgeDescriptor(for card: CardDto) -> CardBadgeDescriptor? {
        let blocks = parseBlocks(card.front)
        if !blocks.isEmpty {
            let distinctGroups = Set(blocks.flatMap { $0.masks.map(\.id) }).count
            if let clozeIdx = card.clozeIndex, clozeIdx > 0 {
                if clozeIdx > 1 || (card.siblingGroupId != nil && distinctGroups > 1) {
                    return CardBadgeDescriptor(text: "IO \(clozeIdx)", isEmphasized: true)
                }
            }
            return CardBadgeDescriptor(text: "IO", isEmphasized: false)
        }
        if let clozeIdx = card.clozeIndex, clozeIdx > 0 {
            return CardBadgeDescriptor(text: "c\(clozeIdx)", isEmphasized: true)
        }
        return nil
    }

    static func nextMaskId(in masks: [OcclusionMask]) -> UInt32 {
        (masks.map(\.id).max() ?? 0) + 1
    }

    /// Composite the occlusion masks onto a bounded-resolution `UIImage` for safe zoomable
    /// lightbox inspection without exposing unrevealed labels or allocating huge bitmaps.
    static func renderCompositeImage(
        base: UIImage,
        block: OcclusionBlock,
        activeIndex: UInt32?,
        revealed: Bool,
        peekAll: Bool
    ) -> UIImage {
        let rawSize = base.size
        guard rawSize.width > 0, rawSize.height > 0 else { return base }
        let maxDimension: CGFloat = 2048.0
        let rawPixelW = rawSize.width * base.scale
        let rawPixelH = rawSize.height * base.scale
        let longest = max(rawPixelW, rawPixelH)
        let downscale = longest > maxDimension ? (maxDimension / longest) : 1.0
        let targetSize = CGSize(
            width: max(1, (rawPixelW * downscale).rounded()),
            height: max(1, (rawPixelH * downscale).rounded())
        )

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = false
        let darkTraits = UITraitCollection(userInterfaceStyle: .dark)
        let accent = UIColor(RemColor.accent).resolvedColor(with: darkTraits)
        let muted = UIColor(RemColor.borderStrong).resolvedColor(with: darkTraits)

        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        return renderer.image { ctx in
            base.draw(in: CGRect(origin: .zero, size: targetSize))
            let cg = ctx.cgContext
            let strokeWidth = max(2.0, min(targetSize.width, targetSize.height) * 0.004)

            for mask in block.masks {
                let rect = CGRect(
                    x: mask.x * targetSize.width,
                    y: mask.y * targetSize.height,
                    width: mask.w * targetSize.width,
                    height: mask.h * targetSize.height
                )
                let path: UIBezierPath = mask.type == .ellipse
                    ? UIBezierPath(ovalIn: rect)
                    : UIBezierPath(roundedRect: rect, cornerRadius: min(rect.width, rect.height) * 0.08)

                if let activeIndex {
                    let isActive = mask.id == activeIndex
                    if isActive {
                        if revealed {
                            cg.setStrokeColor(accent.cgColor)
                            path.lineWidth = strokeWidth * 1.25
                            path.stroke()
                        } else {
                            cg.setFillColor(accent.cgColor)
                            path.fill()
                            cg.setStrokeColor(UIColor.white.cgColor)
                            path.lineWidth = strokeWidth
                            path.stroke()
                            let fontSize = max(12, min(rect.width, rect.height) * 0.5)
                            let qAttrs: [NSAttributedString.Key: Any] = [
                                .font: UIFont.systemFont(ofSize: fontSize, weight: .bold),
                                .foregroundColor: UIColor.white,
                            ]
                            let qText = NSAttributedString(string: "?", attributes: qAttrs)
                            let qSize = qText.size()
                            let qOrigin = CGPoint(
                                x: rect.midX - qSize.width / 2,
                                y: rect.midY - qSize.height / 2
                            )
                            qText.draw(at: qOrigin)
                        }
                    } else if block.mode == .hideAll {
                        if revealed && peekAll {
                            cg.setStrokeColor(muted.withAlphaComponent(0.75).cgColor)
                            path.lineWidth = strokeWidth
                            let dashOn = strokeWidth * 3.0
                            let dashOff = strokeWidth * 2.0
                            path.setLineDash([dashOn, dashOff], count: 2, phase: 0)
                            path.stroke()
                        } else {
                            cg.setFillColor(muted.cgColor)
                            path.fill()
                            cg.setStrokeColor(UIColor.white.cgColor)
                            path.lineWidth = strokeWidth * 0.8
                            path.stroke()
                        }
                    }
                } else {
                    cg.setFillColor(accent.withAlphaComponent(0.32).cgColor)
                    path.fill()
                    cg.setStrokeColor(accent.cgColor)
                    path.lineWidth = strokeWidth
                    path.stroke()
                }
            }
        }
    }
}

/// Compact rounded diagram thumbnail for image occlusion cards in deck card lists.
struct OcclusionRowThumbnail: View {
    let block: OcclusionBlock
    let store: RemStore?
    var size: CGFloat = 46

    @State private var loaded: CachedAssetImage?

    init(block: OcclusionBlock, store: RemStore?, size: CGFloat = 46) {
        self.block = block
        self.store = store
        self.size = size
        if let hash = block.assetHash, let cached = AssetImageCache.shared.cached(for: hash) {
            _loaded = State(initialValue: cached)
        }
    }

    var body: some View {
        Group {
            if let loaded {
                Image(uiImage: loaded.image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipped()
            } else {
                ZStack {
                    RemColor.bgInset
                    Image(systemName: "photo")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(RemColor.faint)
                }
                .frame(width: size, height: size)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(RemColor.border, lineWidth: 1)
        )
        .accessibilityHidden(true)
        .task(id: block.image) {
            guard let hash = block.assetHash else {
                loaded = nil
                return
            }
            if let cached = AssetImageCache.shared.cached(for: hash) {
                loaded = cached
                return
            }
            guard let store else {
                loaded = nil
                return
            }
            loaded = await AssetImageCache.shared.load(hash: hash, store: store)
        }
    }
}

/// Native SwiftUI Image Occlusion review/preview renderer backed by offline `asset:<hash>` storage.
struct AssetOcclusionImageView: View {
    let block: OcclusionBlock
    let store: RemStore
    let activeIndex: UInt32?
    let revealed: Bool
    var onTapAssetImage: ((CachedAssetImage) -> Void)?

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.remViewportHeight) private var viewportHeight
    @State private var loaded: CachedAssetImage?
    @State private var didAttemptLoad: Bool = false
    @State private var peekAll: Bool = false

    private var adaptiveMaxHeight: CGFloat {
        let baseMax: CGFloat = horizontalSizeClass == .regular ? 460 : 340
        if let viewportHeight, viewportHeight > 0 {
            return min(baseMax, max(240, floor(viewportHeight * 0.50)))
        }
        if let windowHeight = Self.currentWindowHeight(), windowHeight > 0 {
            let estimatedCanvas = max(240, windowHeight - 140)
            return min(baseMax, max(240, floor(estimatedCanvas * 0.50)))
        }
        return baseMax
    }

    private static func currentWindowHeight() -> CGFloat? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        if let window = activeScene?.windows.first(where: { $0.isKeyWindow }) ?? activeScene?.windows.first {
            return window.bounds.height
        }
        return activeScene?.screen.bounds.height
    }

    private var hasInactiveMasks: Bool {
        guard let activeIndex else { return false }
        return block.masks.contains { $0.id != activeIndex }
    }

    private var showPeekToggle: Bool {
        activeIndex != nil && revealed && block.mode == .hideAll && hasInactiveMasks
    }

    var body: some View {
        Group {
            if let loaded {
                let aspect = loaded.image.size.height > 0
                    ? loaded.image.size.width / loaded.image.size.height
                    : 1.0
                let diagramContent = ZStack(alignment: .bottomTrailing) {
                    Image(uiImage: loaded.image)
                        .resizable()
                        .aspectRatio(aspect, contentMode: .fit)
                        .overlay {
                            GeometryReader { geo in
                                maskOverlay(in: geo.size)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(RemColor.border, lineWidth: 1)
                        )

                    if onTapAssetImage != nil {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.white)
                            .padding(6)
                            .background(Color.black.opacity(0.55))
                            .clipShape(Circle())
                            .padding(8)
                    }
                }
                .frame(maxHeight: adaptiveMaxHeight)
                .frame(maxWidth: .infinity)

                VStack(alignment: .leading, spacing: 8) {
                    if let onTapAssetImage {
                        Button {
                            let composite = ImageOcclusionParser.renderCompositeImage(
                                base: loaded.image,
                                block: block,
                                activeIndex: activeIndex,
                                revealed: revealed,
                                peekAll: peekAll
                            )
                            onTapAssetImage(CachedAssetImage(
                                hash: "\(loaded.hash)-\(activeIndex ?? 0)-\(revealed)-\(peekAll)",
                                mime: loaded.mime,
                                byteCount: loaded.byteCount,
                                image: composite
                            ))
                        } label: {
                            diagramContent
                        }
                        .buttonStyle(.plain)
                        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .hoverEffect(.highlight)
                        .accessibilityLabel(block.alt ?? "Image occlusion diagram. Tap to zoom")
                    } else {
                        diagramContent
                            .accessibilityLabel(block.alt ?? "Image occlusion diagram")
                    }

                    if showPeekToggle {
                        Button {
                            withAnimation(.easeOut(duration: 0.16)) {
                                peekAll.toggle()
                            }
                        } label: {
                            Label(
                                peekAll ? "Hide other masks" : "Show all masks",
                                systemImage: peekAll ? "eye.slash" : "eye"
                            )
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(RemColor.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(RemColor.accentTint)
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .contentShape(Capsule())
                        .hoverEffect(.highlight)
                    }
                }
            } else if didAttemptLoad {
                HStack(spacing: 8) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .foregroundStyle(RemColor.muted)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(block.alt ?? "Diagram not downloaded yet")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(RemColor.text)
                        Text("\(block.image.prefix(18))… · sync online to cache offline")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(RemColor.muted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(RemColor.bgInset)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(RemColor.border, lineWidth: 1)
                )
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 96)
                    .background(RemColor.bgInset)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .task(id: block.image) {
            self.loaded = nil
            self.didAttemptLoad = false
            self.peekAll = false
            if let hash = block.assetHash {
                self.loaded = await AssetImageCache.shared.load(hash: hash, store: store)
            }
            self.didAttemptLoad = true
        }
        .onChange(of: activeIndex) { _, _ in peekAll = false }
        .onChange(of: revealed) { _, _ in peekAll = false }
    }

    @ViewBuilder
    private func maskOverlay(in size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(block.masks.enumerated()), id: \.offset) { _, mask in
                renderMask(mask, in: size)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    @ViewBuilder
    private func renderMask(_ mask: OcclusionMask, in size: CGSize) -> some View {
        let w = CGFloat(mask.w) * size.width
        let h = CGFloat(mask.h) * size.height
        let cx = (CGFloat(mask.x) + CGFloat(mask.w) / 2.0) * size.width
        let cy = (CGFloat(mask.y) + CGFloat(mask.h) / 2.0) * size.height
        let radius = min(w, h) * 0.08

        if let activeIndex {
            let isActive = mask.id == activeIndex
            if isActive {
                maskShape(type: mask.type, cornerRadius: radius)
                    .fill(revealed ? Color.clear : RemColor.accent)
                    .overlay {
                        maskShape(type: mask.type, cornerRadius: radius)
                            .stroke(revealed ? RemColor.accent : Color.white, lineWidth: revealed ? 2.2 : 1.5)
                    }
                    .overlay {
                        if !revealed && min(w, h) >= 16 {
                            Text("?")
                                .font(.system(size: min(14, min(w, h) * 0.55), weight: .bold))
                                .foregroundStyle(Color.white)
                        }
                    }
                    .frame(width: w, height: h)
                    .position(x: cx, y: cy)
            } else if block.mode == .hideAll {
                maskShape(type: mask.type, cornerRadius: radius)
                    .fill(revealed && peekAll ? Color.clear : RemColor.borderStrong)
                    .overlay {
                        if revealed && peekAll {
                            maskShape(type: mask.type, cornerRadius: radius)
                                .stroke(RemColor.muted.opacity(0.75), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                        } else {
                            maskShape(type: mask.type, cornerRadius: radius)
                                .stroke(Color.white.opacity(0.85), lineWidth: 1.2)
                        }
                    }
                    .frame(width: w, height: h)
                    .position(x: cx, y: cy)
            }
        } else {
            let cornerOriginX = CGFloat(mask.x) * size.width
            let cornerOriginY = CGFloat(mask.y) * size.height
            let badgePos = OcclusionCornerMaskBadge.position(
                maskOrigin: CGPoint(x: cornerOriginX, y: cornerOriginY),
                maskSize: CGSize(width: w, height: h),
                canvasSize: size
            )
            ZStack(alignment: .topLeading) {
                maskShape(type: mask.type, cornerRadius: radius)
                    .fill(RemColor.accent.opacity(0.32))
                    .overlay {
                        maskShape(type: mask.type, cornerRadius: radius)
                            .stroke(RemColor.accent, lineWidth: 1.8)
                    }
                    .frame(width: w, height: h)
                    .position(x: cx, y: cy)

                OcclusionCornerMaskBadge(id: mask.id, isSelected: false)
                    .position(x: badgePos.x, y: badgePos.y)
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        }
    }

    private func maskShape(type: OcclusionShapeType, cornerRadius: CGFloat) -> AnyShape {
        switch type {
        case .rect:
            return AnyShape(RoundedRectangle(cornerRadius: min(cornerRadius, 6), style: .continuous))
        case .ellipse:
            return AnyShape(Ellipse())
        }
    }
}

/// Crisp top-left circular mask ID badge so labels underneath translucent masks remain legible.
struct OcclusionCornerMaskBadge: View {
    let id: UInt32
    var isSelected: Bool = false

    static let diameter: CGFloat = 18

    static func position(
        maskOrigin: CGPoint,
        maskSize: CGSize,
        canvasSize: CGSize,
        avoidTopLeftHandle: Bool = false
    ) -> CGPoint {
        let half = diameter / 2.0
        let rawX: CGFloat
        let rawY: CGFloat
        if min(maskSize.width, maskSize.height) < 22 {
            // Very small mask: center the badge (or nudge slightly above when handles are visible).
            rawX = maskOrigin.x + maskSize.width / 2.0
            rawY = avoidTopLeftHandle
                ? maskOrigin.y - half - 4
                : maskOrigin.y + maskSize.height / 2.0
        } else if avoidTopLeftHandle {
            // Shift cleanly clear of the top-left circular resize handle at (maskOrigin.x, maskOrigin.y).
            rawX = maskOrigin.x + (maskSize.width >= 44 ? 17 : maskSize.width / 2.0)
            rawY = maskOrigin.y - half - 3
        } else {
            // Tuck neatly onto the top-left corner while keeping the mask's interior label clear.
            rawX = maskOrigin.x + 2
            rawY = maskOrigin.y + 2
        }
        let maxX = max(half, canvasSize.width - half)
        let maxY = max(half, canvasSize.height - half)
        return CGPoint(
            x: min(maxX, max(half, rawX)),
            y: min(maxY, max(half, rawY))
        )
    }

    var body: some View {
        Text("\(id)")
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .foregroundStyle(isSelected ? RemColor.bg : Color.white)
            .minimumScaleFactor(0.7)
            .lineLimit(1)
            .frame(width: Self.diameter, height: Self.diameter)
            .background(isSelected ? RemColor.text : RemColor.accent)
            .clipShape(Circle())
            .overlay(
                Circle()
                    .strokeBorder(RemColor.bg, lineWidth: 1.5)
            )
            .shadow(color: Color.black.opacity(0.24), radius: 2, y: 1)
            .allowsHitTesting(false)
    }
}

/// Eight-point resize handle positions for a selected occlusion mask.
enum OcclusionResizeHandle: String, CaseIterable, Equatable {
    case topLeft
    case top
    case topRight
    case left
    case right
    case bottomLeft
    case bottom
    case bottomRight

    var adjustsLeft: Bool {
        self == .topLeft || self == .left || self == .bottomLeft
    }

    var adjustsRight: Bool {
        self == .topRight || self == .right || self == .bottomRight
    }

    var adjustsTop: Bool {
        self == .topLeft || self == .top || self == .topRight
    }

    var adjustsBottom: Bool {
        self == .bottomLeft || self == .bottom || self == .bottomRight
    }

    func anchorPoint(for mask: OcclusionMask, in size: CGSize) -> CGPoint {
        let nx: Double
        if adjustsLeft {
            nx = mask.x
        } else if adjustsRight {
            nx = mask.x + mask.w
        } else {
            nx = mask.x + mask.w / 2.0
        }

        let ny: Double
        if adjustsTop {
            ny = mask.y
        } else if adjustsBottom {
            ny = mask.y + mask.h
        } else {
            ny = mask.y + mask.h / 2.0
        }

        return CGPoint(x: CGFloat(nx) * size.width, y: CGFloat(ny) * size.height)
    }
}

/// Pure, unit-testable state controller for interactive Image Occlusion mask editing.
@MainActor
@Observable
final class ImageOcclusionEditorState {
    static let maxHistory = 40
    static let minDrawExtent: Double = 0.02
    static let minResizeExtent: Double = 0.025

    var block: OcclusionBlock
    var shape: OcclusionShapeType
    /// Array indices into `block.masks` (masks in a shared card group share the same `OcclusionMask.id`).
    var selectedIndices: Set<Int> = []
    private(set) var initialBlock: OcclusionBlock
    private(set) var undoStack: [OcclusionBlock] = []
    private(set) var redoStack: [OcclusionBlock] = []

    init(block: OcclusionBlock, shape: OcclusionShapeType = .rect) {
        self.block = block
        self.initialBlock = block
        self.shape = shape
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var canGroup: Bool {
        let valid = selectedIndices.filter { $0 >= 0 && $0 < block.masks.count }
        guard valid.count >= 2 else { return false }
        return Set(valid.map { block.masks[$0].id }).count > 1
    }
    var canDelete: Bool { !selectedIndices.isEmpty }
    var maskCount: Int { block.masks.count }
    var cardCount: Int { Set(block.masks.map(\.id)).count }
    var hasUnsavedChanges: Bool { block != initialBlock }

    var singleSelectedIndex: Int? {
        guard selectedIndices.count == 1, let idx = selectedIndices.first,
              idx >= 0, idx < block.masks.count else { return nil }
        return idx
    }

    var canUngroup: Bool {
        guard !selectedIndices.isEmpty else { return false }
        var idCounts: [UInt32: Int] = [:]
        for mask in block.masks {
            idCounts[mask.id, default: 0] += 1
        }
        return selectedIndices.contains { idx in
            guard idx >= 0, idx < block.masks.count else { return false }
            return (idCounts[block.masks[idx].id] ?? 0) > 1
        }
    }

    var compactSummaryText: String {
        if maskCount == 0 {
            return "0 masks"
        }
        let maskWord = maskCount == 1 ? "mask" : "masks"
        let cardWord = cardCount == 1 ? "card" : "cards"
        return "\(maskCount) \(maskWord) · \(cardCount) \(cardWord)"
    }

    var statusSummaryText: String {
        maskCount == 0
            ? "Drag on the image to draw masks. Tap a mask to select."
            : "\(compactSummaryText) · Tap masks to select or group"
    }

    func reset(to block: OcclusionBlock, shape: OcclusionShapeType? = nil) {
        self.block = block
        self.initialBlock = block
        if let shape {
            self.shape = shape
        }
        self.selectedIndices = []
        self.undoStack = []
        self.redoStack = []
    }

    @discardableResult
    func addMask(normalizedRect rect: CGRect, type: OcclusionShapeType? = nil) -> Bool {
        guard rect.width >= Self.minDrawExtent,
              rect.height >= Self.minDrawExtent,
              block.masks.count < ImageOcclusionParser.maxMasks
        else { return false }
        let candidate = OcclusionMask(
            id: ImageOcclusionParser.nextMaskId(in: block.masks),
            type: type ?? shape,
            x: Double(rect.origin.x),
            y: Double(rect.origin.y),
            w: Double(rect.width),
            h: Double(rect.height)
        )
        guard let sanitized = ImageOcclusionParser.sanitizeMask(candidate) else { return false }
        pushUndo(block)
        block.masks.append(sanitized)
        selectedIndices = [block.masks.count - 1]
        return true
    }

    func setMode(_ mode: OcclusionMode) {
        guard block.mode != mode else { return }
        pushUndo(block)
        block.mode = mode
    }

    func toggleMode() {
        setMode(block.mode == .hideAll ? .hideOne : .hideAll)
    }

    func toggleSelection(at index: Int) {
        guard index >= 0, index < block.masks.count else { return }
        if selectedIndices.contains(index) {
            selectedIndices.remove(index)
        } else {
            selectedIndices.insert(index)
        }
    }

    func clearSelection() {
        selectedIndices.removeAll()
    }

    func groupSelected() {
        let valid = selectedIndices.filter { $0 >= 0 && $0 < block.masks.count }
        guard valid.count >= 2 else { return }
        let targetId = valid.map { block.masks[$0].id }.min() ?? 1
        let alreadyGrouped = valid.allSatisfy { block.masks[$0].id == targetId }
        guard !alreadyGrouped else { return }
        pushUndo(block)
        for idx in valid {
            block.masks[idx].id = targetId
        }
    }

    func ungroupSelected() {
        let valid = selectedIndices.filter { $0 >= 0 && $0 < block.masks.count }.sorted()
        guard !valid.isEmpty else { return }
        var nextMasks = block.masks
        var nextId = ImageOcclusionParser.nextMaskId(in: nextMasks)
        var changed = false
        for idx in valid {
            let target = nextMasks[idx]
            let peerCount = nextMasks.filter { $0.id == target.id }.count
            if peerCount > 1 {
                nextMasks[idx].id = nextId
                nextId += 1
                changed = true
            }
        }
        guard changed else { return }
        pushUndo(block)
        block.masks = nextMasks
    }

    func deleteSelected() {
        let valid = selectedIndices.filter { $0 >= 0 && $0 < block.masks.count }
        guard !valid.isEmpty else { return }
        pushUndo(block)
        block.masks = block.masks.enumerated()
            .filter { !valid.contains($0.offset) }
            .map(\.element)
        selectedIndices.removeAll()
    }

    func beginInteractiveTransform() -> OcclusionBlock {
        block
    }

    func commitInteractiveTransform(snapshot: OcclusionBlock) {
        guard block != snapshot else { return }
        pushUndo(snapshot)
    }

    func cancelInteractiveTransform(snapshot: OcclusionBlock) {
        block = snapshot
        pruneSelection()
    }

    func moveMask(
        at index: Int,
        from origin: CGRect,
        normalizedDelta delta: CGSize
    ) {
        guard index >= 0, index < block.masks.count else { return }
        var updated = block.masks[index]
        let clampedX = min(max(0.0, Double(origin.origin.x + delta.width)), max(0.0, 1.0 - Double(origin.width)))
        let clampedY = min(max(0.0, Double(origin.origin.y + delta.height)), max(0.0, 1.0 - Double(origin.height)))
        updated.x = clampedX
        updated.y = clampedY
        if let sanitized = ImageOcclusionParser.sanitizeMask(updated) {
            block.masks[index] = sanitized
        }
    }

    func moveMask(
        at index: Int,
        normalizedDelta delta: CGSize,
        recordUndo: Bool = true
    ) {
        guard index >= 0, index < block.masks.count else { return }
        let snapshot = block
        let mask = block.masks[index]
        let origin = CGRect(x: mask.x, y: mask.y, width: mask.w, height: mask.h)
        moveMask(at: index, from: origin, normalizedDelta: delta)
        if recordUndo {
            commitInteractiveTransform(snapshot: snapshot)
        }
    }

    func resizeMask(
        at index: Int,
        from origin: CGRect,
        handle: OcclusionResizeHandle,
        normalizedDelta delta: CGSize
    ) {
        guard index >= 0, index < block.masks.count else { return }
        var left = Double(origin.minX)
        var right = Double(origin.maxX)
        var top = Double(origin.minY)
        var bottom = Double(origin.maxY)
        let dx = Double(delta.width)
        let dy = Double(delta.height)

        if handle.adjustsLeft {
            left = min(max(0.0, left + dx), max(0.0, right - Self.minResizeExtent))
        }
        if handle.adjustsRight {
            right = max(min(1.0, right + dx), min(1.0, left + Self.minResizeExtent))
        }
        if handle.adjustsTop {
            top = min(max(0.0, top + dy), max(0.0, bottom - Self.minResizeExtent))
        }
        if handle.adjustsBottom {
            bottom = max(min(1.0, bottom + dy), min(1.0, top + Self.minResizeExtent))
        }

        let width = right - left
        let height = bottom - top
        guard width >= Self.minResizeExtent - 0.0001, height >= Self.minResizeExtent - 0.0001 else { return }

        var updated = block.masks[index]
        updated.x = left
        updated.y = top
        updated.w = width
        updated.h = height
        if let sanitized = ImageOcclusionParser.sanitizeMask(updated) {
            block.masks[index] = sanitized
        }
    }

    func resizeMask(
        at index: Int,
        handle: OcclusionResizeHandle,
        normalizedDelta delta: CGSize,
        recordUndo: Bool = true
    ) {
        guard index >= 0, index < block.masks.count else { return }
        let snapshot = block
        let mask = block.masks[index]
        let origin = CGRect(x: mask.x, y: mask.y, width: mask.w, height: mask.h)
        resizeMask(at: index, from: origin, handle: handle, normalizedDelta: delta)
        if recordUndo {
            commitInteractiveTransform(snapshot: snapshot)
        }
    }

    func replaceImage(hash: String, alt: String? = nil) {
        let nextImage = "asset:\(hash)"
        guard block.image != nextImage || (alt != nil && block.alt != alt) else { return }
        pushUndo(block)
        block.image = nextImage
        if let alt {
            block.alt = alt
        }
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(block)
        if redoStack.count > Self.maxHistory {
            redoStack.removeFirst()
        }
        block = previous
        selectedIndices.removeAll()
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(block)
        if undoStack.count > Self.maxHistory {
            undoStack.removeFirst()
        }
        block = next
        selectedIndices.removeAll()
    }

    private func pushUndo(_ snapshot: OcclusionBlock) {
        undoStack.append(snapshot)
        if undoStack.count > Self.maxHistory {
            undoStack.removeFirst()
        }
        redoStack.removeAll()
    }

    private func pruneSelection() {
        selectedIndices = selectedIndices.filter { $0 >= 0 && $0 < block.masks.count }
    }
}

/// Chrome-free interactive Image Occlusion canvas designed to be embedded directly inside
/// `QuickCaptureSheet` (sharing the single unified top nav + bottom glass capsule).
struct ImageOcclusionInlineCanvasView: View {
    @Bindable var state: ImageOcclusionEditorState
    let store: RemStore
    var horizontalPadding: CGFloat = 16
    var verticalPadding: CGFloat = 8
    var onSelectionChanged: ((Int) -> Void)? = nil

    private enum DragInteraction {
        case idle
        case drawing(start: CGPoint)
        case moving(index: Int, origin: CGRect, snapshot: OcclusionBlock)
        case resizing(index: Int, handle: OcclusionResizeHandle, origin: CGRect, snapshot: OcclusionBlock)
    }

    private static let handleVisualDiameter: CGFloat = 8.5
    private static let handleHitRadius: CGFloat = 22
    private static let drawDragThreshold: CGFloat = 8
    private static let transformDragThreshold: CGFloat = 5

    @State private var loaded: CachedAssetImage?
    @State private var didAttemptLoad: Bool = false
    @State private var draftRect: CGRect? = nil
    @State private var dragInteraction: DragInteraction = .idle

    var body: some View {
        GeometryReader { container in
            Group {
                if let loaded {
                    let fitted = ImageOcclusionEditorSheet.aspectFitSize(
                        imageSize: loaded.image.size,
                        containerSize: CGSize(
                            width: max(1, container.size.width - horizontalPadding * 2),
                            height: max(1, container.size.height - verticalPadding * 2)
                        )
                    )
                    Image(uiImage: loaded.image)
                        .resizable()
                        .frame(width: fitted.width, height: fitted.height)
                        .overlay {
                            GeometryReader { geo in
                                interactiveOverlay(in: geo.size)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(RemColor.border, lineWidth: 1)
                        )
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(canvasAccessibilityLabel)
                        .accessibilityHint("Drag to draw a mask, tap a mask to select, or drag corner handles to resize.")
                } else if didAttemptLoad {
                    VStack(spacing: 8) {
                        Image(systemName: "photo.badge.exclamationmark")
                            .font(.title3)
                            .foregroundStyle(RemColor.muted)
                        Text("Diagram image unavailable")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(RemColor.text)
                        Text("Replace the photo from the toolbar menu to continue editing.")
                            .font(.caption)
                            .foregroundStyle(RemColor.muted)
                            .multilineTextAlignment(.center)
                    }
                    .padding(24)
                    .frame(maxWidth: 300)
                    .background(RemColor.bgInset)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(RemColor.border, lineWidth: 1)
                    )
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 160)
                }
            }
            .frame(width: container.size.width, height: container.size.height, alignment: .center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: state.block.image) {
            self.loaded = nil
            self.didAttemptLoad = false
            self.draftRect = nil
            self.dragInteraction = .idle
            if let hash = state.block.assetHash {
                self.loaded = await AssetImageCache.shared.load(hash: hash, store: store)
            }
            self.didAttemptLoad = true
        }
        .onChange(of: state.selectedIndices.count) { _, nextCount in
            onSelectionChanged?(nextCount)
        }
    }

    private var canvasAccessibilityLabel: String {
        if state.selectedIndices.isEmpty {
            return "Image occlusion canvas, \(state.compactSummaryText)"
        }
        return "Image occlusion canvas, \(state.compactSummaryText), \(state.selectedIndices.count) selected"
    }

    @ViewBuilder
    private func interactiveOverlay(in size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(state.block.masks.enumerated()), id: \.offset) { idx, mask in
                let isSelected = state.selectedIndices.contains(idx)
                let w = CGFloat(mask.w) * size.width
                let h = CGFloat(mask.h) * size.height
                let ox = CGFloat(mask.x) * size.width
                let oy = CGFloat(mask.y) * size.height
                let cx = ox + w / 2.0
                let cy = oy + h / 2.0
                let shape: AnyShape = mask.type == .ellipse
                    ? AnyShape(Ellipse())
                    : AnyShape(RoundedRectangle(cornerRadius: min(min(w, h) * 0.08, 6), style: .continuous))
                let badgePos = OcclusionCornerMaskBadge.position(
                    maskOrigin: CGPoint(x: ox, y: oy),
                    maskSize: CGSize(width: w, height: h),
                    canvasSize: size,
                    avoidTopLeftHandle: state.singleSelectedIndex == idx
                )

                shape
                    .fill(RemColor.accent.opacity(isSelected ? 0.48 : 0.34))
                    .overlay {
                        shape.stroke(isSelected ? RemColor.text : RemColor.accent, lineWidth: isSelected ? 2.2 : 1.7)
                    }
                    .frame(width: w, height: h)
                    .position(x: cx, y: cy)
                    .allowsHitTesting(false)

                OcclusionCornerMaskBadge(id: mask.id, isSelected: isSelected)
                    .position(x: badgePos.x, y: badgePos.y)
            }

            if let selectedIdx = state.singleSelectedIndex {
                let mask = state.block.masks[selectedIdx]
                ForEach(OcclusionResizeHandle.allCases, id: \.rawValue) { handle in
                    let pt = handle.anchorPoint(for: mask, in: size)
                    Circle()
                        .fill(Color.white)
                        .frame(width: Self.handleVisualDiameter, height: Self.handleVisualDiameter)
                        .overlay(
                            Circle()
                                .strokeBorder(RemColor.accent, lineWidth: 1.7)
                        )
                        .shadow(color: Color.black.opacity(0.22), radius: 2, y: 1)
                        .position(x: pt.x, y: pt.y)
                        .allowsHitTesting(false)
                }
            }

            if let rect = draftRect {
                let w = rect.width * size.width
                let h = rect.height * size.height
                let cx = (rect.origin.x + rect.width / 2.0) * size.width
                let cy = (rect.origin.y + rect.height / 2.0) * size.height
                let shape: AnyShape = state.shape == .ellipse
                    ? AnyShape(Ellipse())
                    : AnyShape(RoundedRectangle(cornerRadius: min(min(w, h) * 0.08, 6), style: .continuous))
                shape
                    .fill(RemColor.accent.opacity(0.22))
                    .overlay {
                        shape.stroke(RemColor.accent, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                    }
                    .frame(width: w, height: h)
                    .position(x: cx, y: cy)
                    .allowsHitTesting(false)
            }

            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { value in
                            handleDragChanged(value, in: size)
                        }
                        .onEnded { value in
                            handleDragEnded(value, in: size)
                        }
                )
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    private func handleDragChanged(_ value: DragGesture.Value, in size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let dist = hypot(value.translation.width, value.translation.height)

        if case .idle = dragInteraction {
            // 1. Prioritize 8-point resize handles on a single selected mask.
            if dist >= Self.transformDragThreshold,
               let selectedIdx = state.singleSelectedIndex,
               let handle = hitTestResizeHandle(at: value.startLocation, maskIndex: selectedIdx, in: size)
            {
                let m = state.block.masks[selectedIdx]
                let origin = CGRect(x: m.x, y: m.y, width: m.w, height: m.h)
                let snapshot = state.beginInteractiveTransform()
                dragInteraction = .resizing(index: selectedIdx, handle: handle, origin: origin, snapshot: snapshot)
            } else if dist >= Self.transformDragThreshold,
                      let moveIdx = hitTestSelectedMask(at: value.startLocation, in: size)
            {
                // 2. Dragging inside an already-selected mask repositions it.
                let m = state.block.masks[moveIdx]
                let origin = CGRect(x: m.x, y: m.y, width: m.w, height: m.h)
                let snapshot = state.beginInteractiveTransform()
                dragInteraction = .moving(index: moveIdx, origin: origin, snapshot: snapshot)
            } else if dist >= Self.drawDragThreshold {
                // 3. Otherwise start drawing a new mask.
                dragInteraction = .drawing(start: value.startLocation)
            } else {
                return
            }
        }

        switch dragInteraction {
        case .idle:
            return

        case .drawing(let start):
            let x1 = max(0, min(size.width, start.x))
            let y1 = max(0, min(size.height, start.y))
            let x2 = max(0, min(size.width, value.location.x))
            let y2 = max(0, min(size.height, value.location.y))
            draftRect = CGRect(
                x: min(x1, x2) / size.width,
                y: min(y1, y2) / size.height,
                width: abs(x2 - x1) / size.width,
                height: abs(y2 - y1) / size.height
            )

        case .moving(let index, let origin, _):
            let delta = CGSize(
                width: value.translation.width / size.width,
                height: value.translation.height / size.height
            )
            state.moveMask(at: index, from: origin, normalizedDelta: delta)

        case .resizing(let index, let handle, let origin, _):
            let delta = CGSize(
                width: value.translation.width / size.width,
                height: value.translation.height / size.height
            )
            state.resizeMask(at: index, from: origin, handle: handle, normalizedDelta: delta)
        }
    }

    private func handleDragEnded(_ value: DragGesture.Value, in size: CGSize) {
        let active = dragInteraction
        dragInteraction = .idle

        switch active {
        case .idle:
            draftRect = nil
            handleCanvasTap(at: value.location, in: size)

        case .drawing:
            let finalRect = draftRect
            draftRect = nil
            if let finalRect {
                _ = state.addMask(normalizedRect: finalRect)
            }

        case .moving(_, _, let snapshot), .resizing(_, _, _, let snapshot):
            draftRect = nil
            state.commitInteractiveTransform(snapshot: snapshot)
        }
    }

    private func hitTestResizeHandle(
        at point: CGPoint,
        maskIndex: Int,
        in size: CGSize
    ) -> OcclusionResizeHandle? {
        guard maskIndex >= 0, maskIndex < state.block.masks.count else { return nil }
        let mask = state.block.masks[maskIndex]
        var bestHandle: OcclusionResizeHandle?
        var bestDistance = Self.handleHitRadius
        for handle in OcclusionResizeHandle.allCases {
            let anchor = handle.anchorPoint(for: mask, in: size)
            let d = hypot(point.x - anchor.x, point.y - anchor.y)
            if d <= bestDistance {
                bestDistance = d
                bestHandle = handle
            }
        }
        return bestHandle
    }

    private func hitTestSelectedMask(at point: CGPoint, in size: CGSize) -> Int? {
        guard size.width > 0, size.height > 0, !state.selectedIndices.isEmpty else { return nil }
        let nx = Double(point.x / size.width)
        let ny = Double(point.y / size.height)
        for idx in state.block.masks.indices.reversed() where state.selectedIndices.contains(idx) {
            let m = state.block.masks[idx]
            if nx >= m.x && nx <= m.x + m.w && ny >= m.y && ny <= m.y + m.h {
                return idx
            }
        }
        return nil
    }

    private func handleCanvasTap(at point: CGPoint, in size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let nx = Double(point.x / size.width)
        let ny = Double(point.y / size.height)
        for idx in state.block.masks.indices.reversed() {
            let m = state.block.masks[idx]
            if nx >= m.x && nx <= m.x + m.w && ny >= m.y && ny <= m.y + m.h {
                state.toggleSelection(at: idx)
                return
            }
        }
        state.clearSelection()
    }
}

/// Legacy modal wrapper retained for backward compatibility and `aspectFitSize` test contract.
/// Primary editing in `QuickCaptureSheet` uses `ImageOcclusionInlineCanvasView` + `ImageOcclusionEditorState`.
struct ImageOcclusionEditorSheet: View {
    let store: RemStore
    let initialHeader: String
    let initialBlock: OcclusionBlock
    let onCommit: (String, OcclusionBlock) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @FocusState private var isHeaderFocused: Bool
    @State private var header: String = ""
    @State private var editorState: ImageOcclusionEditorState
    @State private var replacePhotoItem: PhotosPickerItem?

    init(
        store: RemStore,
        initialHeader: String,
        initialBlock: OcclusionBlock,
        onCommit: @escaping (String, OcclusionBlock) -> Void
    ) {
        self.store = store
        self.initialHeader = initialHeader
        self.initialBlock = initialBlock
        self.onCommit = onCommit
        _header = State(initialValue: initialHeader)
        _editorState = State(initialValue: ImageOcclusionEditorState(block: initialBlock))
    }

    var body: some View {
        NavigationStack {
            GeometryReader { viewport in
                let isShortHeight = viewport.size.height < 670
                let isWideShortBar = isShortHeight && horizontalSizeClass == .regular && viewport.size.width >= 720
                let chromeMeasure: CGFloat = horizontalSizeClass == .regular ? 860 : RemLayout.readingMeasure

                VStack(spacing: isShortHeight ? 8 : 12) {
                    if isWideShortBar {
                        HStack(spacing: 10) {
                            TextField("Optional diagram title…", text: $header)
                                .textFieldStyle(.roundedBorder)
                                .focused($isHeaderFocused)

                            Picker("Shape", selection: $editorState.shape) {
                                Text("Rect").tag(OcclusionShapeType.rect)
                                Text("Ellipse").tag(OcclusionShapeType.ellipse)
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 150)

                            Picker("Mode", selection: Binding(
                                get: { editorState.block.mode },
                                set: { editorState.setMode($0) }
                            )) {
                                Text("Hide all").tag(OcclusionMode.hideAll)
                                Text("Hide one").tag(OcclusionMode.hideOne)
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 185)
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 4)
                        .remReadableMeasure(chromeMeasure)
                    } else {
                        TextField("Optional diagram title…", text: $header)
                            .textFieldStyle(.roundedBorder)
                            .focused($isHeaderFocused)
                            .padding(.horizontal, 16)
                            .padding(.top, isShortHeight ? 4 : 8)
                            .remReadableMeasure(chromeMeasure)

                        HStack(spacing: 8) {
                            Picker("Shape", selection: $editorState.shape) {
                                Text("Rect").tag(OcclusionShapeType.rect)
                                Text("Ellipse").tag(OcclusionShapeType.ellipse)
                            }
                            .pickerStyle(.segmented)
                            .frame(maxWidth: 160)

                            Picker("Mode", selection: Binding(
                                get: { editorState.block.mode },
                                set: { editorState.setMode($0) }
                            )) {
                                Text("Hide all").tag(OcclusionMode.hideAll)
                                Text("Hide one").tag(OcclusionMode.hideOne)
                            }
                            .pickerStyle(.segmented)
                        }
                        .padding(.horizontal, 16)
                        .remReadableMeasure(chromeMeasure)
                    }

                    ImageOcclusionInlineCanvasView(
                        state: editorState,
                        store: store
                    )

                    HStack(spacing: 10) {
                        Button {
                            editorState.undo()
                        } label: {
                            Label("Undo", systemImage: "arrow.uturn.backward")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .hoverEffect(.highlight)
                        .disabled(!editorState.canUndo)

                        Button {
                            editorState.groupSelected()
                        } label: {
                            Label("Group", systemImage: "rectangle.on.rectangle")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .hoverEffect(.highlight)
                        .disabled(!editorState.canGroup)

                        if editorState.canUngroup {
                            Button {
                                editorState.ungroupSelected()
                            } label: {
                                Label("Ungroup", systemImage: "rectangle.split.2x1")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.bordered)
                            .hoverEffect(.highlight)
                        }

                        Button(role: .destructive) {
                            editorState.deleteSelected()
                        } label: {
                            Label("Delete", systemImage: "trash")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .hoverEffect(.highlight)
                        .disabled(!editorState.canDelete)

                        if isWideShortBar {
                            Text(editorState.statusSummaryText)
                                .font(.caption)
                                .foregroundStyle(RemColor.muted)
                                .lineLimit(1)
                                .padding(.leading, 4)
                        }

                        Spacer()

                        PhotosPicker(selection: $replacePhotoItem, matching: .images) {
                            Image(systemName: "photo.badge.arrow.down")
                                .font(.body)
                        }
                        .hoverEffect(.highlight)
                        .accessibilityLabel("Replace diagram image")
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, isWideShortBar ? 8 : 0)
                    .remReadableMeasure(chromeMeasure)

                    if !isWideShortBar {
                        Text(editorState.statusSummaryText)
                            .font(.caption)
                            .foregroundStyle(RemColor.muted)
                            .padding(.bottom, isShortHeight ? 6 : 12)
                    }
                }
            }
            .background(RemColor.bg)
            .background {
                occlusionKeyboardShortcuts
            }
            .navigationTitle("Image Occlusion")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.escape, modifiers: [])
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        onCommit(header, editorState.block)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(editorState.block.masks.isEmpty)
                    .keyboardShortcut(.return, modifiers: .command)
                }
            }
        }
        .tint(RemColor.accent)
        .modifier(OcclusionEditorPresentationSizingModifier())
        .onChange(of: replacePhotoItem) { _, item in
            guard let item else { return }
            Task { await replacePhoto(item) }
        }
    }

    @ViewBuilder
    private var occlusionKeyboardShortcuts: some View {
        Group {
            if !isHeaderFocused {
                if editorState.canUndo {
                    Button("Undo mask") { editorState.undo() }
                        .keyboardShortcut("z", modifiers: .command)
                }
                if editorState.canRedo {
                    Button("Redo mask") { editorState.redo() }
                        .keyboardShortcut("z", modifiers: [.command, .shift])
                }
                if editorState.canDelete {
                    Button("Delete selected masks") { editorState.deleteSelected() }
                        .keyboardShortcut(.delete, modifiers: [])
                }
            }
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }

    private func replacePhoto(_ item: PhotosPickerItem) async {
        defer { replacePhotoItem = nil }
        guard let data = try? await item.loadTransferable(type: Data.self) else { return }
        let mime = item.supportedContentTypes.first?.preferredMIMEType ?? "image/jpeg"
        if let hash = try? await store.putAsset(mime: mime, bytes: data) {
            editorState.replaceImage(hash: hash)
        }
    }

    static func aspectFitSize(imageSize: CGSize, containerSize: CGSize) -> CGSize {
        guard imageSize.width > 0, imageSize.height > 0,
              containerSize.width > 0, containerSize.height > 0 else {
            return containerSize
        }
        let scale = min(containerSize.width / imageSize.width, containerSize.height / imageSize.height)
        return CGSize(
            width: max(1, floor(imageSize.width * scale)),
            height: max(1, floor(imageSize.height * scale))
        )
    }
}

private struct OcclusionEditorPresentationSizingModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.presentationSizing(.page)
        } else {
            content
        }
    }
}

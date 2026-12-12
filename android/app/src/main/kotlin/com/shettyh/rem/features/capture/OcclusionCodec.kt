package com.shettyh.rem.features.capture

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put
import kotlin.math.max
import kotlin.math.round

/**
 * Visibility behavior for non-active occlusion masks during review.
 * Wire values match `rem-core/src/occlusion.rs` (`"hide-all"` / `"hide-one"`).
 */
enum class OcclusionMode(val wireValue: String) {
    HideAll("hide-all"),
    HideOne("hide-one");

    companion object {
        fun fromWire(raw: String?): OcclusionMode = when (raw) {
            "hide-one" -> HideOne
            else -> HideAll
        }
    }
}

/**
 * Geometric primitive for an image occlusion mask.
 * Wire values match `rem-core/src/occlusion.rs` (`"rect"` / `"ellipse"`).
 */
enum class OcclusionShapeType(val wireValue: String) {
    Rect("rect"),
    Ellipse("ellipse");

    companion object {
        fun fromWire(raw: String?): OcclusionShapeType = when (raw) {
            "ellipse" -> Ellipse
            else -> Rect
        }
    }
}

/**
 * One normalized occlusion mask placed over an image (`0.0..=1.0`).
 * Multi-shape grouping uses a shared 1-based [id] (no separate `"group"` field).
 */
data class OcclusionMask(
    val id: Int,
    val type: OcclusionShapeType = OcclusionShapeType.Rect,
    val x: Double,
    val y: Double,
    val w: Double,
    val h: Double,
    val label: String? = null,
)

/**
 * Parsed, sanitized Image Occlusion v1 block stored inside a ```` ```rem-occlusion ```` fence.
 */
data class OcclusionBlock(
    val v: Int = 1,
    val image: String,
    val mode: OcclusionMode = OcclusionMode.HideAll,
    val alt: String? = null,
    val masks: List<OcclusionMask> = emptyList(),
) {
    val assetHash: String?
        get() = OcclusionCodec.extractAssetHash(image)
}

/**
 * Complete card front decomposed into optional header markdown, canonical occlusion block,
 * and optional footer markdown.
 */
data class OcclusionDocument(
    val header: String,
    val block: OcclusionBlock,
    val footer: String,
)

data class OcclusionBlockSpan(
    val startIndex: Int,
    val endIndex: Int,
    val block: OcclusionBlock,
)

/**
 * Exact Kotlin parity codec for `rem-core/src/occlusion.rs` v1 schema:
 * - `"v": 1`, `"image": "asset:<64-lowercase-hex>"`, `"mode": "hide-all" | "hide-one"`
 * - Masks share 1-based `"id"` for grouping (no `"group"` field)
 * - Enforces `MIN_MASK_EXTENT = 0.002`, `MAX_OCCLUSION_MASKS = 200`, 4-decimal rounding
 * - Sanitizes header code fences above `rem-occlusion` so unclosed fences never swallow the block
 */
object OcclusionCodec {
    const val OCCLUSION_FENCE_LANG = "rem-occlusion"
    const val MAX_OCCLUSION_MASKS = 200
    const val MIN_MASK_EXTENT = 0.002

    private val jsonParser = Json {
        ignoreUnknownKeys = true
        isLenient = false
    }

    fun isValidAssetRef(value: String): Boolean = extractAssetHash(value) != null

    fun extractAssetHash(value: String): String? {
        val trimmed = value.trim()
        if (!trimmed.startsWith("asset:")) return null
        val hash = trimmed.removePrefix("asset:")
        if (hash.length != 64) return null
        for (ch in hash) {
            val ok = (ch in '0'..'9') || (ch in 'a'..'f')
            if (!ok) return null
        }
        return hash
    }

    fun round4(value: Double): Double {
        val rounded = round(value * 10_000.0) / 10_000.0
        return if (rounded == 0.0) 0.0 else rounded
    }

    fun sanitizeMask(mask: OcclusionMask): OcclusionMask? {
        if (mask.id < 1) return null
        if (!mask.x.isFinite() || !mask.y.isFinite() || !mask.w.isFinite() || !mask.h.isFinite()) {
            return null
        }
        if (mask.w < MIN_MASK_EXTENT || mask.h < MIN_MASK_EXTENT) {
            return null
        }
        val x = round4(mask.x.coerceIn(0.0, 1.0 - MIN_MASK_EXTENT))
        val y = round4(mask.y.coerceIn(0.0, 1.0 - MIN_MASK_EXTENT))
        val maxW = round4(max(MIN_MASK_EXTENT, 1.0 - x))
        val maxH = round4(max(MIN_MASK_EXTENT, 1.0 - y))
        val w = round4(mask.w).coerceIn(MIN_MASK_EXTENT, maxW)
        val h = round4(mask.h).coerceIn(MIN_MASK_EXTENT, maxH)
        val cleanLabel = mask.label?.trim()?.takeIf { it.isNotEmpty() }
        return OcclusionMask(
            id = mask.id,
            type = mask.type,
            x = x,
            y = y,
            w = w,
            h = h,
            label = cleanLabel,
        )
    }

    fun parseJson(raw: String): OcclusionBlock? {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return null
        val element = runCatching { jsonParser.parseToJsonElement(trimmed) }.getOrNull() ?: return null
        val obj = runCatching { element.jsonObject }.getOrNull() ?: return null

        val vPrim = obj["v"] as? JsonPrimitive ?: return null
        if (vPrim.isString) return null
        val vLong = vPrim.longOrNull ?: return null
        if (vLong != 1L) return null

        val imagePrim = obj["image"] as? JsonPrimitive ?: return null
        if (!imagePrim.isString) return null
        val image = imagePrim.content.trim()
        if (!isValidAssetRef(image)) return null

        val modeRaw = (obj["mode"] as? JsonPrimitive)?.takeIf { it.isString }?.contentOrNull
        val mode = OcclusionMode.fromWire(modeRaw)

        val alt = (obj["alt"] as? JsonPrimitive)
            ?.takeIf { it.isString }
            ?.contentOrNull
            ?.trim()
            ?.takeIf { it.isNotEmpty() }

        val masks = mutableListOf<OcclusionMask>()
        val rawMasks = obj["masks"] as? JsonArray
        if (rawMasks != null) {
            for (item in rawMasks) {
                if (masks.size >= MAX_OCCLUSION_MASKS) break
                val maskObj = item as? JsonObject ?: continue
                parseMaskObject(maskObj)?.let { masks.add(it) }
            }
        }

        return OcclusionBlock(
            v = 1,
            image = image,
            mode = mode,
            alt = alt,
            masks = masks,
        )
    }

    private fun parseMaskObject(obj: JsonObject): OcclusionMask? {
        val idPrim = obj["id"] as? JsonPrimitive ?: return null
        if (idPrim.isString) return null
        val idLong = idPrim.longOrNull ?: return null
        if (idLong < 1L || idLong > Int.MAX_VALUE.toLong()) return null

        val x = readJsonNumber(obj, "x") ?: return null
        val y = readJsonNumber(obj, "y") ?: return null
        val w = readJsonNumber(obj, "w") ?: return null
        val h = readJsonNumber(obj, "h") ?: return null

        val typeRaw = (obj["type"] as? JsonPrimitive)?.takeIf { it.isString }?.contentOrNull
        val shapeType = OcclusionShapeType.fromWire(typeRaw)

        val label = (obj["label"] as? JsonPrimitive)?.takeIf { it.isString }?.contentOrNull

        return sanitizeMask(
            OcclusionMask(
                id = idLong.toInt(),
                type = shapeType,
                x = x,
                y = y,
                w = w,
                h = h,
                label = label,
            ),
        )
    }

    private fun readJsonNumber(obj: JsonObject, key: String): Double? {
        val prim = obj[key] as? JsonPrimitive ?: return null
        if (prim.isString) return null
        val value = prim.doubleOrNull ?: return null
        return if (value.isFinite()) value else null
    }

    fun serializeJson(block: OcclusionBlock): String {
        val sanitizedMasks = block.masks
            .mapNotNull(::sanitizeMask)
            .take(MAX_OCCLUSION_MASKS)
        val cleanAlt = block.alt?.trim()?.takeIf { it.isNotEmpty() }

        val jsonObject = buildJsonObject {
            put("v", 1)
            put("image", block.image.trim())
            put("mode", block.mode.wireValue)
            if (cleanAlt != null) {
                put("alt", cleanAlt)
            }
            put(
                "masks",
                buildJsonArray {
                    for (mask in sanitizedMasks) {
                        add(
                            buildJsonObject {
                                put("id", mask.id)
                                put("type", mask.type.wireValue)
                                put("x", mask.x)
                                put("y", mask.y)
                                put("w", mask.w)
                                put("h", mask.h)
                                if (mask.label != null) {
                                    put("label", mask.label)
                                }
                            },
                        )
                    }
                },
            )
        }
        return jsonObject.toString()
    }

    fun serializeBlock(block: OcclusionBlock): String {
        val json = serializeJson(block)
        return "```$OCCLUSION_FENCE_LANG\n$json\n```"
    }

    /**
     * Ensures header text placed above ```` ```rem-occlusion ```` cannot leave an unclosed
     * CommonMark code fence open (which would swallow the occlusion block).
     */
    fun sanitizeHeaderBeforeOcclusion(header: String): String {
        val normalized = header.replace("\r\n", "\n").replace('\r', '\n')
        var openFence: Pair<Char, Int>? = null
        for (line in normalized.split('\n')) {
            val current = openFence
            if (current == null) {
                val opener = parseFenceOpener(line)
                if (opener != null) {
                    openFence = opener.first to opener.second
                }
            } else if (isFenceCloser(line, current.first, current.second)) {
                openFence = null
            }
        }
        val unclosed = openFence ?: return normalized
        val closer = unclosed.first.toString().repeat(unclosed.second)
        return "${normalized.trimEnd()}\n$closer"
    }

    /**
     * Composes optional header Markdown, a canonical ```` ```rem-occlusion ```` block, and
     * optional footer Markdown. Closes unclosed code fences in header and derives `alt` from
     * the first non-fence header line when explicit `alt` is absent (or when [syncAltFromHeader]
     * is true).
     */
    fun composeDocument(
        header: String,
        block: OcclusionBlock,
        footer: String = "",
        syncAltFromHeader: Boolean = false,
    ): String {
        val sanitizedHeader = sanitizeHeaderBeforeOcclusion(header.trim())
        val trimmedHeader = sanitizedHeader.trim()
        val trimmedFooter = footer.trim()

        val derivedAlt = if (trimmedHeader.isEmpty()) {
            null
        } else {
            val firstLine = trimmedHeader.lineSequence().firstOrNull().orEmpty()
            if (parseFenceOpener(firstLine) != null) {
                null
            } else {
                firstLine.trimStart('#').trim().takeIf { it.isNotEmpty() }
            }
        }
        val explicitAlt = block.alt?.trim()?.takeIf { it.isNotEmpty() }
        val resolvedAlt = if (syncAltFromHeader) {
            derivedAlt ?: explicitAlt
        } else {
            explicitAlt ?: derivedAlt
        }

        val blockWithAlt = block.copy(alt = resolvedAlt)
        val parts = buildList {
            if (trimmedHeader.isNotEmpty()) add(trimmedHeader)
            add(serializeBlock(blockWithAlt))
            if (trimmedFooter.isNotEmpty()) add(trimmedFooter)
        }
        return parts.joinToString("\n\n")
    }

    fun parseOcclusionBlocks(markdown: String): List<OcclusionBlockSpan> {
        val spans = mutableListOf<OcclusionBlockSpan>()
        val len = markdown.length
        var pos = 0

        while (pos < len) {
            val lineStart = pos
            val (lineEnd, nextPos) = nextLineSpan(markdown, pos)
            val line = markdown.substring(lineStart, lineEnd)

            val opener = parseFenceOpener(line)
            if (opener != null) {
                val (fenceChar, fenceLen, info) = opener
                val bodyStart = nextPos
                var scan = nextPos
                var closeBodyEnd: Int? = null
                var closeBlockEnd: Int? = null

                while (scan < len) {
                    val cStart = scan
                    val (cEnd, cNext) = nextLineSpan(markdown, scan)
                    val cLine = markdown.substring(cStart, cEnd)
                    if (isFenceCloser(cLine, fenceChar, fenceLen)) {
                        closeBodyEnd = cStart
                        closeBlockEnd = cNext
                        break
                    }
                    scan = cNext
                }

                if (closeBodyEnd != null && closeBlockEnd != null) {
                    if (info.equals(OCCLUSION_FENCE_LANG, ignoreCase = true)) {
                        val body = markdown.substring(bodyStart, closeBodyEnd)
                        parseJson(body)?.let { block ->
                            spans.add(
                                OcclusionBlockSpan(
                                    startIndex = lineStart,
                                    endIndex = closeBlockEnd,
                                    block = block,
                                ),
                            )
                        }
                    }
                    pos = closeBlockEnd
                    continue
                } else {
                    break
                }
            }
            pos = nextPos
        }

        return spans
    }

    fun extractDocument(markdown: String): OcclusionDocument? {
        val first = parseOcclusionBlocks(markdown).firstOrNull() ?: return null
        val header = markdown.substring(0, first.startIndex).trim()
        val footer = markdown.substring(first.endIndex).trim()
        return OcclusionDocument(
            header = header,
            block = first.block,
            footer = footer,
        )
    }

    fun extractOcclusionIndices(markdown: String): List<Int> {
        val indices = sortedSetOf<Int>()
        for (span in parseOcclusionBlocks(markdown)) {
            for (mask in span.block.masks) {
                if (mask.id >= 1) indices.add(mask.id)
            }
        }
        return indices.toList()
    }

    fun hasImageOcclusion(markdown: String): Boolean = parseOcclusionBlocks(markdown).isNotEmpty()

    fun stripOcclusionMarkup(markdown: String): String {
        val spans = parseOcclusionBlocks(markdown)
        if (spans.isEmpty()) return markdown
        val sb = StringBuilder(markdown.length)
        var cursor = 0
        for (span in spans) {
            sb.append(markdown, cursor, span.startIndex)
            val groupCount = span.block.masks.map { it.id }.toSet().size
            val label = when {
                !span.block.alt.isNullOrBlank() -> "[Image occlusion: ${span.block.alt}]"
                groupCount == 1 -> "[Image occlusion · 1 mask]"
                groupCount > 1 -> "[Image occlusion · $groupCount masks]"
                else -> "[Image occlusion]"
            }
            sb.append(label)
            sb.append('\n')
            cursor = span.endIndex
        }
        sb.append(markdown, cursor, markdown.length)
        return sb.toString().trim()
    }

    private fun nextLineSpan(text: String, pos: Int): Pair<Int, Int> {
        val len = text.length
        var end = pos
        while (end < len && text[end] != '\n' && text[end] != '\r') {
            end++
        }
        val next = when {
            end >= len -> len
            text[end] == '\r' && end + 1 < len && text[end + 1] == '\n' -> end + 2
            else -> end + 1
        }
        return end to next
    }

    internal fun parseFenceOpener(line: String): Triple<Char, Int, String>? {
        var i = 0
        while (i < line.length && i < 3 && line[i] == ' ') i++
        if (i >= line.length) return null
        val ch = line[i]
        if (ch != '`' && ch != '~') return null
        var count = 0
        while (i + count < line.length && line[i + count] == ch) count++
        if (count < 3) return null
        val rest = line.substring(i + count).trim()
        if (ch == '`' && rest.contains('`')) return null
        val info = rest.split(Regex("\\s+")).firstOrNull().orEmpty()
        return Triple(ch, count, info)
    }

    internal fun isFenceCloser(line: String, fenceChar: Char, minLen: Int): Boolean {
        var i = 0
        while (i < line.length && i < 3 && line[i] == ' ') i++
        var count = 0
        while (i + count < line.length && line[i + count] == fenceChar) count++
        if (count < minLen) return false
        return line.substring(i + count).trim().isEmpty()
    }
}

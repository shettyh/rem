package com.shettyh.rem.markdown

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put
import kotlin.math.max
import kotlin.math.round

enum class OcclusionMode(val wireValue: String) {
    HideAll("hide-all"),
    HideOne("hide-one"),
    ;

    companion object {
        fun fromWire(raw: String?): OcclusionMode = when (raw) {
            "hide-one" -> HideOne
            else -> HideAll
        }
    }
}

enum class OcclusionShapeType(val wireValue: String) {
    Rect("rect"),
    Ellipse("ellipse"),
    ;

    companion object {
        fun fromWire(raw: String?): OcclusionShapeType = when (raw) {
            "ellipse" -> Ellipse
            else -> Rect
        }
    }
}

/**
 * One normalized occlusion mask placed over an image (`0.0..1.0` coordinates).
 *
 * Multi-shape grouping uses a shared 1-based [id] matching `CardModel.clozeIndex`
 * (there is intentionally no separate `group` field per `rem-core/src/occlusion.rs`).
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

data class OcclusionBlock(
    val v: Int = 1,
    val image: String,
    val mode: OcclusionMode = OcclusionMode.HideAll,
    val alt: String? = null,
    val masks: List<OcclusionMask> = emptyList(),
) {
    val assetHash: String?
        get() = OcclusionParser.extractAssetHash(image)

    /**
     * Distinct sorted 1-based mask IDs active for the given [clozeIndex].
     */
    fun activeMaskIds(clozeIndex: Int?): List<Int> {
        if (clozeIndex == null || clozeIndex < 1) return emptyList()
        return masks.asSequence()
            .filter { it.id == clozeIndex }
            .map { it.id }
            .distinct()
            .sorted()
            .toList()
    }

    /**
     * Distinct sorted mask IDs currently hidden for the given [clozeIndex], [isRevealed],
     * and [peekAll] state.
     */
    fun hiddenMaskIds(
        clozeIndex: Int?,
        isRevealed: Boolean,
        peekAll: Boolean = false,
    ): List<Int> {
        if (clozeIndex == null || clozeIndex < 1) return emptyList()
        return masks.asSequence()
            .filter { mask ->
                val isActive = mask.id == clozeIndex
                if (isActive) {
                    !isRevealed
                } else {
                    mode == OcclusionMode.HideAll && !(isRevealed && peekAll)
                }
            }
            .map { it.id }
            .distinct()
            .sorted()
            .toList()
    }
}

data class OcclusionDocument(
    val header: String,
    val block: OcclusionBlock,
    val footer: String,
)

data class FenceOpener(
    val fenceChar: Char,
    val fenceLen: Int,
    val info: String,
)

/**
 * Exact Kotlin port of `rem-core/src/occlusion.rs` and iOS `ImageOcclusionParser`.
 */
object OcclusionParser {
    const val OCCLUSION_FENCE_LANG: String = "rem-occlusion"
    const val MAX_OCCLUSION_MASKS: Int = 200
    const val MIN_MASK_EXTENT: Double = 0.002

    private val json = Json {
        ignoreUnknownKeys = true
        isLenient = false
    }

    fun isValidAssetHash(hash: String): Boolean {
        if (hash.length != 64) return false
        for (ch in hash) {
            val isHex = (ch in '0'..'9') || (ch in 'a'..'f')
            if (!isHex) return false
        }
        return true
    }

    fun extractAssetHash(value: String): String? {
        val trimmed = value.trim()
        if (!trimmed.startsWith("asset:")) return null
        val hash = trimmed.removePrefix("asset:")
        return hash.takeIf { isValidAssetHash(it) }
    }

    fun isValidAssetRef(value: String): Boolean = extractAssetHash(value) != null

    internal fun round4(value: Double): Double {
        val rounded = round(value * 10_000.0) / 10_000.0
        return if (rounded == 0.0) 0.0 else rounded
    }

    fun sanitizeMask(mask: OcclusionMask): OcclusionMask? {
        if (mask.id < 1) return null
        if (!mask.x.isFinite() || !mask.y.isFinite() || !mask.w.isFinite() || !mask.h.isFinite()) {
            return null
        }
        if (mask.w < MIN_MASK_EXTENT || mask.h < MIN_MASK_EXTENT) return null

        val x = round4(mask.x.coerceIn(0.0, 1.0 - MIN_MASK_EXTENT))
        val y = round4(mask.y.coerceIn(0.0, 1.0 - MIN_MASK_EXTENT))
        val maxW = round4(max(1.0 - x, MIN_MASK_EXTENT))
        val maxH = round4(max(1.0 - y, MIN_MASK_EXTENT))
        val w = round4(mask.w).coerceIn(MIN_MASK_EXTENT, maxW)
        val h = round4(mask.h).coerceIn(MIN_MASK_EXTENT, maxH)
        val cleanedLabel = mask.label?.trim()?.takeIf { it.isNotEmpty() }

        return OcclusionMask(
            id = mask.id,
            type = mask.type,
            x = x,
            y = y,
            w = w,
            h = h,
            label = cleanedLabel,
        )
    }

    fun parseJson(raw: String): OcclusionBlock? {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return null
        val element = runCatching { json.parseToJsonElement(trimmed) }.getOrNull() ?: return null
        val obj = element as? JsonObject ?: return null

        val versionPrim = obj["v"] as? JsonPrimitive ?: return null
        if (versionPrim.isString) return null
        val versionInt = versionPrim.intOrNull ?: return null
        val versionDouble = versionPrim.doubleOrNull ?: return null
        if (versionInt != 1 || versionDouble != 1.0) return null

        val imagePrim = obj["image"] as? JsonPrimitive ?: return null
        if (!imagePrim.isString) return null
        val image = imagePrim.content.trim()
        if (!isValidAssetRef(image)) return null

        val modeStr = (obj["mode"] as? JsonPrimitive)?.takeIf { it.isString }?.content
        val mode = OcclusionMode.fromWire(modeStr)

        val alt = (obj["alt"] as? JsonPrimitive)
            ?.takeIf { it.isString }
            ?.content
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

        val x = readNumericDouble(obj, "x") ?: return null
        val y = readNumericDouble(obj, "y") ?: return null
        val w = readNumericDouble(obj, "w") ?: return null
        val h = readNumericDouble(obj, "h") ?: return null

        val typeStr = (obj["type"] as? JsonPrimitive)?.takeIf { it.isString }?.content
        val shapeType = OcclusionShapeType.fromWire(typeStr)
        val label = (obj["label"] as? JsonPrimitive)?.takeIf { it.isString }?.content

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

    private fun readNumericDouble(obj: JsonObject, key: String): Double? {
        val prim = obj[key] as? JsonPrimitive ?: return null
        if (prim.isString) return null
        val value = prim.doubleOrNull ?: return null
        return value.takeIf { it.isFinite() }
    }

    fun serializeJson(block: OcclusionBlock): String {
        val cleanAlt = block.alt?.trim()?.takeIf { it.isNotEmpty() }
        val cleanMasks = block.masks.asSequence()
            .mapNotNull { sanitizeMask(it) }
            .take(MAX_OCCLUSION_MASKS)
            .toList()

        val payload = buildJsonObject {
            put("v", 1)
            put("image", block.image.trim())
            put("mode", block.mode.wireValue)
            if (cleanAlt != null) {
                put("alt", cleanAlt)
            }
            put(
                "masks",
                buildJsonArray {
                    for (mask in cleanMasks) {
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
        return json.encodeToString(JsonObject.serializer(), payload.jsonObject)
    }

    fun serializeBlock(block: OcclusionBlock): String =
        "```$OCCLUSION_FENCE_LANG\n${serializeJson(block)}\n```"

    fun parseFenceOpener(line: String): FenceOpener? {
        var i = 0
        while (i < line.length && i < 3 && line[i] == ' ') {
            i++
        }
        if (i >= line.length) return null
        val ch = line[i]
        if (ch != '`' && ch != '~') return null
        var count = 0
        while (i + count < line.length && line[i + count] == ch) {
            count++
        }
        if (count < 3) return null
        val rest = line.substring(i + count).trim()
        // CommonMark: backtick fences cannot contain backticks in info strings
        if (ch == '`' && rest.contains('`')) return null
        val info = rest.split(Regex("\\s+")).firstOrNull().orEmpty()
        return FenceOpener(ch, count, info)
    }

    fun isFenceCloser(line: String, fenceChar: Char, minLen: Int): Boolean {
        var i = 0
        while (i < line.length && i < 3 && line[i] == ' ') {
            i++
        }
        var count = 0
        while (i + count < line.length && line[i + count] == fenceChar) {
            count++
        }
        if (count < minLen) return false
        return line.substring(i + count).trim().isEmpty()
    }

    private data class LineSpan(
        val startLine: Int,
        val endLineExclusive: Int,
        val block: OcclusionBlock,
    )

    private fun findSpans(lines: List<String>): List<LineSpan> {
        val spans = mutableListOf<LineSpan>()
        var i = 0
        while (i < lines.size) {
            val opener = parseFenceOpener(lines[i])
            if (opener != null) {
                var j = i + 1
                var closedAt: Int? = null
                while (j < lines.size) {
                    if (isFenceCloser(lines[j], opener.fenceChar, opener.fenceLen)) {
                        closedAt = j
                        break
                    }
                    j++
                }
                if (closedAt == null) break
                if (opener.info.equals(OCCLUSION_FENCE_LANG, ignoreCase = true)) {
                    val body = lines.subList(i + 1, closedAt).joinToString("\n")
                    parseJson(body)?.let { block ->
                        spans.add(LineSpan(i, closedAt + 1, block))
                    }
                }
                i = closedAt + 1
                continue
            }
            i++
        }
        return spans
    }

    fun parseBlocks(markdown: String): List<OcclusionBlock> {
        val normalized = markdown.replace("\r\n", "\n").replace('\r', '\n')
        return findSpans(normalized.split('\n')).map { it.block }
    }

    fun hasOcclusion(markdown: String): Boolean = parseBlocks(markdown).isNotEmpty()

    fun extractIndices(markdown: String): List<Int> =
        parseBlocks(markdown)
            .asSequence()
            .flatMap { it.masks.asSequence() }
            .map { it.id }
            .distinct()
            .sorted()
            .toList()

    fun nextMaskId(masks: List<OcclusionMask>): Int = (masks.maxOfOrNull { it.id } ?: 0) + 1

    fun sanitizeHeaderBeforeOcclusion(header: String): String {
        val normalized = header.replace("\r\n", "\n").replace('\r', '\n')
        var openFence: Pair<Char, Int>? = null
        for (line in normalized.split('\n')) {
            val active = openFence
            if (active == null) {
                parseFenceOpener(line)?.let { openFence = it.fenceChar to it.fenceLen }
            } else if (isFenceCloser(line, active.first, active.second)) {
                openFence = null
            }
        }
        val active = openFence ?: return normalized
        val closer = active.first.toString().repeat(active.second)
        return "${normalized.trimEnd()}\n$closer"
    }

    fun composeDocument(
        header: String,
        block: OcclusionBlock,
        footer: String = "",
    ): String {
        val sanitizedHeader = sanitizeHeaderBeforeOcclusion(header.trim()).trim()
        val trimmedFooter = footer.trim()
        val explicitAlt = block.alt?.trim()?.takeIf { it.isNotEmpty() }
        val derivedAlt = if (sanitizedHeader.isEmpty()) {
            null
        } else {
            val firstLine = sanitizedHeader.lineSequence().firstOrNull().orEmpty()
            if (parseFenceOpener(firstLine) != null) {
                null
            } else {
                firstLine.trimStart('#').trim().takeIf { it.isNotEmpty() }
            }
        }
        val blockWithAlt = block.copy(alt = explicitAlt ?: derivedAlt)

        val parts = mutableListOf<String>()
        if (sanitizedHeader.isNotEmpty()) parts.add(sanitizedHeader)
        parts.add(serializeBlock(blockWithAlt))
        if (trimmedFooter.isNotEmpty()) parts.add(trimmedFooter)
        return parts.joinToString("\n\n")
    }

    fun stripMarkup(markdown: String): String {
        val normalized = markdown.replace("\r\n", "\n").replace('\r', '\n')
        val lines = normalized.split('\n')
        val spans = findSpans(lines)
        if (spans.isEmpty()) return markdown

        val out = mutableListOf<String>()
        var cursor = 0
        for (span in spans) {
            if (span.startLine > cursor) {
                out.addAll(lines.subList(cursor, span.startLine))
            }
            val groupCount = span.block.masks.map { it.id }.toSet().size
            val placeholder = when {
                !span.block.alt.isNullOrBlank() -> "[Image occlusion: ${span.block.alt}]"
                groupCount == 1 -> "[Image occlusion · 1 mask]"
                groupCount > 1 -> "[Image occlusion · $groupCount masks]"
                else -> "[Image occlusion]"
            }
            out.add(placeholder)
            cursor = span.endLineExclusive
        }
        if (cursor < lines.size) {
            out.addAll(lines.subList(cursor, lines.size))
        }
        return out.joinToString("\n").trim()
    }
}

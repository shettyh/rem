package com.shettyh.rem.features.capture

import kotlin.math.max
import kotlin.math.min

enum class OcclusionDrawTool {
    Rect,
    Ellipse,
    Select,
}

/**
 * Immutable snapshot of the in-app Image Occlusion Mask Editor.
 * Supports normalized `0..1` rect & ellipse authoring, moving, resizing,
 * `hide-all` / `hide-one` mode toggling, shared 1-based `id` linking, and undo/redo.
 */
data class OcclusionEditorSnapshot(
    val imageRef: String,
    val mode: OcclusionMode = OcclusionMode.HideAll,
    val alt: String? = null,
    val header: String = "",
    val footer: String = "",
    val masks: List<OcclusionMask> = emptyList(),
    val selectedMaskIndex: Int? = null,
    val activeTool: OcclusionDrawTool = OcclusionDrawTool.Rect,
    val undoStack: List<List<OcclusionMask>> = emptyList(),
    val redoStack: List<List<OcclusionMask>> = emptyList(),
) {
    val assetHash: String?
        get() = OcclusionCodec.extractAssetHash(imageRef)

    val canUndo: Boolean
        get() = undoStack.isNotEmpty()

    val canRedo: Boolean
        get() = redoStack.isNotEmpty()

    val distinctGroupIds: List<Int>
        get() = masks.map { it.id }.distinct().sorted()

    val nextGroupId: Int
        get() = (masks.maxOfOrNull { it.id } ?: 0) + 1

    val selectedMask: OcclusionMask?
        get() = selectedMaskIndex?.let { masks.getOrNull(it) }

    fun toOcclusionBlock(): OcclusionBlock = OcclusionBlock(
        v = 1,
        image = imageRef,
        mode = mode,
        alt = alt,
        masks = masks.mapNotNull(OcclusionCodec::sanitizeMask),
    )

    fun toComposedMarkdown(): String = OcclusionCodec.composeDocument(
        header = MarkdownEditorFormatting.stripClozeSyntax(header),
        block = toOcclusionBlock(),
        footer = footer,
        syncAltFromHeader = true,
    )

    fun withHeader(nextHeader: String): OcclusionEditorSnapshot = copy(header = nextHeader)

    fun withMode(nextMode: OcclusionMode): OcclusionEditorSnapshot = copy(mode = nextMode)

    fun toggleMode(): OcclusionEditorSnapshot = copy(
        mode = if (mode == OcclusionMode.HideAll) OcclusionMode.HideOne else OcclusionMode.HideAll,
    )

    fun withTool(tool: OcclusionDrawTool): OcclusionEditorSnapshot = copy(activeTool = tool)

    fun selectMask(index: Int?): OcclusionEditorSnapshot {
        val valid = index?.takeIf { it in masks.indices }
        return copy(selectedMaskIndex = valid)
    }

    /**
     * Adds a normalized rect/ellipse mask from two arbitrary corner points (`0..1`).
     * Assigns [groupId] if provided (for shared 1-based group linking) or [nextGroupId].
     */
    fun addMaskFromPoints(
        shapeType: OcclusionShapeType,
        x1: Double,
        y1: Double,
        x2: Double,
        y2: Double,
        groupId: Int? = null,
        label: String? = null,
    ): OcclusionEditorSnapshot {
        if (masks.size >= OcclusionCodec.MAX_OCCLUSION_MASKS) return this
        val left = min(x1, x2).coerceIn(0.0, 1.0)
        val top = min(y1, y2).coerceIn(0.0, 1.0)
        val right = max(x1, x2).coerceIn(0.0, 1.0)
        val bottom = max(y1, y2).coerceIn(0.0, 1.0)
        val width = right - left
        val height = bottom - top
        val resolvedId = (groupId ?: nextGroupId).coerceAtLeast(1)
        val candidate = OcclusionCodec.sanitizeMask(
            OcclusionMask(
                id = resolvedId,
                type = shapeType,
                x = left,
                y = top,
                w = width,
                h = height,
                label = label,
            ),
        ) ?: return this

        val nextMasks = masks + candidate
        return pushMaskHistory(nextMasks, selectedIndex = nextMasks.lastIndex)
    }

    /**
     * Moves mask at [index] by normalized `(dx, dy)`, clamping strictly within `0..1`.
     */
    fun moveMask(
        index: Int,
        dx: Double,
        dy: Double,
        recordUndo: Boolean = true,
    ): OcclusionEditorSnapshot {
        val current = masks.getOrNull(index) ?: return this
        val nextX = OcclusionCodec.round4((current.x + dx).coerceIn(0.0, max(0.0, 1.0 - current.w)))
        val nextY = OcclusionCodec.round4((current.y + dy).coerceIn(0.0, max(0.0, 1.0 - current.h)))
        val updated = OcclusionCodec.sanitizeMask(current.copy(x = nextX, y = nextY)) ?: return this
        if (updated == current) return this
        val nextMasks = masks.toMutableList().apply { set(index, updated) }
        return if (recordUndo) {
            pushMaskHistory(nextMasks, selectedIndex = index)
        } else {
            copy(masks = nextMasks, selectedMaskIndex = index)
        }
    }

    /**
     * Resizes mask at [index] to new normalized bounds, clamping to `>= MIN_MASK_EXTENT` and `0..1`.
     */
    fun resizeMask(
        index: Int,
        newX: Double,
        newY: Double,
        newW: Double,
        newH: Double,
        recordUndo: Boolean = true,
    ): OcclusionEditorSnapshot {
        val current = masks.getOrNull(index) ?: return this
        val clampedX = newX.coerceIn(0.0, 1.0 - OcclusionCodec.MIN_MASK_EXTENT)
        val clampedY = newY.coerceIn(0.0, 1.0 - OcclusionCodec.MIN_MASK_EXTENT)
        val clampedW = newW.coerceIn(OcclusionCodec.MIN_MASK_EXTENT, max(OcclusionCodec.MIN_MASK_EXTENT, 1.0 - clampedX))
        val clampedH = newH.coerceIn(OcclusionCodec.MIN_MASK_EXTENT, max(OcclusionCodec.MIN_MASK_EXTENT, 1.0 - clampedY))
        val updated = OcclusionCodec.sanitizeMask(
            current.copy(x = clampedX, y = clampedY, w = clampedW, h = clampedH),
        ) ?: return this
        if (updated == current) return this
        val nextMasks = masks.toMutableList().apply { set(index, updated) }
        return if (recordUndo) {
            pushMaskHistory(nextMasks, selectedIndex = index)
        } else {
            copy(masks = nextMasks, selectedMaskIndex = index)
        }
    }

    /**
     * Links mask at [index] to a shared 1-based [groupId] (or splits it into a new group).
     */
    fun setMaskGroupId(index: Int, groupId: Int): OcclusionEditorSnapshot {
        val current = masks.getOrNull(index) ?: return this
        val safeId = groupId.coerceAtLeast(1)
        if (current.id == safeId) return this
        val nextMasks = masks.toMutableList().apply { set(index, current.copy(id = safeId)) }
        return pushMaskHistory(nextMasks, selectedIndex = index)
    }

    fun setMaskLabel(index: Int, label: String?): OcclusionEditorSnapshot {
        val current = masks.getOrNull(index) ?: return this
        val clean = label?.trim()?.takeIf { it.isNotEmpty() }
        if (current.label == clean) return this
        val nextMasks = masks.toMutableList().apply { set(index, current.copy(label = clean)) }
        return pushMaskHistory(nextMasks, selectedIndex = index)
    }

    fun deleteMask(index: Int): OcclusionEditorSnapshot {
        if (index !in masks.indices) return this
        val nextMasks = masks.toMutableList().apply { removeAt(index) }
        val nextSelected = when {
            nextMasks.isEmpty() -> null
            index >= nextMasks.size -> nextMasks.lastIndex
            else -> index
        }
        return pushMaskHistory(nextMasks, selectedIndex = nextSelected)
    }

    fun captureUndoCheckpoint(): OcclusionEditorSnapshot {
        val nextUndo = (undoStack + listOf(masks)).takeLast(MAX_HISTORY)
        return copy(undoStack = nextUndo, redoStack = emptyList())
    }

    fun undo(): OcclusionEditorSnapshot {
        val previous = undoStack.lastOrNull() ?: return this
        return copy(
            masks = previous,
            selectedMaskIndex = selectedMaskIndex?.takeIf { it in previous.indices },
            undoStack = undoStack.dropLast(1),
            redoStack = (redoStack + listOf(masks)).takeLast(MAX_HISTORY),
        )
    }

    fun redo(): OcclusionEditorSnapshot {
        val next = redoStack.lastOrNull() ?: return this
        return copy(
            masks = next,
            selectedMaskIndex = selectedMaskIndex?.takeIf { it in next.indices },
            undoStack = (undoStack + listOf(masks)).takeLast(MAX_HISTORY),
            redoStack = redoStack.dropLast(1),
        )
    }

    private fun pushMaskHistory(
        nextMasks: List<OcclusionMask>,
        selectedIndex: Int?,
    ): OcclusionEditorSnapshot {
        val nextUndo = (undoStack + listOf(masks)).takeLast(MAX_HISTORY)
        return copy(
            masks = nextMasks,
            selectedMaskIndex = selectedIndex,
            undoStack = nextUndo,
            redoStack = emptyList(),
        )
    }

    companion object {
        private const val MAX_HISTORY = 50

        fun fromBlock(
            block: OcclusionBlock,
            header: String = "",
            footer: String = "",
        ): OcclusionEditorSnapshot = OcclusionEditorSnapshot(
            imageRef = block.image,
            mode = block.mode,
            alt = block.alt,
            header = header,
            footer = footer,
            masks = block.masks,
            selectedMaskIndex = block.masks.indices.firstOrNull(),
        )
    }
}

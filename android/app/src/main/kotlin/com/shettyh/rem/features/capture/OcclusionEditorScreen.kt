package com.shettyh.rem.features.capture

import android.graphics.BitmapFactory
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.Redo
import androidx.compose.material.icons.automirrored.outlined.Undo
import androidx.compose.material.icons.outlined.Circle
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.CropSquare
import androidx.compose.material.icons.outlined.DeleteOutline
import androidx.compose.material.icons.outlined.OpenWith
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import com.shettyh.rem.ffi.RemEngine
import com.shettyh.rem.ui.theme.RemLayout
import com.shettyh.rem.ui.theme.RemThemeTokens
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

private enum class DragInteraction {
    None,
    Drawing,
    Moving,
    Resizing,
}

/**
 * Full-screen in-app Image Occlusion Mask Editor.
 *
 * Allows drawing, moving, and resizing normalized `0..1` rectangle & ellipse masks over
 * a content-addressed image asset, toggling `hide-all` / `hide-one` mode, linking multiple
 * shapes under a shared 1-based `id`, and editing optional header text.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun OcclusionEditorScreen(
    snapshot: OcclusionEditorSnapshot,
    engine: RemEngine,
    onUpdateSnapshot: ((OcclusionEditorSnapshot) -> OcclusionEditorSnapshot) -> Unit,
    onCommit: () -> Unit,
    onCancel: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = RemThemeTokens.colors
    var imageBitmap by remember(snapshot.assetHash) { mutableStateOf<ImageBitmap?>(null) }
    var imageAspectRatio by remember(snapshot.assetHash) { mutableStateOf(4f / 3f) }

    LaunchedEffect(snapshot.assetHash) {
        val hash = snapshot.assetHash ?: return@LaunchedEffect
        val loaded = withContext(Dispatchers.IO) {
            val asset = runCatching { engine.getAsset(hash) }.getOrNull() ?: return@withContext null
            runCatching {
                BitmapFactory.decodeByteArray(asset.bytes, 0, asset.bytes.size)
            }.getOrNull()
        }
        if (loaded != null && loaded.width > 0 && loaded.height > 0) {
            imageAspectRatio = (loaded.width.toFloat() / loaded.height.toFloat()).coerceIn(0.4f, 2.5f)
            imageBitmap = loaded.asImageBitmap()
        }
    }

    Scaffold(
        modifier = modifier.testTag("occlusion.editorScreen"),
        containerColor = colors.bg,
        topBar = {
            TopAppBar(
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = colors.bg,
                    titleContentColor = colors.text,
                    navigationIconContentColor = colors.text,
                    actionIconContentColor = colors.text,
                ),
                navigationIcon = {
                    IconButton(
                        onClick = onCancel,
                        modifier = Modifier.testTag("occlusion.cancelButton"),
                    ) {
                        Icon(Icons.Outlined.Close, contentDescription = "Cancel image occlusion")
                    }
                },
                title = {
                    Column {
                        Text("Image Occlusion", style = MaterialTheme.typography.titleMedium)
                        val groupCount = snapshot.distinctGroupIds.size
                        Text(
                            text = if (snapshot.masks.isEmpty()) {
                                "Drag on image to add masks"
                            } else {
                                "${snapshot.masks.size} shapes · $groupCount ${if (groupCount == 1) "card" else "cards"}"
                            },
                            style = MaterialTheme.typography.bodySmall,
                            color = colors.muted,
                        )
                    }
                },
                actions = {
                    IconButton(
                        onClick = { onUpdateSnapshot { it.undo() } },
                        enabled = snapshot.canUndo,
                        modifier = Modifier.testTag("occlusion.undoButton"),
                    ) {
                        Icon(Icons.AutoMirrored.Outlined.Undo, contentDescription = "Undo mask edit")
                    }
                    IconButton(
                        onClick = { onUpdateSnapshot { it.redo() } },
                        enabled = snapshot.canRedo,
                        modifier = Modifier.testTag("occlusion.redoButton"),
                    ) {
                        Icon(Icons.AutoMirrored.Outlined.Redo, contentDescription = "Redo mask edit")
                    }
                    Button(
                        onClick = onCommit,
                        enabled = snapshot.masks.isNotEmpty(),
                        modifier = Modifier
                            .padding(end = 8.dp)
                            .testTag("occlusion.doneButton"),
                    ) {
                        Text("Done")
                    }
                },
            )
        },
    ) { innerPadding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
                .navigationBarsPadding()
                .imePadding()
                .padding(horizontal = 16.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            // Optional header prompt above occlusion fence
            OutlinedTextField(
                value = snapshot.header,
                onValueChange = { next -> onUpdateSnapshot { it.withHeader(next) } },
                label = { Text("Prompt / title (optional)") },
                singleLine = true,
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("occlusion.headerInput"),
            )

            // Mode & shape tools row
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Row(
                    modifier = Modifier
                        .weight(1f)
                        .testTag("occlusion.modeToggle"),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    ModeTogglePill(
                        label = "Hide All",
                        selected = snapshot.mode == OcclusionMode.HideAll,
                        testTag = "occlusion.mode.hideAll",
                        onClick = { onUpdateSnapshot { it.withMode(OcclusionMode.HideAll) } },
                        modifier = Modifier.weight(1f),
                    )
                    ModeTogglePill(
                        label = "Hide One",
                        selected = snapshot.mode == OcclusionMode.HideOne,
                        testTag = "occlusion.mode.hideOne",
                        onClick = { onUpdateSnapshot { it.withMode(OcclusionMode.HideOne) } },
                        modifier = Modifier.weight(1f),
                    )
                }

                Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    ToolToggleButton(
                        selected = snapshot.activeTool == OcclusionDrawTool.Rect,
                        icon = Icons.Outlined.CropSquare,
                        contentDescription = "Rectangle tool",
                        testTag = "occlusion.tool.rect",
                        onClick = { onUpdateSnapshot { it.withTool(OcclusionDrawTool.Rect) } },
                    )
                    ToolToggleButton(
                        selected = snapshot.activeTool == OcclusionDrawTool.Ellipse,
                        icon = Icons.Outlined.Circle,
                        contentDescription = "Ellipse tool",
                        testTag = "occlusion.tool.ellipse",
                        onClick = { onUpdateSnapshot { it.withTool(OcclusionDrawTool.Ellipse) } },
                    )
                    ToolToggleButton(
                        selected = snapshot.activeTool == OcclusionDrawTool.Select,
                        icon = Icons.Outlined.OpenWith,
                        contentDescription = "Move and resize tool",
                        testTag = "occlusion.tool.select",
                        onClick = { onUpdateSnapshot { it.withTool(OcclusionDrawTool.Select) } },
                    )
                }
            }

            // Interactive normalized 0..1 mask canvas
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .weight(1f),
                contentAlignment = Alignment.Center,
            ) {
                OcclusionMaskCanvas(
                    snapshot = snapshot,
                    imageBitmap = imageBitmap,
                    aspectRatio = imageAspectRatio,
                    onUpdateSnapshot = onUpdateSnapshot,
                )
            }

            // Selected mask inspector: group ID linking, label, delete
            SelectedMaskInspector(
                snapshot = snapshot,
                onUpdateSnapshot = onUpdateSnapshot,
            )
        }
    }
}

@Composable
private fun ModeTogglePill(
    label: String,
    selected: Boolean,
    testTag: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = RemThemeTokens.colors
    Surface(
        onClick = onClick,
        shape = RoundedCornerShape(RemLayout.radiusSm),
        color = if (selected) colors.accentTint else colors.surface,
        border = BorderStroke(1.dp, if (selected) colors.accent else colors.border),
        modifier = modifier
            .height(38.dp)
            .testTag(testTag),
    ) {
        Box(contentAlignment = Alignment.Center, modifier = Modifier.padding(horizontal = 8.dp)) {
            Text(
                text = label,
                style = MaterialTheme.typography.labelMedium,
                fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium,
                color = if (selected) colors.accent else colors.text,
                maxLines = 1,
            )
        }
    }
}

@Composable
private fun ToolToggleButton(
    selected: Boolean,
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    contentDescription: String,
    testTag: String,
    onClick: () -> Unit,
) {
    val colors = RemThemeTokens.colors
    Surface(
        onClick = onClick,
        shape = RoundedCornerShape(RemLayout.radiusSm),
        color = if (selected) colors.accentTint else colors.surface,
        border = BorderStroke(1.dp, if (selected) colors.accent else colors.border),
        modifier = Modifier
            .size(38.dp)
            .testTag(testTag),
    ) {
        Box(contentAlignment = Alignment.Center) {
            Icon(
                imageVector = icon,
                contentDescription = contentDescription,
                tint = if (selected) colors.accent else colors.muted,
                modifier = Modifier.size(20.dp),
            )
        }
    }
}

@Composable
private fun OcclusionMaskCanvas(
    snapshot: OcclusionEditorSnapshot,
    imageBitmap: ImageBitmap?,
    aspectRatio: Float,
    onUpdateSnapshot: ((OcclusionEditorSnapshot) -> OcclusionEditorSnapshot) -> Unit,
) {
    val colors = RemThemeTokens.colors
    val latestSnapshot by rememberUpdatedState(snapshot)
    var canvasSize by remember { mutableStateOf(IntSize.Zero) }
    var draftStart by remember { mutableStateOf<Offset?>(null) }
    var draftEnd by remember { mutableStateOf<Offset?>(null) }
    var dragInteraction by remember { mutableStateOf(DragInteraction.None) }
    var activeMaskIndex by remember { mutableStateOf<Int?>(null) }

    Surface(
        shape = RoundedCornerShape(RemLayout.radiusMd),
        color = colors.surfaceInset,
        border = BorderStroke(1.dp, colors.border),
        modifier = Modifier
            .fillMaxWidth()
            .aspectRatio(aspectRatio)
            .onSizeChanged { canvasSize = it }
            .testTag("occlusion.canvas"),
    ) {
        Box(modifier = Modifier.fillMaxSize()) {
            if (imageBitmap != null) {
                Image(
                    bitmap = imageBitmap,
                    contentDescription = snapshot.alt ?: "Image for occlusion editing",
                    contentScale = ContentScale.FillBounds,
                    modifier = Modifier.fillMaxSize(),
                )
            } else {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .background(colors.bgInset),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        text = "Diagram canvas",
                        style = MaterialTheme.typography.bodyMedium,
                        color = colors.muted,
                    )
                }
            }

            Canvas(
                modifier = Modifier
                    .fillMaxSize()
                    .pointerInput(Unit) {
                        detectTapGestures { offset ->
                            val w = canvasSize.width.toFloat().coerceAtLeast(1f)
                            val h = canvasSize.height.toFloat().coerceAtLeast(1f)
                            val nx = (offset.x / w).toDouble()
                            val ny = (offset.y / h).toDouble()
                            val hitIdx = hitTestMask(latestSnapshot.masks, nx, ny)
                            onUpdateSnapshot { it.selectMask(hitIdx) }
                        }
                    }
                    .pointerInput(Unit) {
                        detectDragGestures(
                            onDragStart = { start ->
                                val w = canvasSize.width.toFloat().coerceAtLeast(1f)
                                val h = canvasSize.height.toFloat().coerceAtLeast(1f)
                                val nx = (start.x / w).toDouble()
                                val ny = (start.y / h).toDouble()
                                val current = latestSnapshot

                                val selectedIdx = current.selectedMaskIndex
                                val selectedMask = selectedIdx?.let { current.masks.getOrNull(it) }
                                if (selectedIdx != null && selectedMask != null && isNearBottomRightHandle(
                                        mask = selectedMask,
                                        point = start,
                                        width = w,
                                        height = h,
                                    )
                                ) {
                                    dragInteraction = DragInteraction.Resizing
                                    activeMaskIndex = selectedIdx
                                    onUpdateSnapshot { it.captureUndoCheckpoint() }
                                } else {
                                    val hitIdx = hitTestMask(current.masks, nx, ny)
                                    if (hitIdx != null && (current.activeTool == OcclusionDrawTool.Select || hitIdx == selectedIdx)) {
                                        dragInteraction = DragInteraction.Moving
                                        activeMaskIndex = hitIdx
                                        onUpdateSnapshot { it.selectMask(hitIdx).captureUndoCheckpoint() }
                                    } else if (current.activeTool != OcclusionDrawTool.Select) {
                                        dragInteraction = DragInteraction.Drawing
                                        draftStart = start
                                        draftEnd = start
                                    } else {
                                        dragInteraction = DragInteraction.None
                                    }
                                }
                            },
                            onDrag = { change, dragAmount ->
                                change.consume()
                                val w = canvasSize.width.toFloat().coerceAtLeast(1f)
                                val h = canvasSize.height.toFloat().coerceAtLeast(1f)
                                when (dragInteraction) {
                                    DragInteraction.Drawing -> {
                                        draftEnd = Offset(
                                            x = change.position.x.coerceIn(0f, w),
                                            y = change.position.y.coerceIn(0f, h),
                                        )
                                    }
                                    DragInteraction.Moving -> {
                                        val idx = activeMaskIndex ?: return@detectDragGestures
                                        val dx = (dragAmount.x / w).toDouble()
                                        val dy = (dragAmount.y / h).toDouble()
                                        onUpdateSnapshot { it.moveMask(idx, dx, dy, recordUndo = false) }
                                    }
                                    DragInteraction.Resizing -> {
                                        val idx = activeMaskIndex ?: return@detectDragGestures
                                        val mask = latestSnapshot.masks.getOrNull(idx) ?: return@detectDragGestures
                                        val newW = mask.w + (dragAmount.x / w).toDouble()
                                        val newH = mask.h + (dragAmount.y / h).toDouble()
                                        onUpdateSnapshot {
                                            it.resizeMask(idx, mask.x, mask.y, newW, newH, recordUndo = false)
                                        }
                                    }
                                    DragInteraction.None -> Unit
                                }
                            },
                            onDragEnd = {
                                if (dragInteraction == DragInteraction.Drawing) {
                                    val s = draftStart
                                    val e = draftEnd
                                    val w = canvasSize.width.toFloat().coerceAtLeast(1f)
                                    val h = canvasSize.height.toFloat().coerceAtLeast(1f)
                                    if (s != null && e != null) {
                                        val shapeType = if (latestSnapshot.activeTool == OcclusionDrawTool.Ellipse) {
                                            OcclusionShapeType.Ellipse
                                        } else {
                                            OcclusionShapeType.Rect
                                        }
                                        onUpdateSnapshot {
                                            it.addMaskFromPoints(
                                                shapeType = shapeType,
                                                x1 = (s.x / w).toDouble(),
                                                y1 = (s.y / h).toDouble(),
                                                x2 = (e.x / w).toDouble(),
                                                y2 = (e.y / h).toDouble(),
                                            )
                                        }
                                    }
                                }
                                draftStart = null
                                draftEnd = null
                                dragInteraction = DragInteraction.None
                                activeMaskIndex = null
                            },
                            onDragCancel = {
                                draftStart = null
                                draftEnd = null
                                dragInteraction = DragInteraction.None
                                activeMaskIndex = null
                            },
                        )
                    },
            ) {
                val width = size.width
                val height = size.height

                // Draw committed masks
                snapshot.masks.forEachIndexed { index, mask ->
                    val isSelected = index == snapshot.selectedMaskIndex
                    val topLeft = Offset((mask.x * width).toFloat(), (mask.y * height).toFloat())
                    val maskSize = Size((mask.w * width).toFloat(), (mask.h * height).toFloat())
                    val fillColor = if (isSelected) {
                        colors.accent.copy(alpha = 0.55f)
                    } else {
                        colors.accent.copy(alpha = 0.34f)
                    }
                    val strokeColor = if (isSelected) colors.onAccent else colors.accent

                    when (mask.type) {
                        OcclusionShapeType.Rect -> {
                            drawRect(color = fillColor, topLeft = topLeft, size = maskSize)
                            drawRect(
                                color = strokeColor,
                                topLeft = topLeft,
                                size = maskSize,
                                style = Stroke(width = if (isSelected) 3.dp.toPx() else 2.dp.toPx()),
                            )
                        }
                        OcclusionShapeType.Ellipse -> {
                            drawOval(color = fillColor, topLeft = topLeft, size = maskSize)
                            drawOval(
                                color = strokeColor,
                                topLeft = topLeft,
                                size = maskSize,
                                style = Stroke(width = if (isSelected) 3.dp.toPx() else 2.dp.toPx()),
                            )
                        }
                    }

                    // Bottom-right resize handle on selected mask
                    if (isSelected) {
                        val handleCenter = Offset(topLeft.x + maskSize.width, topLeft.y + maskSize.height)
                        drawCircle(color = colors.accent, radius = 9.dp.toPx(), center = handleCenter)
                        drawCircle(
                            color = Color.White,
                            radius = 9.dp.toPx(),
                            center = handleCenter,
                            style = Stroke(width = 2.dp.toPx()),
                        )
                    }
                }

                // Draw in-progress shape drag preview
                val start = draftStart
                val end = draftEnd
                if (start != null && end != null) {
                    val left = min(start.x, end.x)
                    val top = min(start.y, end.y)
                    val previewSize = Size(max(1f, kotlin.math.abs(end.x - start.x)), max(1f, kotlin.math.abs(end.y - start.y)))
                    val previewFill = colors.accent.copy(alpha = 0.28f)
                    if (snapshot.activeTool == OcclusionDrawTool.Ellipse) {
                        drawOval(color = previewFill, topLeft = Offset(left, top), size = previewSize)
                        drawOval(
                            color = colors.accent,
                            topLeft = Offset(left, top),
                            size = previewSize,
                            style = Stroke(width = 2.dp.toPx()),
                        )
                    } else {
                        drawRect(color = previewFill, topLeft = Offset(left, top), size = previewSize)
                        drawRect(
                            color = colors.accent,
                            topLeft = Offset(left, top),
                            size = previewSize,
                            style = Stroke(width = 2.dp.toPx()),
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun SelectedMaskInspector(
    snapshot: OcclusionEditorSnapshot,
    onUpdateSnapshot: ((OcclusionEditorSnapshot) -> OcclusionEditorSnapshot) -> Unit,
) {
    val colors = RemThemeTokens.colors
    val selectedIndex = snapshot.selectedMaskIndex
    val selectedMask = snapshot.selectedMask

    Surface(
        shape = RoundedCornerShape(RemLayout.radiusMd),
        color = colors.surface,
        border = BorderStroke(1.dp, colors.border),
        modifier = Modifier
            .fillMaxWidth()
            .testTag("occlusion.inspector"),
    ) {
        if (selectedIndex == null || selectedMask == null) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 14.dp, vertical = 12.dp),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = "Draw masks on the diagram, or tap an existing mask to link groups or delete.",
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.muted,
                )
            }
        } else {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 12.dp, vertical = 10.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = "Mask Group #${selectedMask.id} (${selectedMask.type.wireValue})",
                        style = MaterialTheme.typography.labelLarge,
                        fontWeight = FontWeight.SemiBold,
                        color = colors.text,
                    )
                    TextButton(
                        onClick = { onUpdateSnapshot { it.deleteMask(selectedIndex) } },
                        modifier = Modifier.testTag("occlusion.deleteMaskButton"),
                    ) {
                        Icon(
                            Icons.Outlined.DeleteOutline,
                            contentDescription = "Delete mask",
                            tint = colors.danger,
                            modifier = Modifier.size(18.dp),
                        )
                        Spacer(modifier = Modifier.width(4.dp))
                        Text("Remove", color = colors.danger)
                    }
                }

                // Shared 1-based group ID chips (links multiple shapes under one card ID)
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = "Card ID:",
                        style = MaterialTheme.typography.labelMedium,
                        color = colors.muted,
                    )
                    val groupChoices = (snapshot.distinctGroupIds + snapshot.nextGroupId).distinct().sorted()
                    for (groupId in groupChoices) {
                        val isNew = groupId !in snapshot.distinctGroupIds
                        FilterChip(
                            selected = selectedMask.id == groupId,
                            onClick = { onUpdateSnapshot { it.setMaskGroupId(selectedIndex, groupId) } },
                            label = {
                                Text(if (isNew) "+ #$groupId" else "#$groupId")
                            },
                            modifier = Modifier.testTag("occlusion.groupChip.$groupId"),
                        )
                    }
                }

                OutlinedTextField(
                    value = selectedMask.label.orEmpty(),
                    onValueChange = { label ->
                        onUpdateSnapshot { it.setMaskLabel(selectedIndex, label) }
                    },
                    label = { Text("Mask label / hint (optional)") },
                    singleLine = true,
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(56.dp)
                        .testTag("occlusion.maskLabelInput"),
                )
            }
        }
    }
}

private fun hitTestMask(masks: List<OcclusionMask>, nx: Double, ny: Double): Int? {
    for (i in masks.indices.reversed()) {
        val m = masks[i]
        if (nx >= m.x && nx <= m.x + m.w && ny >= m.y && ny <= m.y + m.h) {
            return i
        }
    }
    return null
}

private fun isNearBottomRightHandle(
    mask: OcclusionMask,
    point: Offset,
    width: Float,
    height: Float,
): Boolean {
    val handleX = ((mask.x + mask.w) * width).toFloat()
    val handleY = ((mask.y + mask.h) * height).toFloat()
    return hypot((point.x - handleX).toDouble(), (point.y - handleY).toDouble()) <= 44.0
}

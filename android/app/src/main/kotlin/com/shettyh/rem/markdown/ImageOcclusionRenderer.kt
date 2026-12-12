package com.shettyh.rem.markdown

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.BrokenImage
import androidx.compose.material.icons.rounded.OpenInFull
import androidx.compose.material.icons.rounded.Visibility
import androidx.compose.material.icons.rounded.VisibilityOff
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import coil3.ImageLoader
import coil3.compose.AsyncImagePainter
import coil3.compose.rememberAsyncImagePainter
import coil3.request.ImageRequest
import com.shettyh.rem.ui.theme.RemColors
import com.shettyh.rem.ui.theme.RemThemeTokens
import kotlin.math.min

/**
 * Interactive `rem-occlusion` v1 Compose renderer with exact container-bound image geometry,
 * animated reveal, shared-`id` multi-mask grouping, tap-to-toggle on revealed side, and
 * spoiler-safe lightbox zoom.
 */
@Composable
fun ImageOcclusionCardView(
    block: OcclusionBlock,
    rawJson: String,
    imageLoader: ImageLoader,
    activeClozeIndex: Int?,
    isRevealed: Boolean,
    onOpenLightbox: (assetHash: String, occlusionJson: String?, isRevealed: Boolean) -> Unit,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val colors = RemThemeTokens.colors
    val hash = block.assetHash

    var peekAll by remember(block.image, activeClozeIndex, isRevealed) { mutableStateOf(false) }
    var toggledIds by remember(block.image, activeClozeIndex, isRevealed) {
        mutableStateOf(emptySet<Int>())
    }

    val hasInactiveMasks = remember(block.masks, activeClozeIndex) {
        activeClozeIndex != null && block.masks.any { it.id != activeClozeIndex }
    }
    val showPeekToggle = activeClozeIndex != null &&
        isRevealed &&
        block.mode == OcclusionMode.HideAll &&
        hasInactiveMasks

    if (hash == null) {
        MissingDiagramPlaceholder(
            title = block.alt ?: "Invalid image occlusion asset",
            subtitle = block.image,
            modifier = modifier,
        )
        return
    }

    val request = remember(hash) {
        ImageRequest.Builder(context)
            .data(RemAssetImageRequest(hash))
            .build()
    }
    val painter = rememberAsyncImagePainter(model = request, imageLoader = imageLoader)
    val painterState by painter.state.collectAsState()

    val activeFillAlpha by animateFloatAsState(
        targetValue = if (isRevealed) 0f else 1f,
        animationSpec = tween(durationMillis = 200),
        label = "occlusionActiveRevealAlpha",
    )

    Column(
        modifier = modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        val shape = RoundedCornerShape(12.dp)
        when (val state = painterState) {
            is AsyncImagePainter.State.Success -> {
                val intrinsic = painter.intrinsicSize
                val aspectRatio = if (intrinsic.width > 0f && intrinsic.height > 0f &&
                    intrinsic.width.isFinite() && intrinsic.height.isFinite()
                ) {
                    (intrinsic.width / intrinsic.height).coerceIn(0.25f, 4f)
                } else {
                    1.5f
                }

                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .semantics {
                            contentDescription = block.alt ?: "Image occlusion diagram"
                        },
                    contentAlignment = Alignment.Center,
                ) {
                    Box(
                        modifier = Modifier
                            .heightIn(max = 380.dp)
                            .aspectRatio(aspectRatio, matchHeightConstraintsFirst = false)
                            .clip(shape)
                            .border(1.dp, colors.border, shape)
                            .pointerInput(block, activeClozeIndex, isRevealed, toggledIds) {
                                detectTapGestures { offset ->
                                    if (isRevealed && activeClozeIndex != null && size.width > 0 && size.height > 0) {
                                        val nx = offset.x.toDouble() / size.width.toDouble()
                                        val ny = offset.y.toDouble() / size.height.toDouble()
                                        val hitMask = block.masks.lastOrNull { m ->
                                            nx in m.x..(m.x + m.w) && ny in m.y..(m.y + m.h)
                                        }
                                        if (hitMask != null) {
                                            toggledIds = if (hitMask.id in toggledIds) {
                                                toggledIds - hitMask.id
                                            } else {
                                                toggledIds + hitMask.id
                                            }
                                            return@detectTapGestures
                                        }
                                    }
                                    onOpenLightbox(hash, rawJson, isRevealed)
                                }
                            },
                    ) {
                        Image(
                            painter = painter,
                            contentDescription = block.alt ?: "Image occlusion diagram",
                            contentScale = ContentScale.FillBounds,
                            modifier = Modifier.fillMaxSize(),
                        )

                        OcclusionMasksCanvas(
                            block = block,
                            activeClozeIndex = activeClozeIndex,
                            isRevealed = isRevealed,
                            activeFillAlpha = activeFillAlpha,
                            peekAll = peekAll,
                            toggledIds = toggledIds,
                            colors = colors,
                            modifier = Modifier.fillMaxSize(),
                        )

                        // Lightbox expand button (spoiler-safe)
                        Box(
                            modifier = Modifier
                                .align(Alignment.BottomEnd)
                                .padding(8.dp)
                                .size(30.dp)
                                .clip(CircleShape)
                                .background(Color.Black.copy(alpha = 0.58f))
                                .clickable { onOpenLightbox(hash, rawJson, isRevealed) }
                                .semantics { contentDescription = "Expand diagram" },
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.OpenInFull,
                                contentDescription = null,
                                tint = Color.White,
                                modifier = Modifier.size(15.dp),
                            )
                        }
                    }
                }
            }

            is AsyncImagePainter.State.Error -> {
                MissingDiagramPlaceholder(
                    title = block.alt ?: "Diagram not downloaded yet",
                    subtitle = "asset:${hash.take(12)}… · sync online to cache offline",
                )
            }

            else -> {
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .heightIn(min = 110.dp)
                        .clip(shape)
                        .background(colors.bgInset)
                        .border(1.dp, colors.border, shape),
                    contentAlignment = Alignment.Center,
                ) {
                    CircularProgressIndicator(
                        color = colors.accent,
                        strokeWidth = 2.dp,
                        modifier = Modifier.size(24.dp),
                    )
                }
            }
        }

        if (showPeekToggle) {
            Row(
                modifier = Modifier
                    .clip(RoundedCornerShape(50))
                    .background(colors.accentTint)
                    .clickable {
                        peekAll = !peekAll
                        toggledIds = emptySet()
                    }
                    .padding(horizontal = 12.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Icon(
                    imageVector = if (peekAll) Icons.Rounded.VisibilityOff else Icons.Rounded.Visibility,
                    contentDescription = null,
                    tint = colors.accent,
                    modifier = Modifier.size(15.dp),
                )
                Text(
                    text = if (peekAll) "Hide other masks" else "Show all masks",
                    style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.accent,
                )
            }
        }
    }
}

@Composable
internal fun OcclusionMasksCanvas(
    block: OcclusionBlock,
    activeClozeIndex: Int?,
    isRevealed: Boolean,
    activeFillAlpha: Float,
    peekAll: Boolean,
    toggledIds: Set<Int>,
    colors: RemColors,
    modifier: Modifier = Modifier,
) {
    Canvas(modifier = modifier) {
        drawOcclusionMasks(
            block = block,
            activeClozeIndex = activeClozeIndex,
            isRevealed = isRevealed,
            activeFillAlpha = activeFillAlpha,
            peekAll = peekAll,
            toggledIds = toggledIds,
            colors = colors,
        )
    }
}

internal fun DrawScope.drawOcclusionMasks(
    block: OcclusionBlock,
    activeClozeIndex: Int?,
    isRevealed: Boolean,
    activeFillAlpha: Float,
    peekAll: Boolean,
    toggledIds: Set<Int>,
    colors: RemColors,
) {
    for (mask in block.masks) {
        val left = (mask.x * size.width).toFloat()
        val top = (mask.y * size.height).toFloat()
        val width = (mask.w * size.width).toFloat()
        val height = (mask.h * size.height).toFloat()
        val topLeft = Offset(left, top)
        val maskSize = Size(width, height)
        val cornerRadius = min(width, height) * 0.08f

        if (activeClozeIndex != null) {
            val isActive = mask.id == activeClozeIndex
            val userToggled = isRevealed && (mask.id in toggledIds)

            if (isActive) {
                val effectivelyRevealed = if (userToggled) !isRevealed else isRevealed
                val fillAlpha = if (userToggled) {
                    if (effectivelyRevealed) 0f else 1f
                } else {
                    activeFillAlpha
                }
                if (fillAlpha > 0.01f) {
                    drawMaskFill(mask.type, colors.accent.copy(alpha = fillAlpha), topLeft, maskSize, cornerRadius)
                }
                val strokeColor = if (effectivelyRevealed) colors.accent else Color.White
                val strokeWidth = if (effectivelyRevealed) 2.2.dp.toPx() else 1.5.dp.toPx()
                drawMaskStroke(mask.type, strokeColor, topLeft, maskSize, cornerRadius, Stroke(width = strokeWidth))

                if (!effectivelyRevealed && min(width, height) >= 18.dp.toPx()) {
                    drawCenteredBadgeText(
                        text = "?",
                        center = Offset(left + width / 2f, top + height / 2f),
                        textSizePx = min(14.dp.toPx(), min(width, height) * 0.55f),
                        textColor = android.graphics.Color.WHITE,
                    )
                }
            } else if (block.mode == OcclusionMode.HideAll) {
                val hiddenByDefault = !(isRevealed && peekAll)
                val effectivelyHidden = if (userToggled) !hiddenByDefault else hiddenByDefault
                if (effectivelyHidden) {
                    drawMaskFill(mask.type, colors.borderStrong, topLeft, maskSize, cornerRadius)
                    drawMaskStroke(
                        mask.type,
                        Color.White.copy(alpha = 0.85f),
                        topLeft,
                        maskSize,
                        cornerRadius,
                        Stroke(width = 1.2.dp.toPx()),
                    )
                } else {
                    drawMaskStroke(
                        mask.type,
                        colors.muted.copy(alpha = 0.75f),
                        topLeft,
                        maskSize,
                        cornerRadius,
                        Stroke(
                            width = 1.5.dp.toPx(),
                            pathEffect = PathEffect.dashPathEffect(
                                floatArrayOf(4.dp.toPx(), 3.dp.toPx()),
                                0f,
                            ),
                        ),
                    )
                }
            }
        } else {
            // Preview mode (no active cloze index): translucent masks with ID badges
            drawMaskFill(mask.type, colors.accent.copy(alpha = 0.32f), topLeft, maskSize, cornerRadius)
            drawMaskStroke(
                mask.type,
                colors.accent,
                topLeft,
                maskSize,
                cornerRadius,
                Stroke(width = 1.8.dp.toPx()),
            )
            val badgeRadius = 9.dp.toPx()
            val badgeCenter = Offset(
                x = (left + badgeRadius + 2.dp.toPx()).coerceIn(badgeRadius, size.width - badgeRadius),
                y = (top + badgeRadius + 2.dp.toPx()).coerceIn(badgeRadius, size.height - badgeRadius),
            )
            drawCircle(color = colors.accent, radius = badgeRadius, center = badgeCenter)
            drawCircle(
                color = colors.bg,
                radius = badgeRadius,
                center = badgeCenter,
                style = Stroke(width = 1.5.dp.toPx()),
            )
            drawCenteredBadgeText(
                text = mask.id.toString(),
                center = badgeCenter,
                textSizePx = 10.dp.toPx(),
                textColor = android.graphics.Color.WHITE,
            )
        }
    }
}

private fun DrawScope.drawMaskFill(
    type: OcclusionShapeType,
    color: Color,
    topLeft: Offset,
    maskSize: Size,
    cornerRadius: Float,
) {
    when (type) {
        OcclusionShapeType.Rect -> drawRoundRect(
            color = color,
            topLeft = topLeft,
            size = maskSize,
            cornerRadius = CornerRadius(min(cornerRadius, 6.dp.toPx())),
        )

        OcclusionShapeType.Ellipse -> drawOval(
            color = color,
            topLeft = topLeft,
            size = maskSize,
        )
    }
}

private fun DrawScope.drawMaskStroke(
    type: OcclusionShapeType,
    color: Color,
    topLeft: Offset,
    maskSize: Size,
    cornerRadius: Float,
    style: Stroke,
) {
    when (type) {
        OcclusionShapeType.Rect -> drawRoundRect(
            color = color,
            topLeft = topLeft,
            size = maskSize,
            cornerRadius = CornerRadius(min(cornerRadius, 6.dp.toPx())),
            style = style,
        )

        OcclusionShapeType.Ellipse -> drawOval(
            color = color,
            topLeft = topLeft,
            size = maskSize,
            style = style,
        )
    }
}

private fun DrawScope.drawCenteredBadgeText(
    text: String,
    center: Offset,
    textSizePx: Float,
    textColor: Int,
) {
    val paint = android.graphics.Paint().apply {
        color = textColor
        textSize = textSizePx
        isAntiAlias = true
        isFakeBoldText = true
        textAlign = android.graphics.Paint.Align.CENTER
    }
    val baselineOffset = -(paint.descent() + paint.ascent()) / 2f
    drawContext.canvas.nativeCanvas.drawText(text, center.x, center.y + baselineOffset, paint)
}

@Composable
internal fun MissingDiagramPlaceholder(
    title: String,
    subtitle: String,
    modifier: Modifier = Modifier,
) {
    val colors = RemThemeTokens.colors
    val shape = RoundedCornerShape(10.dp)
    Row(
        modifier = modifier
            .fillMaxWidth()
            .clip(shape)
            .background(colors.bgInset)
            .border(1.dp, colors.border, shape)
            .padding(12.dp),
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(
            imageVector = Icons.Rounded.BrokenImage,
            contentDescription = null,
            tint = colors.muted,
            modifier = Modifier.size(20.dp),
        )
        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(
                text = title,
                style = MaterialTheme.typography.bodySmall.copy(fontWeight = FontWeight.Medium),
                color = colors.text,
            )
            Text(
                text = subtitle,
                style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                color = colors.muted,
            )
        }
    }
}

package com.shettyh.rem.markdown

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import coil3.ImageLoader
import coil3.compose.AsyncImagePainter
import coil3.compose.rememberAsyncImagePainter
import coil3.request.ImageRequest
import com.shettyh.rem.ui.theme.RemDarkColors
import com.shettyh.rem.ui.theme.RemThemeTokens

/**
 * Full-screen pinch-to-zoom & pan lightbox viewer (`detectTransformGestures` + double-tap zoom)
 * that remains spoiler-safe for occluded cards by rendering `rem-occlusion` masks inside the
 * same transformed layer respecting [isRevealed] and [clozeIndex].
 */
@Composable
fun RemImageLightboxDialog(
    assetHash: String,
    occlusionJson: String?,
    isRevealed: Boolean,
    clozeIndex: Int?,
    imageLoader: ImageLoader,
    onDismiss: () -> Unit,
) {
    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(
            usePlatformDefaultWidth = false,
            dismissOnBackPress = true,
            dismissOnClickOutside = false,
        ),
    ) {
        RemImageLightboxContent(
            assetHash = assetHash,
            occlusionJson = occlusionJson,
            isRevealed = isRevealed,
            clozeIndex = clozeIndex,
            imageLoader = imageLoader,
            onDismiss = onDismiss,
        )
    }
}

@Composable
fun RemImageLightboxContent(
    assetHash: String,
    occlusionJson: String?,
    isRevealed: Boolean,
    clozeIndex: Int?,
    imageLoader: ImageLoader,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val occlusionBlock = remember(occlusionJson) {
        occlusionJson?.let { OcclusionParser.parseJson(it) }
    }

    var scale by remember(assetHash, occlusionJson) { mutableFloatStateOf(1f) }
    var offset by remember(assetHash, occlusionJson) { mutableStateOf(Offset.Zero) }

    val request = remember(assetHash) {
        ImageRequest.Builder(context)
            .data(RemAssetImageRequest(assetHash))
            .build()
    }
    val painter = rememberAsyncImagePainter(model = request, imageLoader = imageLoader)
    val painterState by painter.state.collectAsState()

    Box(
        modifier = modifier
            .fillMaxSize()
            .background(Color.Black.copy(alpha = 0.94f))
            .pointerInput(assetHash) {
                detectTransformGestures { _, pan, zoom, _ ->
                    val nextScale = (scale * zoom).coerceIn(1f, 5f)
                    scale = nextScale
                    offset = if (nextScale <= 1.01f) {
                        Offset.Zero
                    } else {
                        val maxOffsetX = (size.width * (nextScale - 1f)) / 2f
                        val maxOffsetY = (size.height * (nextScale - 1f)) / 2f
                        Offset(
                            x = (offset.x + pan.x).coerceIn(-maxOffsetX, maxOffsetX),
                            y = (offset.y + pan.y).coerceIn(-maxOffsetY, maxOffsetY),
                        )
                    }
                }
            }
            .pointerInput(assetHash) {
                detectTapGestures(
                    onDoubleTap = {
                        if (scale > 1.25f) {
                            scale = 1f
                            offset = Offset.Zero
                        } else {
                            scale = 2.5f
                        }
                    },
                )
            },
        contentAlignment = Alignment.Center,
    ) {
        when (painterState) {
            is AsyncImagePainter.State.Success -> {
                val intrinsic = painter.intrinsicSize
                val aspectRatio = if (intrinsic.width > 0f && intrinsic.height > 0f &&
                    intrinsic.width.isFinite() && intrinsic.height.isFinite()
                ) {
                    (intrinsic.width / intrinsic.height).coerceIn(0.2f, 5f)
                } else {
                    1.5f
                }

                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(16.dp)
                        .graphicsLayer {
                            scaleX = scale
                            scaleY = scale
                            translationX = offset.x
                            translationY = offset.y
                        },
                    contentAlignment = Alignment.Center,
                ) {
                    Box(
                        modifier = Modifier
                            .aspectRatio(aspectRatio),
                    ) {
                        Image(
                            painter = painter,
                            contentDescription = occlusionBlock?.alt ?: "Zoomed image",
                            contentScale = ContentScale.FillBounds,
                            modifier = Modifier.fillMaxSize(),
                        )
                        if (occlusionBlock != null) {
                            OcclusionMasksCanvas(
                                block = occlusionBlock,
                                activeClozeIndex = clozeIndex,
                                isRevealed = isRevealed,
                                activeFillAlpha = if (isRevealed) 0f else 1f,
                                peekAll = false,
                                toggledIds = emptySet(),
                                colors = RemDarkColors,
                                modifier = Modifier.fillMaxSize(),
                            )
                        }
                    }
                }
            }

            is AsyncImagePainter.State.Error -> {
                MissingDiagramPlaceholder(
                    title = occlusionBlock?.alt ?: "Image unavailable offline",
                    subtitle = "asset:${assetHash.take(12)}…",
                    modifier = Modifier.padding(24.dp),
                )
            }

            else -> {
                CircularProgressIndicator(
                    color = RemThemeTokens.colors.accent,
                    modifier = Modifier.size(32.dp),
                )
            }
        }

        IconButton(
            onClick = onDismiss,
            modifier = Modifier
                .align(Alignment.TopEnd)
                .statusBarsPadding()
                .padding(16.dp)
                .size(48.dp)
                .clip(CircleShape)
                .background(Color.White.copy(alpha = 0.14f))
                .semantics { contentDescription = "Close lightbox" },
        ) {
            Icon(
                imageVector = Icons.Rounded.Close,
                contentDescription = "Close lightbox",
                tint = Color.White,
            )
        }
    }
}

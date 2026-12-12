package com.shettyh.rem.ui.components

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.shettyh.rem.ui.theme.RemLayout
import com.shettyh.rem.ui.theme.RemThemeTokens
import kotlinx.coroutines.delay
import java.util.concurrent.atomic.AtomicLong

data class RemToastMessage(
    val id: Long,
    val text: String,
    val isError: Boolean = false,
    val durationMs: Long = 2800L,
)

@Stable
class RemToastState {
    private val nextId = AtomicLong(1L)
    var current by mutableStateOf<RemToastMessage?>(null)
        private set

    fun show(text: String, isError: Boolean = false, durationMs: Long = 2800L) {
        current = RemToastMessage(
            id = nextId.getAndIncrement(),
            text = text,
            isError = isError,
            durationMs = durationMs,
        )
    }

    fun dismiss() {
        current = null
    }
}

@Composable
fun rememberRemToastState(): RemToastState = remember { RemToastState() }

@Composable
fun RemToastHost(
    state: RemToastState,
    modifier: Modifier = Modifier,
) {
    val toast = state.current
    LaunchedEffect(toast?.id) {
        if (toast != null) {
            delay(toast.durationMs)
            if (state.current?.id == toast.id) {
                state.dismiss()
            }
        }
    }

    val colors = RemThemeTokens.colors
    Box(
        modifier = modifier.fillMaxWidth(),
        contentAlignment = Alignment.BottomCenter,
    ) {
        AnimatedVisibility(
            visible = toast != null,
            enter = fadeIn() + slideInVertically { it / 2 },
            exit = fadeOut() + slideOutVertically { it / 2 },
        ) {
            val active = toast ?: return@AnimatedVisibility
            Surface(
                modifier = Modifier
                    .widthIn(max = 480.dp)
                    .padding(horizontal = 16.dp, vertical = 12.dp)
                    .semantics { liveRegion = LiveRegionMode.Polite },
                shape = RoundedCornerShape(RemLayout.radiusMd),
                color = colors.surface,
                contentColor = if (active.isError) colors.again else colors.text,
                tonalElevation = 0.dp,
                border = BorderStroke(
                    width = RemLayout.hairline,
                    color = if (active.isError) {
                        colors.again.copy(alpha = 0.45f)
                    } else {
                        colors.border.copy(alpha = if (colors.isDark) 0.72f else 0.65f)
                    },
                ),
                shadowElevation = 4.dp,
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(
                        imageVector = if (active.isError) {
                            Icons.Outlined.ErrorOutline
                        } else {
                            Icons.Outlined.CheckCircle
                        },
                        contentDescription = null,
                        tint = if (active.isError) colors.again else colors.good,
                    )
                    Spacer(modifier = Modifier.width(8.dp))
                    Text(
                        text = active.text,
                        style = MaterialTheme.typography.bodyMedium,
                    )
                }
            }
        }
    }
}

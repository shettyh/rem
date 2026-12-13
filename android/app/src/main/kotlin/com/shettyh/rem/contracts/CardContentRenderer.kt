package com.shettyh.rem.contracts

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.sp
import com.shettyh.rem.ui.theme.RemThemeTokens

/**
 * Rich Markdown / Cloze / Furigana / LaTeX Math / Media / Image Occlusion renderer contract
 * implemented by `t2-android-markdown` and consumed by Review, Quick Capture Preview, and Decks.
 */
interface CardContentRenderer {
    @Composable
    fun Render(
        markdown: String,
        isRevealed: Boolean,
        clozeIndex: Int?,
        textScale: Float,
        modifier: Modifier,
        onOpenImageLightbox: (assetHash: String, occlusionJson: String?, isRevealed: Boolean) -> Unit,
    )
}

/**
 * Minimal plain-text fallback used by unit tests and previews prior to full markdown wiring.
 */
object PlainTextCardContentRenderer : CardContentRenderer {
    @Composable
    override fun Render(
        markdown: String,
        isRevealed: Boolean,
        clozeIndex: Int?,
        textScale: Float,
        modifier: Modifier,
        onOpenImageLightbox: (assetHash: String, occlusionJson: String?, isRevealed: Boolean) -> Unit,
    ) {
        val colors = RemThemeTokens.colors
        Text(
            text = markdown,
            style = MaterialTheme.typography.bodyLarge.copy(
                fontSize = (16f * textScale).sp,
                lineHeight = (24f * textScale).sp,
            ),
            color = colors.text,
            modifier = modifier,
        )
    }
}

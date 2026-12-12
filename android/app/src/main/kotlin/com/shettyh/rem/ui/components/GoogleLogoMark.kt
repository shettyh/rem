package com.shettyh.rem.ui.components

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

/**
 * 4-color vector Google "G" mark matching `ios/RemApp/Theme/RemTokens.swift`.
 */
@Composable
fun GoogleLogoMark(
    modifier: Modifier = Modifier,
    size: Dp = 18.dp,
) {
    Canvas(modifier = modifier.size(size)) {
        val factor = minOf(this.size.width, this.size.height) / 24f
        scale(scaleX = factor, scaleY = factor, pivot = androidx.compose.ui.geometry.Offset.Zero) {
            val blue = Path().apply {
                moveTo(23.49f, 12.27f)
                cubicTo(23.49f, 11.48f, 23.42f, 10.72f, 23.29f, 10.0f)
                lineTo(12.0f, 10.0f)
                lineTo(12.0f, 14.3f)
                lineTo(18.45f, 14.3f)
                cubicTo(18.17f, 15.8f, 17.32f, 17.07f, 16.06f, 17.92f)
                lineTo(16.06f, 20.92f)
                lineTo(19.93f, 20.92f)
                cubicTo(22.19f, 18.84f, 23.49f, 15.77f, 23.49f, 12.27f)
                close()
            }
            drawPath(blue, Color(0xFF4285F4))

            val green = Path().apply {
                moveTo(12.0f, 24.0f)
                cubicTo(15.24f, 24.0f, 17.95f, 22.93f, 19.93f, 21.09f)
                lineTo(16.06f, 18.09f)
                cubicTo(14.99f, 18.81f, 13.62f, 19.24f, 12.0f, 19.24f)
                cubicTo(8.88f, 19.24f, 6.23f, 17.13f, 5.28f, 14.29f)
                lineTo(1.28f, 14.29f)
                lineTo(1.28f, 17.39f)
                cubicTo(3.25f, 21.31f, 7.31f, 24.0f, 12.0f, 24.0f)
                close()
            }
            drawPath(green, Color(0xFF34A853))

            val yellow = Path().apply {
                moveTo(5.28f, 14.29f)
                cubicTo(5.04f, 13.57f, 4.9f, 12.8f, 4.9f, 12.0f)
                cubicTo(4.9f, 11.2f, 5.04f, 10.43f, 5.28f, 9.71f)
                lineTo(5.28f, 6.61f)
                lineTo(1.28f, 6.61f)
                cubicTo(0.46f, 8.24f, 0.0f, 10.06f, 0.0f, 12.0f)
                cubicTo(0.0f, 13.94f, 0.46f, 15.76f, 1.28f, 17.39f)
                close()
            }
            drawPath(yellow, Color(0xFFFBBC05))

            val red = Path().apply {
                moveTo(12.0f, 4.76f)
                cubicTo(13.76f, 4.76f, 15.34f, 5.37f, 16.59f, 6.55f)
                lineTo(20.02f, 3.12f)
                cubicTo(17.95f, 1.19f, 15.24f, 0.0f, 12.0f, 0.0f)
                cubicTo(7.31f, 0.0f, 3.25f, 2.69f, 1.28f, 6.61f)
                lineTo(5.28f, 9.71f)
                cubicTo(6.23f, 6.87f, 8.88f, 4.76f, 12.0f, 4.76f)
                close()
            }
            drawPath(red, Color(0xFFEA4335))
        }
    }
}

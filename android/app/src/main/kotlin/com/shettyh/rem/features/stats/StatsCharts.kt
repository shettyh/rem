package com.shettyh.rem.features.stats

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.shettyh.rem.ffi.GradeModel
import com.shettyh.rem.ui.theme.RemThemeTokens
import com.shettyh.rem.ui.theme.tabularNums
import kotlin.math.max

/**
 * Custom Quiet Paper Jetpack Compose Canvas bar chart for `StatsDto.dailyActivity`.
 * Supports tap/drag scrubbing to inspect individual days and provides TalkBack summaries.
 */
@Composable
fun DailyActivityBarChart(
    points: List<ActivityChartPoint>,
    range: StatsRange,
    totalReviews: UInt,
    activeDays: UInt,
    selectedIndex: Int?,
    onSelectIndex: (Int?) -> Unit,
    modifier: Modifier = Modifier,
    chartHeight: Dp = 140.dp,
) {
    val colors = RemThemeTokens.colors
    val currentSelectedIndex by rememberUpdatedState(selectedIndex)
    val currentOnSelectIndex by rememberUpdatedState(onSelectIndex)
    val maxCount = points.maxOfOrNull { it.count } ?: 0
    val yUpperBound = max(4, maxCount)
    val midValue = yUpperBound / 2
    val description = StatsFormatter.buildActivityChartDescription(
        points = points,
        range = range,
        totalReviews = totalReviews,
        activeDays = activeDays,
    )
    val tickIndices = StatsFormatter.xAxisTickIndices(points.size, range)

    Column(
        modifier = modifier
            .fillMaxWidth()
            .testTag("stats.dailyActivityChart")
            .semantics(mergeDescendants = true) {
                contentDescription = description
            },
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .height(chartHeight),
            verticalAlignment = Alignment.Bottom,
        ) {
            // Y-axis ticks
            Column(
                modifier = Modifier
                    .width(30.dp)
                    .fillMaxHeight(),
                verticalArrangement = Arrangement.SpaceBetween,
                horizontalAlignment = Alignment.End,
            ) {
                Text(
                    text = yUpperBound.toString(),
                    style = MaterialTheme.typography.labelSmall.tabularNums(),
                    color = colors.faint,
                )
                Text(
                    text = midValue.toString(),
                    style = MaterialTheme.typography.labelSmall.tabularNums(),
                    color = colors.faint,
                )
                Text(
                    text = "0",
                    style = MaterialTheme.typography.labelSmall.tabularNums(),
                    color = colors.faint,
                )
            }

            Spacer(modifier = Modifier.width(8.dp))

            Canvas(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxHeight()
                    .testTag("stats.dailyActivityChart.canvas")
                    .pointerInput(points.size) {
                        if (points.isEmpty()) return@pointerInput
                        detectTapGestures { offset ->
                            val idx = xToBarIndex(offset.x, size.width.toFloat(), points.size)
                            currentOnSelectIndex(if (currentSelectedIndex == idx) null else idx)
                        }
                    }
                    .pointerInput(points.size) {
                        if (points.isEmpty()) return@pointerInput
                        detectHorizontalDragGestures(
                            onDragEnd = { currentOnSelectIndex(null) },
                            onDragCancel = { currentOnSelectIndex(null) },
                            onHorizontalDrag = { change, _ ->
                                val idx = xToBarIndex(
                                    x = change.position.x,
                                    width = size.width.toFloat(),
                                    count = points.size,
                                )
                                currentOnSelectIndex(idx)
                            },
                        )
                    },
            ) {
                val topPad = 6.dp.toPx()
                val bottomPad = 2.dp.toPx()
                val plotHeight = (size.height - topPad - bottomPad).coerceAtLeast(1f)

                // Horizontal grid lines (top, mid, baseline)
                val gridYs = listOf(topPad, topPad + plotHeight / 2f, topPad + plotHeight)
                gridYs.forEach { y ->
                    drawLine(
                        color = colors.border,
                        start = Offset(0f, y),
                        end = Offset(size.width, y),
                        strokeWidth = 0.75.dp.toPx(),
                    )
                }

                if (points.isEmpty()) return@Canvas

                val slotWidth = size.width / points.size
                val gap = (slotWidth * 0.22f).coerceIn(1.dp.toPx(), 6.dp.toPx())
                val barWidth = (slotWidth - gap).coerceAtLeast(1.5.dp.toPx())
                val corner = CornerRadius(3.dp.toPx(), 3.dp.toPx())

                // Dashed guide line for selected bar
                if (selectedIndex != null && selectedIndex in points.indices) {
                    val centerX = selectedIndex * slotWidth + slotWidth / 2f
                    drawLine(
                        color = colors.accent.copy(alpha = 0.35f),
                        start = Offset(centerX, topPad),
                        end = Offset(centerX, topPad + plotHeight),
                        strokeWidth = 1.dp.toPx(),
                        pathEffect = PathEffect.dashPathEffect(floatArrayOf(6f, 6f), 0f),
                    )
                }

                points.forEachIndexed { index, point ->
                    if (point.count <= 0) return@forEachIndexed
                    val heightFraction = (point.count.toFloat() / yUpperBound.toFloat()).coerceIn(0f, 1f)
                    val barHeight = (plotHeight * heightFraction).coerceAtLeast(2.dp.toPx())
                    val left = index * slotWidth + (slotWidth - barWidth) / 2f
                    val top = topPad + plotHeight - barHeight
                    val barColor = if (selectedIndex == null || selectedIndex == index) {
                        colors.accent
                    } else {
                        colors.accent.copy(alpha = 0.30f)
                    }
                    drawRoundRect(
                        color = barColor,
                        topLeft = Offset(left, top),
                        size = Size(barWidth, barHeight),
                        cornerRadius = corner,
                    )
                }
            }
        }

        if (tickIndices.isNotEmpty()) {
            Spacer(modifier = Modifier.height(6.dp))
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Spacer(modifier = Modifier.width(38.dp))
                Row(
                    modifier = Modifier.weight(1f),
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    tickIndices.forEach { idx ->
                        Text(
                            text = points[idx].shortLabel,
                            style = MaterialTheme.typography.labelSmall,
                            color = colors.faint,
                            maxLines = 1,
                            overflow = TextOverflow.Clip,
                        )
                    }
                }
            }
        }
    }
}

/**
 * Custom Quiet Paper Jetpack Compose Canvas chart for `StatsDto.upcoming7d` due-load forecast.
 * Highlights Today in full accent, shows counts above bars, and supports tap/drag inspection.
 */
@Composable
fun UpcomingForecastBarChart(
    points: List<ForecastChartPoint>,
    selectedIndex: Int?,
    onSelectIndex: (Int?) -> Unit,
    modifier: Modifier = Modifier,
    chartHeight: Dp = 136.dp,
) {
    val colors = RemThemeTokens.colors
    val currentSelectedIndex by rememberUpdatedState(selectedIndex)
    val currentOnSelectIndex by rememberUpdatedState(onSelectIndex)
    val maxCount = points.maxOfOrNull { it.count } ?: 0
    val yUpperBound = max(4, maxCount + max(1, maxCount / 4))
    val description = StatsFormatter.buildForecastChartDescription(points)

    Column(
        modifier = modifier
            .fillMaxWidth()
            .testTag("stats.upcomingForecastChart")
            .semantics(mergeDescendants = true) {
                contentDescription = description
            },
    ) {
        // Count annotations row aligned with bars
        if (points.isNotEmpty()) {
            Row(modifier = Modifier.fillMaxWidth()) {
                Spacer(modifier = Modifier.width(38.dp))
                Row(modifier = Modifier.weight(1f)) {
                    points.forEachIndexed { idx, point ->
                        val showCount = point.count > 0 || selectedIndex == idx
                        val highlight = selectedIndex == idx || (selectedIndex == null && point.isToday)
                        Text(
                            text = if (showCount) point.count.toString() else "",
                            style = MaterialTheme.typography.labelSmall
                                .copy(fontWeight = FontWeight.SemiBold)
                                .tabularNums(),
                            color = if (highlight) colors.accent else colors.muted,
                            textAlign = TextAlign.Center,
                            maxLines = 1,
                            modifier = Modifier.weight(1f),
                        )
                    }
                }
            }
            Spacer(modifier = Modifier.height(4.dp))
        }

        Row(
            modifier = Modifier
                .fillMaxWidth()
                .height(chartHeight),
            verticalAlignment = Alignment.Bottom,
        ) {
            Column(
                modifier = Modifier
                    .width(30.dp)
                    .fillMaxHeight(),
                verticalArrangement = Arrangement.SpaceBetween,
                horizontalAlignment = Alignment.End,
            ) {
                Text(
                    text = yUpperBound.toString(),
                    style = MaterialTheme.typography.labelSmall.tabularNums(),
                    color = colors.faint,
                )
                Text(
                    text = (yUpperBound / 2).toString(),
                    style = MaterialTheme.typography.labelSmall.tabularNums(),
                    color = colors.faint,
                )
                Text(
                    text = "0",
                    style = MaterialTheme.typography.labelSmall.tabularNums(),
                    color = colors.faint,
                )
            }

            Spacer(modifier = Modifier.width(8.dp))

            Canvas(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxHeight()
                    .testTag("stats.upcomingForecastChart.canvas")
                    .pointerInput(points.size) {
                        if (points.isEmpty()) return@pointerInput
                        detectTapGestures { offset ->
                            val idx = xToBarIndex(offset.x, size.width.toFloat(), points.size)
                            currentOnSelectIndex(if (currentSelectedIndex == idx) null else idx)
                        }
                    }
                    .pointerInput(points.size) {
                        if (points.isEmpty()) return@pointerInput
                        detectHorizontalDragGestures(
                            onDragEnd = { currentOnSelectIndex(null) },
                            onDragCancel = { currentOnSelectIndex(null) },
                            onHorizontalDrag = { change, _ ->
                                val idx = xToBarIndex(
                                    x = change.position.x,
                                    width = size.width.toFloat(),
                                    count = points.size,
                                )
                                currentOnSelectIndex(idx)
                            },
                        )
                    },
            ) {
                val topPad = 4.dp.toPx()
                val bottomPad = 2.dp.toPx()
                val plotHeight = (size.height - topPad - bottomPad).coerceAtLeast(1f)

                listOf(topPad, topPad + plotHeight / 2f, topPad + plotHeight).forEach { y ->
                    drawLine(
                        color = colors.border,
                        start = Offset(0f, y),
                        end = Offset(size.width, y),
                        strokeWidth = 0.75.dp.toPx(),
                    )
                }

                if (points.isEmpty()) return@Canvas

                val slotWidth = size.width / points.size
                val barWidth = (slotWidth * 0.56f).coerceIn(6.dp.toPx(), 28.dp.toPx())
                val corner = CornerRadius(5.dp.toPx(), 5.dp.toPx())

                points.forEachIndexed { index, point ->
                    val left = index * slotWidth + (slotWidth - barWidth) / 2f
                    val barHeight = if (point.count == 0) {
                        2.dp.toPx()
                    } else {
                        val fraction = (point.count.toFloat() / yUpperBound.toFloat()).coerceIn(0f, 1f)
                        (plotHeight * fraction).coerceAtLeast(4.dp.toPx())
                    }
                    val top = topPad + plotHeight - barHeight
                    val barColor = forecastBarColor(
                        point = point,
                        index = index,
                        selectedIndex = selectedIndex,
                        accent = colors.accent,
                        border = colors.border,
                    )
                    drawRoundRect(
                        color = barColor,
                        topLeft = Offset(left, top),
                        size = Size(barWidth, barHeight),
                        cornerRadius = corner,
                    )
                }
            }
        }

        if (points.isNotEmpty()) {
            Spacer(modifier = Modifier.height(6.dp))
            Row(modifier = Modifier.fillMaxWidth()) {
                Spacer(modifier = Modifier.width(38.dp))
                Row(modifier = Modifier.weight(1f)) {
                    points.forEach { point ->
                        Text(
                            text = point.label,
                            style = MaterialTheme.typography.labelSmall.copy(
                                fontWeight = if (point.isToday) FontWeight.SemiBold else FontWeight.Medium,
                            ),
                            color = if (point.isToday) colors.text else colors.muted,
                            textAlign = TextAlign.Center,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f),
                        )
                    }
                }
            }
        }
    }
}

/**
 * Semantic FSRS grade distribution rows (`Again`, `Hard`, `Good`, `Easy`) using Quiet Paper
 * WCAG AA grade colors.
 */
@Composable
fun GradeDistributionSection(
    items: List<GradeDistributionItem>,
    modifier: Modifier = Modifier,
) {
    val colors = RemThemeTokens.colors
    Column(
        modifier = modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        items.forEach { item ->
            val barColor = when (item.grade) {
                GradeModel.Again -> colors.again
                GradeModel.Hard -> colors.hard
                GradeModel.Good -> colors.good
                GradeModel.Easy -> colors.easy
            }
            val reviewWord = if (item.count == 1u) "review" else "reviews"
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("stats.grade.${item.grade.name.lowercase()}")
                    .semantics(mergeDescendants = true) {
                        contentDescription = "${item.label}: ${item.count} $reviewWord, ${item.percent} percent"
                    },
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Text(
                    text = item.label,
                    style = MaterialTheme.typography.bodySmall.copy(fontWeight = FontWeight.Medium),
                    color = colors.text,
                    modifier = Modifier.width(46.dp),
                )
                Box(
                    modifier = Modifier
                        .weight(1f)
                        .height(8.dp)
                        .clip(CircleShape)
                        .background(colors.bgInset),
                ) {
                    if (item.fraction > 0f) {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth(item.fraction)
                                .fillMaxHeight()
                                .clip(CircleShape)
                                .background(barColor),
                        )
                    }
                }
                Text(
                    text = "${item.percent}%",
                    style = MaterialTheme.typography.labelSmall.tabularNums(),
                    color = colors.muted,
                    textAlign = TextAlign.End,
                    modifier = Modifier.width(38.dp),
                )
            }
        }
    }
}

internal fun xToBarIndex(x: Float, width: Float, count: Int): Int {
    if (count <= 1 || width <= 0f) return 0
    val normalized = (x / width).coerceIn(0f, 0.9999f)
    return (normalized * count).toInt().coerceIn(0, count - 1)
}

private fun forecastBarColor(
    point: ForecastChartPoint,
    index: Int,
    selectedIndex: Int?,
    accent: Color,
    border: Color,
): Color {
    if (selectedIndex != null) {
        return if (selectedIndex == index) accent else accent.copy(alpha = 0.26f)
    }
    if (point.count == 0) return border
    return if (point.isToday) accent else accent.copy(alpha = 0.62f)
}

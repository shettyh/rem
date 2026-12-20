package com.shettyh.rem.features.capture

import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.OffsetMapping
import androidx.compose.ui.text.input.TextFieldValue
import com.shettyh.rem.ui.theme.RemLightColors
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class MarkdownEditorFormattingTest {

    @Test
    fun clozeAutoNumberingIncrementsFromHighestExistingIndex() {
        assertEquals(1, MarkdownEditorFormatting.nextClozeIndex("Plain text"))
        assertEquals(
            listOf(1, 3),
            MarkdownEditorFormatting.extractClozeIndices("{{c3::gamma}} and {{c1::alpha::hint}}"),
        )
        assertEquals(
            4,
            MarkdownEditorFormatting.nextClozeIndex("{{c3::gamma}} and {{c1::alpha::hint}}"),
        )

        val initial = TextFieldValue("The capital of France is Paris.", TextRange(25, 30))
        val firstCloze = MarkdownEditorFormatting.applyAction(initial, CardFormatAction.Cloze)
        assertEquals("The capital of France is {{c1::Paris}}.", firstCloze.text)
        assertEquals(2, MarkdownEditorFormatting.nextClozeIndex(firstCloze.text))

        val selectFrance = firstCloze.copy(selection = TextRange(15, 21))
        val secondCloze = MarkdownEditorFormatting.applyAction(selectFrance, CardFormatAction.Cloze)
        assertEquals("The capital of {{c2::France}} is {{c1::Paris}}.", secondCloze.text)
        assertEquals(listOf(1, 2), MarkdownEditorFormatting.extractClozeIndices(secondCloze.text))
        assertEquals(3, MarkdownEditorFormatting.nextClozeIndex(secondCloze.text))
    }

    @Test
    fun formattingActionsWrapSelectionAndToggleLinePrefixes() {
        val base = TextFieldValue("hello world", TextRange(0, 5))
        assertEquals("**hello** world", MarkdownEditorFormatting.applyAction(base, CardFormatAction.Bold).text)
        assertEquals("*hello* world", MarkdownEditorFormatting.applyAction(base, CardFormatAction.Italic).text)
        assertEquals("`hello` world", MarkdownEditorFormatting.applyAction(base, CardFormatAction.Code).text)
        assertEquals("\$hello\$ world", MarkdownEditorFormatting.applyAction(base, CardFormatAction.Math).text)

        val multiLine = TextFieldValue("line1\nline2", TextRange(0, 11))
        assertEquals("```\nline1\nline2\n```", MarkdownEditorFormatting.applyAction(multiLine, CardFormatAction.Code).text)

        val headed = MarkdownEditorFormatting.applyAction(base, CardFormatAction.Heading)
        assertEquals("## hello world", headed.text)
        val unheaded = MarkdownEditorFormatting.applyAction(headed, CardFormatAction.Heading)
        assertEquals("hello world", unheaded.text)

        val listed = MarkdownEditorFormatting.applyAction(base, CardFormatAction.BulletList)
        assertEquals("- hello world", listed.text)
    }

    @Test
    fun visualTransformationPreservesIdentityMappingAndAppliesStyles() {
        val transformation = MarkdownSyntaxVisualTransformation(RemLightColors)
        val source = "# Heading\n**Bold** {{c1::answer}} \$E=mc^2\$ `code`"
        val result = transformation.filter(AnnotatedString(source))
        assertEquals(source, result.text.text)
        assertEquals(OffsetMapping.Identity, result.offsetMapping)
        assertTrue(result.text.spanStyles.isNotEmpty())
    }
}

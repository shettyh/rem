use std::collections::VecDeque;

use pulldown_cmark::{Event, Options, Parser, Tag, TagEnd};
use ratatui::{
    style::{Color, Modifier, Style},
    text::{Line, Span},
};
use rem_core::CardProvenance;

fn grapheme_cell_width(symbol: &str) -> usize {
    if symbol.len() == 1 {
        1
    } else {
        let base = Span::raw(symbol).width();
        let sound_marks = symbol
            .chars()
            .filter(|c| matches!(*c, '\u{FF9E}' | '\u{FF9F}'))
            .count();
        base.saturating_add(sound_marks)
    }
}

/// Compute rendered line count matching ratatui's `Wrap { trim: false }` (`WordWrapper`)
/// using grapheme display widths so scrolling always reaches the very bottom of long content.
pub(crate) fn wrapped_line_count(lines: &[Line<'_>], width: u16) -> usize {
    let max_width = width.max(1) as usize;
    lines
        .iter()
        .map(|line| {
            let mut rows = 0usize;
            let mut pending_line_empty = true;
            let mut line_width = 0usize;
            let mut word_width = 0usize;
            let mut word_has_symbols = false;
            let mut whitespace_width = 0usize;
            let mut pending_whitespace: VecDeque<usize> = VecDeque::new();
            let mut non_whitespace_previous = false;

            for grapheme in line.styled_graphemes(Style::default()) {
                let is_whitespace = grapheme.is_whitespace();
                let symbol_width = grapheme_cell_width(grapheme.symbol);

                // Match ratatui's WordWrapper: ignore symbols wider than the viewport width.
                if symbol_width > max_width {
                    continue;
                }

                let word_found = non_whitespace_previous && is_whitespace;
                let untrimmed_overflow =
                    pending_line_empty && word_width + whitespace_width + symbol_width > max_width;

                if word_found || untrimmed_overflow {
                    if !pending_whitespace.is_empty() {
                        pending_line_empty = false;
                        line_width += whitespace_width;
                        pending_whitespace.clear();
                        whitespace_width = 0;
                    }
                    if word_has_symbols {
                        pending_line_empty = false;
                        line_width += word_width;
                        word_has_symbols = false;
                        word_width = 0;
                    }
                }

                let line_full = line_width >= max_width;
                let pending_word_overflow =
                    symbol_width > 0 && line_width + whitespace_width + word_width >= max_width;

                if line_full || pending_word_overflow {
                    let mut remaining_width = max_width.saturating_sub(line_width);
                    rows += 1;
                    pending_line_empty = true;
                    line_width = 0;

                    while let Some(&ws_w) = pending_whitespace.front() {
                        if ws_w > remaining_width {
                            break;
                        }
                        whitespace_width -= ws_w;
                        remaining_width -= ws_w;
                        pending_whitespace.pop_front();
                    }

                    if is_whitespace && pending_whitespace.is_empty() {
                        continue;
                    }
                }

                if is_whitespace {
                    whitespace_width += symbol_width;
                    pending_whitespace.push_back(symbol_width);
                } else {
                    word_width += symbol_width;
                    word_has_symbols = true;
                }

                non_whitespace_previous = !is_whitespace;
            }

            if !pending_line_empty || !pending_whitespace.is_empty() || word_has_symbols {
                rows += 1;
            }
            rows.max(1)
        })
        .sum()
}

pub(crate) fn section_label(label: &'static str) -> Line<'static> {
    Line::from(Span::styled(
        label,
        Style::default()
            .fg(Color::DarkGray)
            .add_modifier(Modifier::BOLD),
    ))
}

pub(crate) fn provenance_lines(provenance: &CardProvenance) -> Vec<Line<'static>> {
    if provenance.is_empty() {
        return Vec::new();
    }
    let mut lines = vec![Line::default(), section_label("PROVENANCE")];
    if let Some(rationale) = &provenance.rationale {
        lines.push(Line::from(Span::styled(
            format!("Why: {rationale}"),
            Style::default().fg(Color::DarkGray),
        )));
    }
    for source in &provenance.sources {
        let text = match &source.label {
            Some(label) => format!("Source: {label} ({})", source.locator),
            None => format!("Source: {}", source.locator),
        };
        lines.push(Line::from(Span::styled(
            text,
            Style::default().fg(Color::DarkGray),
        )));
    }
    if let Some(producer) = &provenance.proposed_by {
        lines.push(Line::from(Span::styled(
            format!("Proposed by: {producer}"),
            Style::default().fg(Color::DarkGray),
        )));
    }
    lines
}

pub(crate) fn markdown_lines(markdown: &str) -> Vec<Line<'static>> {
    MarkdownRenderer::render(markdown)
}

struct ListState {
    next: Option<u64>,
}

struct MarkdownRenderer {
    lines: Vec<Line<'static>>,
    spans: Vec<Span<'static>>,
    styles: Vec<Style>,
    style: Style,
    lists: Vec<ListState>,
    link: Option<String>,
    image_depth: u32,
    code_block: bool,
    in_table_cell: bool,
    table_cell_index: usize,
}

impl MarkdownRenderer {
    fn render(markdown: &str) -> Vec<Line<'static>> {
        let mut renderer = Self {
            lines: Vec::new(),
            spans: Vec::new(),
            styles: Vec::new(),
            style: Style::default(),
            lists: Vec::new(),
            link: None,
            image_depth: 0,
            code_block: false,
            in_table_cell: false,
            table_cell_index: 0,
        };
        let options =
            Options::ENABLE_STRIKETHROUGH | Options::ENABLE_TASKLISTS | Options::ENABLE_TABLES;
        for event in Parser::new_ext(markdown, options) {
            renderer.event(event);
        }
        renderer.finish_line();
        while renderer
            .lines
            .last()
            .is_some_and(|line| line.spans.is_empty())
        {
            renderer.lines.pop();
        }
        renderer.lines
    }

    fn event(&mut self, event: Event<'_>) {
        match event {
            Event::Start(tag) => self.start(tag),
            Event::End(tag) => self.end(tag),
            Event::Text(text) => {
                if self.image_depth == 0 {
                    self.text(&text);
                }
            }
            Event::Html(html) | Event::InlineHtml(html) => {
                if self.image_depth == 0 {
                    for (index, segment) in html.split('\n').enumerate() {
                        if index > 0 {
                            if self.in_table_cell {
                                self.spans.push(Span::raw(" "));
                            } else {
                                self.finish_line();
                            }
                        }
                        let segment = segment.strip_suffix('\r').unwrap_or(segment);
                        if !segment.is_empty() {
                            self.spans
                                .push(Span::styled(segment.to_owned(), self.style));
                        }
                    }
                }
            }
            Event::Code(code) if self.image_depth == 0 => {
                self.spans.push(Span::styled(
                    code.into_string(),
                    self.style.fg(Color::Yellow).add_modifier(Modifier::BOLD),
                ));
            }
            Event::SoftBreak | Event::HardBreak if self.image_depth == 0 => {
                if self.in_table_cell {
                    self.spans.push(Span::raw(" "));
                } else {
                    self.finish_line();
                }
            }
            Event::SoftBreak | Event::HardBreak => {}
            Event::Rule => {
                self.finish_line();
                self.lines.push(Line::from(Span::styled(
                    "────────────────────",
                    Style::default().fg(Color::DarkGray),
                )));
            }
            Event::TaskListMarker(checked) if self.image_depth == 0 => self
                .spans
                .push(Span::raw(if checked { "[x] " } else { "[ ] " })),
            Event::FootnoteReference(label) if self.image_depth == 0 => {
                self.spans.push(Span::raw(format!("[{}]", label)));
            }
            Event::Code(_)
            | Event::InlineMath(_)
            | Event::DisplayMath(_)
            | Event::TaskListMarker(_)
            | Event::FootnoteReference(_) => {}
        }
    }

    fn start(&mut self, tag: Tag<'_>) {
        match tag {
            Tag::Heading { .. } => {
                self.push_style(self.style.fg(Color::Cyan).add_modifier(Modifier::BOLD))
            }
            Tag::Emphasis => self.push_style(self.style.add_modifier(Modifier::ITALIC)),
            Tag::Strong => self.push_style(self.style.add_modifier(Modifier::BOLD)),
            Tag::Strikethrough => self.push_style(self.style.add_modifier(Modifier::CROSSED_OUT)),
            Tag::Link { dest_url, .. } if self.image_depth == 0 => {
                let url = dest_url.into_string();
                if url.starts_with("asset:") {
                    self.link = Some(url);
                    self.push_style(Style::default().fg(Color::Magenta));
                    self.spans.push(Span::styled("[", self.style));
                } else {
                    self.link = Some(url);
                    self.push_style(
                        self.style
                            .fg(Color::Blue)
                            .add_modifier(Modifier::UNDERLINED),
                    );
                }
            }
            Tag::Image { dest_url, .. } => {
                if self.image_depth == 0 {
                    self.spans.push(Span::styled(
                        image_placeholder(&dest_url),
                        Style::default().fg(Color::Magenta),
                    ));
                }
                self.image_depth += 1;
            }
            Tag::List(start) => self.lists.push(ListState { next: start }),
            Tag::Item if self.image_depth == 0 => {
                self.finish_line();
                let prefix = self
                    .lists
                    .last_mut()
                    .map(|list| match list.next.as_mut() {
                        Some(next) => {
                            let prefix = format!("{next}. ");
                            *next += 1;
                            prefix
                        }
                        None => "• ".into(),
                    })
                    .unwrap_or_else(|| "• ".into());
                self.spans.push(Span::raw(prefix));
            }
            Tag::CodeBlock(_) => {
                self.finish_line();
                self.code_block = true;
                self.push_style(Style::default().fg(Color::Yellow));
            }
            Tag::BlockQuote(_) => {
                self.finish_line();
                self.spans
                    .push(Span::styled("│ ", Style::default().fg(Color::DarkGray)));
            }
            Tag::Table(_) => {
                self.finish_line();
            }
            Tag::TableHead => {
                self.table_cell_index = 0;
                self.push_style(self.style.add_modifier(Modifier::BOLD));
            }
            Tag::TableRow => {
                self.table_cell_index = 0;
            }
            Tag::TableCell => {
                if self.table_cell_index > 0 {
                    self.spans
                        .push(Span::styled(" │ ", Style::default().fg(Color::DarkGray)));
                }
                self.table_cell_index += 1;
                self.in_table_cell = true;
            }
            _ => {}
        }
    }

    fn end(&mut self, tag: TagEnd) {
        match tag {
            TagEnd::Heading(_) => {
                self.pop_style();
                self.finish_line();
                self.blank_line();
            }
            TagEnd::Paragraph => {
                self.finish_line();
                if self.lists.is_empty() {
                    self.blank_line();
                }
            }
            TagEnd::Emphasis | TagEnd::Strong | TagEnd::Strikethrough => self.pop_style(),
            TagEnd::Link if self.image_depth == 0 => {
                if let Some(link) = self.link.take() {
                    if link.starts_with("asset:") {
                        self.spans.push(Span::styled("]", self.style));
                        self.pop_style();
                    } else {
                        self.pop_style();
                        self.spans.push(Span::styled(
                            format!(" ({link})"),
                            Style::default().fg(Color::Blue),
                        ));
                    }
                } else {
                    self.pop_style();
                }
            }
            TagEnd::Image => self.image_depth = self.image_depth.saturating_sub(1),
            TagEnd::Item => self.finish_line(),
            TagEnd::List(_) => {
                self.lists.pop();
                self.blank_line();
            }
            TagEnd::CodeBlock => {
                self.finish_line();
                self.code_block = false;
                self.pop_style();
                self.blank_line();
            }
            TagEnd::BlockQuote(_) => self.finish_line(),
            TagEnd::TableCell => {
                self.in_table_cell = false;
            }
            TagEnd::TableHead => {
                self.pop_style();
                self.finish_line();
                self.lines.push(Line::from(Span::styled(
                    "────────────────────",
                    Style::default().fg(Color::DarkGray),
                )));
            }
            TagEnd::TableRow => {
                self.finish_line();
            }
            TagEnd::Table => {
                self.blank_line();
            }
            _ => {}
        }
    }

    fn text(&mut self, text: &str) {
        if self.code_block {
            for (index, line) in text.split('\n').enumerate() {
                if index > 0 {
                    self.finish_line();
                }
                if !line.is_empty() {
                    if self.spans.is_empty() {
                        self.spans.push(Span::raw("  "));
                    }
                    self.spans.push(Span::styled(line.to_owned(), self.style));
                }
            }
        } else {
            self.push_text_with_ruby(text);
        }
    }

    fn push_text_with_ruby(&mut self, text: &str) {
        if !text.contains('{') {
            self.spans.push(Span::styled(text.to_owned(), self.style));
            return;
        }
        let mut rest = text;
        while let Some(open) = rest.find('{') {
            if open > 0 {
                self.spans
                    .push(Span::styled(rest[..open].to_owned(), self.style));
            }
            let after_open = &rest[open + 1..];
            if let Some(close) = after_open.find('}') {
                let inner = &after_open[..close];
                if let Some((base, reading)) = inner.split_once('|') {
                    let b = base.trim();
                    let r = reading.trim();
                    if !b.is_empty()
                        && !r.is_empty()
                        && !b.contains(['{', '}'])
                        && !r.contains(['{', '}', '|'])
                    {
                        self.spans.push(Span::styled(b.to_owned(), self.style));
                        self.spans.push(Span::styled(
                            format!("({r})"),
                            Style::default().fg(Color::DarkGray),
                        ));
                        rest = &after_open[close + 1..];
                        continue;
                    }
                }
            }
            self.spans.push(Span::styled("{".to_owned(), self.style));
            rest = after_open;
        }
        if !rest.is_empty() {
            self.spans.push(Span::styled(rest.to_owned(), self.style));
        }
    }

    fn push_style(&mut self, style: Style) {
        self.styles.push(self.style);
        self.style = style;
    }

    fn pop_style(&mut self) {
        self.style = self.styles.pop().unwrap_or_default();
    }

    fn finish_line(&mut self) {
        if !self.spans.is_empty() {
            self.lines.push(Line::from(std::mem::take(&mut self.spans)));
        }
    }

    fn blank_line(&mut self) {
        if self.lines.last().is_some_and(|line| !line.spans.is_empty()) {
            self.lines.push(Line::default());
        }
    }
}

fn image_placeholder(destination: &str) -> String {
    match destination.split_once("asset:") {
        Some((_prefix, hash)) => format!("[image/GIF: asset:{hash}]"),
        None => format!("[image/GIF: {destination}]"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use rem_core::DraftSource;

    fn lines_text(lines: &[Line<'_>]) -> Vec<String> {
        lines
            .iter()
            .map(|l| l.spans.iter().map(|s| s.content.as_ref()).collect())
            .collect()
    }

    #[test]
    fn renders_tables_with_bold_headers_divider_and_cell_softbreaks() {
        let md = "\
| Col A | Col B |
| ----- | ----- |
| Val 1 | Val 2 |";
        let lines = markdown_lines(md);
        assert_eq!(
            lines_text(&lines),
            vec!["Col A │ Col B", "────────────────────", "Val 1 │ Val 2"]
        );

        // Header cells are bold; column divider and horizontal rule are DarkGray; body cells are unstyled
        assert_eq!(lines[0].spans.len(), 3);
        assert!(lines[0].spans[0]
            .style
            .add_modifier
            .contains(Modifier::BOLD));
        assert_eq!(lines[0].spans[1].style.fg, Some(Color::DarkGray));
        assert!(lines[0].spans[2]
            .style
            .add_modifier
            .contains(Modifier::BOLD));
        assert_eq!(lines[1].spans[0].style.fg, Some(Color::DarkGray));
        assert!(!lines[2].spans[0]
            .style
            .add_modifier
            .contains(Modifier::BOLD));
        assert_eq!(lines[2].spans[1].style.fg, Some(Color::DarkGray));
        assert!(!lines[2].spans[2]
            .style
            .add_modifier
            .contains(Modifier::BOLD));

        // SoftBreak inside a table cell becomes a single space instead of splitting lines
        let mut renderer = MarkdownRenderer {
            lines: Vec::new(),
            spans: Vec::new(),
            styles: Vec::new(),
            style: Style::default(),
            lists: Vec::new(),
            link: None,
            image_depth: 0,
            code_block: false,
            in_table_cell: false,
            table_cell_index: 0,
        };
        renderer.event(Event::Start(Tag::TableRow));
        renderer.event(Event::Start(Tag::TableCell));
        renderer.event(Event::Text("line1".into()));
        renderer.event(Event::SoftBreak);
        renderer.event(Event::Text("line2".into()));
        renderer.event(Event::End(TagEnd::TableCell));
        renderer.event(Event::Start(Tag::TableCell));
        renderer.event(Event::Text("col2".into()));
        renderer.event(Event::End(TagEnd::TableCell));
        renderer.event(Event::End(TagEnd::TableRow));
        assert_eq!(lines_text(&renderer.lines), vec!["line1 line2 │ col2"]);
    }

    #[test]
    fn renders_ruby_trimming_malformed_fallbacks_and_style_inheritance() {
        let lines =
            markdown_lines("**{漢字|かんじ}** { 漢字 | かんじ } {unclosed {bad|a|b} {|x} {x|}");
        assert_eq!(
            lines_text(&lines),
            vec!["漢字(かんじ) 漢字(かんじ) {unclosed {bad|a|b} {|x} {x|}"]
        );

        // First ruby is inside **...**: base inherits BOLD, reading is DarkGray without BOLD
        let spans = &lines[0].spans;
        assert_eq!(spans[0].content.as_ref(), "漢字");
        assert!(spans[0].style.add_modifier.contains(Modifier::BOLD));
        assert_eq!(spans[1].content.as_ref(), "(かんじ)");
        assert_eq!(spans[1].style, Style::default().fg(Color::DarkGray));
    }

    #[test]
    fn renders_tasklists_ordered_lists_blockquote_rule_asset_links_and_suppresses_image_alt() {
        let md = "\
- [x] Done task
- [ ] Open task

1. First
2. Second

> Quoted line

---

~~Strike~~ [clip](asset:abc123) ![pic](asset:deadbeef) ![ext](https://x/y.png)";

        let lines = markdown_lines(md);
        let text = lines_text(&lines);
        assert_eq!(
            text,
            vec![
                "• [x] Done task",
                "• [ ] Open task",
                "",
                "1. First",
                "2. Second",
                "",
                "│ Quoted line",
                "",
                "────────────────────",
                "Strike [clip] [image/GIF: asset:deadbeef] [image/GIF: https://x/y.png]",
            ]
        );

        // Blockquote prefix and horizontal rule are DarkGray
        assert_eq!(lines[6].spans[0].content.as_ref(), "│ ");
        assert_eq!(lines[6].spans[0].style.fg, Some(Color::DarkGray));
        assert_eq!(lines[8].spans[0].style.fg, Some(Color::DarkGray));

        // Strikethrough and asset: link styles
        let last_spans = &lines[9].spans;
        assert!(
            last_spans
                .iter()
                .any(|s| s.content == "Strike"
                    && s.style.add_modifier.contains(Modifier::CROSSED_OUT))
        );
        assert!(last_spans
            .iter()
            .any(|s| s.content == "clip" && s.style.fg == Some(Color::Magenta)));

        // Image alt text is suppressed
        let joined = text.join("\n");
        assert!(!joined.contains("pic"));
        assert!(!joined.contains("ext"));
    }

    #[test]
    fn wrapped_line_count_handles_boundaries_whitespace_carryover_spans_and_slices() {
        assert_eq!(wrapped_line_count(&[Line::default()], 10), 1);
        assert_eq!(wrapped_line_count(&[Line::from("abcdefghij")], 10), 1);
        assert_eq!(wrapped_line_count(&[Line::from("abcdefghijk")], 10), 2);
        assert_eq!(wrapped_line_count(&[Line::from("hello world test")], 10), 2);
        // CJK chars counted conservatively at 2 cols each (6 chars = 12 cols > 10)
        assert_eq!(wrapped_line_count(&[Line::from("日本語テスト")], 10), 2);
        // Whitespace wrapping matching ratatui's WordWrapper { trim: false }:
        // "a" (col 1) + 5 spaces -> row 1 "a" (drops 4th boundary space), row 2 " b"
        assert_eq!(wrapped_line_count(&[Line::from("a     b")], 4), 2);
        // "a" (col 1) + 7 spaces -> row 1 "a", row 2 "   b" (fits width 4)
        assert_eq!(wrapped_line_count(&[Line::from("a       b")], 4), 2);
        // "a" (col 1) + 8 spaces -> row 1 "a", row 2 "    ", row 3 "b"
        assert_eq!(wrapped_line_count(&[Line::from("a        b")], 4), 3);
        // CJK at odd width cannot split 2-col glyphs across rows (6 chars at w=5 -> 3 rows, 10 chars -> 5 rows)
        assert_eq!(wrapped_line_count(&[Line::from("日本語テスト")], 5), 3);
        assert_eq!(
            wrapped_line_count(&[Line::from("日本語テストあいうえ")], 5),
            5
        );
        // Full-width CJK space U+3000 is 2 cols wide (not 1)
        assert_eq!(
            wrapped_line_count(&[Line::from("日\u{3000}日\u{3000}")], 4),
            2
        );
        // Tab is filtered by ratatui styled_graphemes so "a a\tbbbbbb" wraps like "a abbbbbb" (3 rows at w=6)
        assert_eq!(wrapped_line_count(&[Line::from("a a\tbbbbbb")], 6), 3);
        // Width 0 clamps to 1
        assert_eq!(wrapped_line_count(&[Line::from("abc")], 0), 3);
        // Multi-span Line joins spans before measuring
        let multi_span = Line::from(vec![Span::raw("abcde"), Span::raw("fghij")]);
        assert_eq!(wrapped_line_count(std::slice::from_ref(&multi_span), 10), 1);
        assert_eq!(wrapped_line_count(&[multi_span], 9), 2);
        // Multi-line slice sums row counts across all lines
        assert_eq!(
            wrapped_line_count(
                &[
                    Line::default(),
                    Line::from("abcdefghij"),
                    Line::from("hello world test"),
                ],
                10,
            ),
            4
        );
    }

    #[test]
    fn provenance_lines_formats_empty_and_populated_metadata() {
        assert!(provenance_lines(&CardProvenance::default()).is_empty());

        let prov = CardProvenance {
            rationale: Some("Key invariant".into()),
            sources: vec![
                DraftSource {
                    locator: "src/lib.rs:10".into(),
                    label: Some("Core".into()),
                },
                DraftSource {
                    locator: "docs/spec.md".into(),
                    label: None,
                },
            ],
            proposed_by: Some("claude".into()),
        };
        assert_eq!(
            lines_text(&provenance_lines(&prov)),
            vec![
                "",
                "PROVENANCE",
                "Why: Key invariant",
                "Source: Core (src/lib.rs:10)",
                "Source: docs/spec.md",
                "Proposed by: claude",
            ]
        );
    }

    #[test]
    fn renders_inline_html_literally_and_suppresses_nested_links_and_breaks_in_images() {
        assert_eq!(
            lines_text(&markdown_lines("What is Pin<P> and Vec<String>?")),
            vec!["What is Pin<P> and Vec<String>?"]
        );
        assert_eq!(
            lines_text(&markdown_lines("<div>\nhello\n</div>\n")),
            vec!["<div>", "hello", "</div>"]
        );
        assert_eq!(
            lines_text(&markdown_lines(
                "![see [ref](https://example.com)](asset:abc)"
            )),
            vec!["[image/GIF: asset:abc]"]
        );
        assert_eq!(
            lines_text(&markdown_lines("![see [clip](asset:5678)](asset:1234)")),
            vec!["[image/GIF: asset:1234]"]
        );
        assert_eq!(
            lines_text(&markdown_lines("![line1\nline2](asset:abc) trailing")),
            vec!["[image/GIF: asset:abc] trailing"]
        );
        assert_eq!(
            lines_text(&markdown_lines("![alt <P>](asset:abc)")),
            vec!["[image/GIF: asset:abc]"]
        );
    }
}

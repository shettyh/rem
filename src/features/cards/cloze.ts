import { mapOutsideCode } from './mathPreprocess'
import { stripRubyMarkup } from './ruby'

export interface ClozeSpan {
  start: number
  end: number
  index: number
  answer: string
  hint: string | null
}

export interface ClozePreviewSegment {
  text: string
  active: boolean
}

export interface ClozePreviewOptions {
  /** Keep the opening prefix without ellipsis when the active cloze starts at or before this offset. */
  maxLeadingWithoutEllipsis?: number
  /** Target leading characters before the active cloze when windowing past the opening prefix. */
  leadingContext?: number
  /** Maximum total preview characters before trimming with a trailing ellipsis. */
  maxLength?: number
}

export interface ClozePreviewResult {
  segments: ClozePreviewSegment[]
  text: string
  hasActive: boolean
}

const MAX_CLOZE_INDEX = 4_294_967_295 // matches Rust u32::MAX

function isEscaped(text: string, pos: number): boolean {
  let backslashes = 0
  let k = pos - 1
  while (k >= 0 && text[k] === '\\') {
    backslashes += 1
    k -= 1
  }
  return backslashes % 2 === 1
}

/**
 * Parse all valid Anki cloze deletions (`{{cN::answer}}` or `{{cN::answer::hint}}`)
 * in `text`, respecting nested `{...}` pairs such as LaTeX `\frac{1}{2}` and
 * escaped braces `\{` / `\}`.
 */
export function parseClozeSpans(text: string): ClozeSpan[] {
  const lastClose = text.lastIndexOf('}}')
  if (lastClose === -1) return []
  const spans: ClozeSpan[] = []
  const len = text.length
  let i = 0

  while (i + 6 < len && i < lastClose) {
    if (
      text[i] === '{'
      && text[i + 1] === '{'
      && (text[i + 2] === 'c' || text[i + 2] === 'C')
    ) {
      let numEnd = i + 3
      while (numEnd < len && text[numEnd] >= '0' && text[numEnd] <= '9') {
        numEnd += 1
      }
      if (
        numEnd > i + 3
        && numEnd + 1 < len
        && text[numEnd] === ':'
        && text[numEnd + 1] === ':'
      ) {
        const index = Number.parseInt(text.slice(i + 3, numEnd), 10)
        if (Number.isInteger(index) && index >= 1 && index <= MAX_CLOZE_INDEX) {
          const parsed = scanClozeBody(text, numEnd + 2, lastClose + 2)
          if (parsed) {
            spans.push({
              start: i,
              end: parsed.closeEnd,
              index,
              answer: parsed.answer,
              hint: parsed.hint,
            })
            i = parsed.closeEnd
            continue
          }
        }
      }
    }
    i += 1
  }

  return spans
}

function scanClozeBody(
  text: string,
  bodyStart: number,
  scanLimit: number,
): { answer: string; hint: string | null; closeEnd: number } | null {
  const limit = Math.min(scanLimit, text.length)
  let depth = 0
  let hintSep = -1
  for (let j = bodyStart; j < limit; j += 1) {
    const ch = text[j]
    if (ch === '{' && !isEscaped(text, j)) {
      depth += 1
      continue
    }
    if (ch === '}' && !isEscaped(text, j)) {
      if (depth === 0 && j + 1 < limit && text[j + 1] === '}') {
        if (hintSep !== -1) {
          const rawHint = text.slice(hintSep + 2, j).trim()
          return {
            answer: text.slice(bodyStart, hintSep),
            hint: rawHint || null,
            closeEnd: j + 2,
          }
        }
        return {
          answer: text.slice(bodyStart, j),
          hint: null,
          closeEnd: j + 2,
        }
      }
      depth = Math.max(0, depth - 1)
      continue
    }
    if (depth === 0 && hintSep === -1 && ch === ':' && j + 1 < limit && text[j + 1] === ':') {
      hintSep = j
      j += 1
    }
  }
  return null
}

function collectClozeSpansOutsideCode(text: string): ClozeSpan[] {
  if (!text.includes('{{')) return []
  const spans: ClozeSpan[] = []
  mapOutsideCode(text, (segment) => {
    spans.push(...parseClozeSpans(segment))
    return segment
  })
  return spans
}

/** Sorted unique cloze indices (`1, 2, ...`) found outside code fences and inline code spans. */
export function extractClozeIndices(text: string): number[] {
  const set = new Set<number>()
  for (const span of collectClozeSpansOutsideCode(text)) {
    set.add(span.index)
  }
  return [...set].sort((a, b) => a - b)
}

export function hasClozeDeletions(text: string): boolean {
  return extractClozeIndices(text).length > 0
}

/** Strip `{{cN::answer(::hint)?}}` wrappers outside code spans so lists/search show clean readable text. */
export function stripClozeMarkup(text: string): string {
  if (!text.includes('{{')) return text
  return mapOutsideCode(text, (segment) => {
    const spans = parseClozeSpans(segment)
    if (spans.length === 0) return segment
    let out = ''
    let cursor = 0
    for (const span of spans) {
      out += segment.slice(cursor, span.start)
      out += span.answer
      cursor = span.end
    }
    out += segment.slice(cursor)
    return out
  })
}

export const CLOZE_BLANK_HREF = '#rem-cloze-blank'
export const CLOZE_ANSWER_HREF = '#rem-cloze-answer'

function isUnsafeForMarkdownLinkLabel(content: string): boolean {
  return (
    content.includes('[')
    || content.includes(']')
    || content.includes('\n')
    || content.endsWith('\\')
  )
}

/**
 * Transform cloze markdown outside code fences and inline code spans into safe Markdown
 * tokens rendered by `MarkdownView`:
 * - Active unrevealed clozes become `[…](#rem-cloze-blank)` or `[hint](#rem-cloze-blank)`
 * - Active revealed clozes become `[answer](#rem-cloze-answer)` (preserving inline math/formatting)
 * - Inactive clozes render as plain text.
 */
export function renderClozeMarkdown(
  text: string,
  activeIndex: number,
  revealed: boolean,
): string {
  if (!text.includes('{{')) return text
  return mapOutsideCode(text, (segment) => renderClozeSegment(segment, activeIndex, revealed))
}

function renderClozeSegment(
  text: string,
  activeIndex: number,
  revealed: boolean,
): string {
  const spans = parseClozeSpans(text)
  if (spans.length === 0) return text
  let out = ''
  let cursor = 0
  for (const span of spans) {
    out += text.slice(cursor, span.start)
    if (span.index === activeIndex) {
      if (revealed) {
        const trimmed = span.answer.trim()
        if (!trimmed) {
          // Empty cloze (e.g. Anki Cloze Overlapping placeholder) reveals to empty text rather than a stuck blank.
        } else if (isUnsafeForMarkdownLinkLabel(span.answer)) {
          out += `**${trimmed}**`
        } else {
          out += `[${span.answer}](${CLOZE_ANSWER_HREF})`
        }
      } else {
        const rawHint = span.hint ?? '…'
        const safeLabel = rawHint
          .replace(/\\/g, '\\\\')
          .replace(/\[/g, '&#91;')
          .replace(/\]/g, '&#93;')
          .replace(/\r?\n/g, ' ')
          .trim()
        out += `[${safeLabel || '…'}](${CLOZE_BLANK_HREF})`
      }
    } else {
      out += span.answer
    }
    cursor = span.end
  }
  out += text.slice(cursor)
  return out
}

/** Next cloze index to insert in the editor (`max + 1`, or `1` when none exist). */
export function nextClozeIndex(text: string): number {
  const indices = extractClozeIndices(text)
  return indices.length > 0 ? indices[indices.length - 1] + 1 : 1
}

const DEFAULT_MAX_LEADING_WITHOUT_ELLIPSIS = 40
const DEFAULT_LEADING_CONTEXT = 32
const DEFAULT_PREVIEW_MAX_LENGTH = 160
const MIN_BOUNDARY_PREFIX = 4
const BOUNDARY_DELIMITERS = ['. ', '? ', '! ', '; ', ' · ']

function pickUnusedSentinels(text: string): [string, string] {
  let start = '\uE000'
  let end = '\uE001'
  while (text.includes(start) || text.includes(end)) {
    start += '\uE000'
    end += '\uE001'
  }
  return [start, end]
}

function cleanClozePreviewLine(line: string): string {
  return stripRubyMarkup(line)
    .replace(/^#{1,6}\s+/, '')
    .replace(/^>\s?/, '')
    .replace(/^[-*+]\s+/, '')
    .replace(/^\d+\.\s+/, '')
    .replace(/!\[([^\]]*)\]\([^)]*\)/g, (_m, alt: string) => alt.trim() || '[image]')
    .replace(/\[([^\]]+)\]\([^)]*\)/g, '$1')
    .replace(/(\*\*|__|~~|[*_`])/g, '')
    .replace(/[ \t]+/g, ' ')
    .trim()
}

function isHighSurrogate(code: number): boolean {
  return code >= 0xd800 && code <= 0xdbff
}

function isLowSurrogate(code: number): boolean {
  return code >= 0xdc00 && code <= 0xdfff
}

/** Avoid slicing in the middle of a UTF-16 surrogate pair at the start of a window. */
function alignSurrogateStart(text: string, index: number, limit: number): number {
  if (index > 0 && index < limit && isLowSurrogate(text.charCodeAt(index))) {
    return index + 1
  }
  return index
}

/** Avoid slicing in the middle of a UTF-16 surrogate pair at the end of a window. */
function alignSurrogateEnd(text: string, index: number, min: number): number {
  if (index > min && index < text.length && isHighSurrogate(text.charCodeAt(index - 1))) {
    return index - 1
  }
  return index
}

function findRightmostBoundary(
  plain: string,
  lineStarts: number[],
  minStart: number,
  maxBoundary: number,
): number | null {
  if (maxBoundary < minStart) return null
  let best: number | null = null

  for (const ls of lineStarts) {
    if (ls >= minStart && ls <= maxBoundary) {
      best = best === null ? ls : Math.max(best, ls)
    }
  }

  const searchFrom = Math.max(0, minStart - 3)
  const slice = plain.slice(searchFrom, maxBoundary)
  for (const delim of BOUNDARY_DELIMITERS) {
    let idx = slice.indexOf(delim)
    while (idx !== -1) {
      const candidate = searchFrom + idx + delim.length
      if (candidate >= minStart && candidate <= maxBoundary) {
        best = best === null ? candidate : Math.max(best, candidate)
      }
      idx = slice.indexOf(delim, idx + 1)
    }
  }

  return best
}

/**
 * Build a plain-text card-list preview windowed around the active cloze deletion
 * matching `clozeIndex`, with highlighted active segments and ellipses when offset
 * past the opening prefix or trimmed at the end. Returns `null` when `clozeIndex`
 * is absent or matches no non-empty cloze span outside code.
 */
export function buildClozePreview(
  markdown: string,
  clozeIndex?: number | null,
  options?: ClozePreviewOptions,
): ClozePreviewResult | null {
  if (!clozeIndex || clozeIndex < 1 || !markdown.includes('{{')) return null

  const [startSentinel, endSentinel] = pickUnusedSentinels(markdown)
  let foundActive = false

  const marked = mapOutsideCode(markdown, (segment) => {
    const spans = parseClozeSpans(segment)
    if (spans.length === 0) return segment
    let out = ''
    let cursor = 0
    for (const span of spans) {
      out += segment.slice(cursor, span.start)
      const collapsed = span.answer.replace(/\r?\n+/g, ' ')
      if (span.index === clozeIndex) {
        if (collapsed.trim().length > 0) {
          foundActive = true
          out += `${startSentinel}${collapsed}${endSentinel}`
        }
      } else {
        out += collapsed
      }
      cursor = span.end
    }
    out += segment.slice(cursor)
    return out
  })

  if (!foundActive) return null

  const cleanedLines: string[] = []
  for (const rawLine of marked.split('\n')) {
    if (/^\s*(`{3,}|~{3,})/.test(rawLine)) continue
    const cleaned = cleanClozePreviewLine(rawLine)
    const withoutSentinels = cleaned
      .replaceAll(startSentinel, '')
      .replaceAll(endSentinel, '')
      .trim()
    if (!withoutSentinels) continue
    cleanedLines.push(cleaned)
  }

  if (cleanedLines.length === 0) return null

  let plain = ''
  const lineStarts: number[] = []
  const activeRanges: Array<{ start: number; end: number }> = []

  for (let lineIdx = 0; lineIdx < cleanedLines.length; lineIdx += 1) {
    if (lineIdx > 0) {
      plain += /[.!?:;—–-]$/.test(plain) ? ' ' : ' · '
    }
    lineStarts.push(plain.length)

    const line = cleanedLines[lineIdx]
    let i = 0
    let activeStart = -1
    while (i < line.length) {
      if (line.startsWith(startSentinel, i)) {
        activeStart = plain.length
        i += startSentinel.length
        continue
      }
      if (line.startsWith(endSentinel, i)) {
        if (activeStart !== -1) {
          let s = activeStart
          let e = plain.length
          while (s < e && plain[s] === ' ') s += 1
          while (e > s && plain[e - 1] === ' ') e -= 1
          if (s < e) activeRanges.push({ start: s, end: e })
          activeStart = -1
        }
        i += endSentinel.length
        continue
      }
      plain += line[i]
      i += 1
    }
  }

  if (activeRanges.length === 0) return null

  const maxLeading = options?.maxLeadingWithoutEllipsis ?? DEFAULT_MAX_LEADING_WITHOUT_ELLIPSIS
  const leadingContext = options?.leadingContext ?? DEFAULT_LEADING_CONTEXT
  const maxLength = options?.maxLength ?? DEFAULT_PREVIEW_MAX_LENGTH

  const firstActive = activeRanges[0]
  let winStart = 0
  if (firstActive.start > maxLeading) {
    const minStart = Math.max(0, firstActive.start - maxLeading)
    const maxBoundary = firstActive.start - MIN_BOUNDARY_PREFIX
    const boundary = findRightmostBoundary(plain, lineStarts, minStart, maxBoundary)
    if (boundary !== null) {
      winStart = boundary
    } else {
      const target = Math.max(0, firstActive.start - leadingContext)
      if (target > 0 && plain[target - 1] !== ' ') {
        const nextSpace = plain.indexOf(' ', target)
        winStart = nextSpace !== -1 && nextSpace + 1 < firstActive.start ? nextSpace + 1 : target
      } else {
        winStart = target
      }
    }
    while (winStart < firstActive.start && plain[winStart] === ' ') {
      winStart += 1
    }
    winStart = alignSurrogateStart(plain, winStart, firstActive.start)
  }

  let winEnd = plain.length
  if (plain.length - winStart > maxLength) {
    let end = winStart + maxLength
    if (end < plain.length && plain[end] !== ' ') {
      const lastSpace = plain.lastIndexOf(' ', end)
      const minAcceptableEnd = Math.max(winStart, Math.min(firstActive.end, end - 20))
      if (lastSpace > minAcceptableEnd) {
        end = lastSpace
      }
    }
    while (end > winStart && plain[end - 1] === ' ') {
      end -= 1
    }
    end = alignSurrogateEnd(plain, end, winStart)
    if (end === winStart && winStart + 2 <= plain.length && isHighSurrogate(plain.charCodeAt(winStart))) {
      end = winStart + 2
    }
    winEnd = end
  }

  const rawSegments: ClozePreviewSegment[] = []
  let cursor = winStart
  for (const range of activeRanges) {
    if (range.end <= winStart) continue
    if (range.start >= winEnd) break
    const segStart = Math.max(range.start, winStart)
    const segEnd = Math.min(range.end, winEnd)
    if (segStart > cursor) {
      rawSegments.push({ text: plain.slice(cursor, segStart), active: false })
    }
    if (segEnd > segStart) {
      rawSegments.push({ text: plain.slice(segStart, segEnd), active: true })
    }
    cursor = segEnd
  }
  if (cursor < winEnd) {
    rawSegments.push({ text: plain.slice(cursor, winEnd), active: false })
  }

  if (winStart > 0) {
    if (rawSegments.length > 0 && !rawSegments[0].active) {
      rawSegments[0] = { text: `…${rawSegments[0].text}`, active: false }
    } else {
      rawSegments.unshift({ text: '…', active: false })
    }
  }
  if (winEnd < plain.length) {
    const last = rawSegments[rawSegments.length - 1]
    if (last && !last.active) {
      rawSegments[rawSegments.length - 1] = { text: `${last.text}…`, active: false }
    } else {
      rawSegments.push({ text: '…', active: false })
    }
  }

  const segments: ClozePreviewSegment[] = []
  for (const seg of rawSegments) {
    if (!seg.text) continue
    const prev = segments[segments.length - 1]
    if (prev && prev.active === seg.active) {
      prev.text += seg.text
    } else {
      segments.push({ ...seg })
    }
  }

  return {
    segments,
    text: segments.map((s) => s.text).join(''),
    hasActive: segments.some((s) => s.active),
  }
}

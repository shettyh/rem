import type { CSSProperties } from 'react'
import { trimDeckIconWhitespace } from '../domain/deckIcon'

interface DeckIconProps {
  icon?: string
  folder?: boolean
  size?: number
  className?: string
}

/**
 * Leading deck identity slot: renders the user's chosen emoji when set, or
 * falls back to the monochrome deck/folder SVG when unset.
 */
export function DeckIcon({ icon, folder = false, size, className }: DeckIconProps) {
  const extra = className ? ` ${className}` : ''
  const normalized = icon ? trimDeckIconWhitespace(icon) || undefined : undefined
  const containerStyle: CSSProperties | undefined =
    size !== undefined
      ? {
          width: size,
          height: size,
          ...(normalized ? { fontSize: Math.max(11, size - 1) } : {}),
        }
      : undefined
  const svgStyle: CSSProperties | undefined =
    size !== undefined
      ? {
          width: Math.max(10, size - 2),
          height: Math.max(10, size - 2),
        }
      : undefined

  if (normalized) {
    return (
      <span
        className={`deck-icon deck-icon--emoji${extra}`}
        style={containerStyle}
        aria-hidden="true"
      >
        {normalized}
      </span>
    )
  }
  if (folder) {
    return (
      <span
        className={`deck-icon deck-folder-icon${extra}`}
        style={containerStyle}
        aria-hidden="true"
      >
        <svg viewBox="0 0 16 16" style={svgStyle}>
          <path d="M2 4.5A1.5 1.5 0 0 1 3.5 3h2.6a1.5 1.5 0 0 1 1.15.54l.65.78a1 1 0 0 0 .77.36h3.83A1.5 1.5 0 0 1 14 6.18v5.32A1.5 1.5 0 0 1 12.5 13h-9A1.5 1.5 0 0 1 2 11.5v-7Z" />
        </svg>
      </span>
    )
  }
  return (
    <span className={`deck-icon${extra}`} style={containerStyle} aria-hidden="true">
      <svg viewBox="0 0 16 16" style={svgStyle}>
        <rect x="2.5" y="3.5" width="10" height="8" rx="1.5" />
        <path d="M4.5 1.5h7a2 2 0 0 1 2 2v6" />
      </svg>
    </span>
  )
}

/** Native macOS-styled two-or-more option segmented control. */
export function SegToggle<T extends string>({
  value,
  onChange,
  options,
  ariaLabel,
  compact = false,
}: {
  value: T
  onChange: (next: T) => void
  options: { value: T; label: string; title?: string }[]
  ariaLabel?: string
  compact?: boolean
}) {
  return (
    <div className={compact ? 'seg seg--compact' : 'seg'} role="group" aria-label={ariaLabel}>
      {options.map((o) => (
        <button
          key={o.value}
          type="button"
          className={o.value === value ? 'seg-btn is-active' : 'seg-btn'}
          aria-pressed={o.value === value}
          title={o.title}
          onClick={() => onChange(o.value)}
        >
          {o.label}
        </button>
      ))}
    </div>
  )
}

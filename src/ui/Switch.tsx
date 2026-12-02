/** Native macOS-styled toggle switch (`role="switch"`). */
export function Switch({
  checked,
  onChange,
  ariaLabel,
  disabled = false,
  id,
}: {
  checked: boolean
  onChange: (checked: boolean) => void
  ariaLabel?: string
  disabled?: boolean
  id?: string
}) {
  return (
    <input
      id={id}
      type="checkbox"
      role="switch"
      className="native-switch"
      aria-label={ariaLabel}
      aria-checked={checked}
      checked={checked}
      disabled={disabled}
      onChange={(e) => onChange(e.target.checked)}
    />
  )
}

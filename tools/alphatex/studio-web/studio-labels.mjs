// Use on text-only labels. Replacing the text node on every clock tick or
// cursor move can invalidate selectors in the entire surrounding dashboard.
export function writeLabel(element, text) {
  const node = element.firstChild
  if (!node) {
    if (text !== '') element.append(text)
  } else if (node.data !== text) node.data = text
}

// These attributes participate in dashboard selectors. A repeated
// assignment also generates a mutation when the value stays the same.
export function updateControl(control, { disabled, hidden, pressed }) {
  if (disabled !== undefined && control.disabled !== disabled) control.disabled = disabled
  if (hidden !== undefined && control.hidden !== hidden) control.hidden = hidden
  if (pressed !== undefined && control.getAttribute('aria-pressed') !== String(pressed))
    control.setAttribute('aria-pressed', String(pressed))
}

/** Text from outside, without control characters that could redraw or hide it. */



function skipAnsiEscape(raw: string, offset: number): number {
  const len = raw.length
  if (offset + 1 >= len || raw.charCodeAt(offset) !== 0x1b) return offset + 1
  const next = raw.charCodeAt(offset + 1)
  if (next === 0x5b /* '[' */) {
    let i = offset + 2
    while (i < len) {
      const b = raw.charCodeAt(i)
      if (b >= 0x40 && b <= 0x7e) return i + 1
      if (b >= 0x20 && b <= 0x3f) {
        i++
      } else {
        return i
      }
    }
    return len
  }
  if (next === 0x5d /* ']' */ || next === 0x5f /* '_' */) {
    let i = offset + 2
    while (i < len) {
      const b = raw.charCodeAt(i)
      if (b === 0x07) return i + 1
      if (b === 0x1b && i + 1 < len && raw.charCodeAt(i + 1) === 0x5c /* '\\' */) return i + 2
      i++
    }
    return len
  }
  return offset + 1
}

function isDisallowedControlCodePoint(cp: number): boolean {
  return (
    cp < 0x20
    || cp === 0x7f
    || (cp >= 0x80 && cp <= 0x9f)
    || cp === 0x061c
    || cp === 0x200e
    || cp === 0x200f
    || cp === 0x2028
    || cp === 0x2029
    || (cp >= 0x202a && cp <= 0x202e)
    || (cp >= 0x2066 && cp <= 0x2069)
    || (cp >= 0xe0000 && cp <= 0xe007f)
  )
}

/** Strip ANSI escape sequences, C0/DEL/C1 controls, line separators, and bidi/tag
 *  spoofing invisibles, then trim. Returns null when nothing displayable remains. */
export function sanitizeConnectorLabel(raw: string): string | null {
  let out = ''
  let i = 0
  while (i < raw.length) {
    const unit = raw.charCodeAt(i)
    if (unit === 0x1b) {
      i = skipAnsiEscape(raw, i)
      continue
    }
    const cp = raw.codePointAt(i)
    if (cp === undefined) break
    const step = cp > 0xffff ? 2 : 1
    if (!isDisallowedControlCodePoint(cp)) {
      out += raw.slice(i, i + step)
    }
    i += step
  }
  const trimmed = out.trim()
  return trimmed.length > 0 ? trimmed : null
}

/** Free text, such as a message someone wrote: drop each control, line
 *  separator and bidi/tag code point on its own. Unlike a label, an escape
 *  sequence is not parsed, so an unterminated one cannot swallow the rest. */
export function sanitizeConnectorText(raw: string): string {
  let out = ''
  for (const char of raw) {
    if (!isDisallowedControlCodePoint(char.codePointAt(0)!)) out += char
  }
  return out
}

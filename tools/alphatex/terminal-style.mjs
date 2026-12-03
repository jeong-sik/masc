import { safeText } from './terminal.mjs'

// Only validated integers become SGR parameters. Old hosts and standalone
// launches use the terminal's own colors. Attributes and markers also carry
// meaning when the user disables color.
function hostPalette(raw) {
  if (!raw) return null
  let p
  try { p = JSON.parse(raw) } catch { return null }
  if (!p || !['rgb', 'ansi256', 'ansi16'].includes(p.depth)) return null
  const max = p.depth === 'rgb' ? 0xffffff : p.depth === 'ansi256' ? 255 : 15
  const roles = ['surface', 'text', 'muted', 'accent', 'active', 'ok', 'attention', 'critical', 'ai', 'selection_bg', 'selection_fg']
  if (!roles.every(role => Number.isInteger(p[role]) && p[role] >= 0 && p[role] <= max)) return null
  function color(n, background) {
    if (p.depth === 'rgb') return (background ? '48' : '38') + ';2;' + [n >>> 16, n >>> 8 & 255, n & 255].join(';')
    if (p.depth === 'ansi256') return (background ? '48' : '38') + ';5;' + n
    return String((background ? 40 : 30) + (n < 8 ? n : n + 52))
  }
  const colors = Object.fromEntries(roles.map(role => [role, color(p[role], role === 'surface' || role === 'selection_bg')]))
  if (p.score && ['paper', 'ink', 'staff', 'accent'].every(role =>
    Number.isInteger(p.score[role]) && p.score[role] >= 0 && p.score[role] <= 0xffffff)) colors.score = p.score
  return colors
}

const noColor = Boolean(process.env.NO_COLOR) || process.env.TERM === 'dumb'
const palette = noColor ? null : hostPalette(process.env.MASC_TUI_MUSIC_PALETTE)
const foreground = (role, fallback) => noColor ? '' : palette?.[role] ?? fallback
export const bold = '1'
export const muted = palette?.muted ?? '2'
export const selection = palette ? palette.selection_fg + ';' + palette.selection_bg : '7'
export const red = foreground('critical', '31')
export const green = foreground('ok', '32')
export const attention = foreground('attention', '33')
export const blue = foreground('active', '34')
export const magenta = foreground('ai', '35')
export const accent = foreground('accent', '36')
export const playheadInk = foreground('active', '32')
// The native sequencer also uses these slots for pitch and MIDI group colors.
export { muted as dim, selection as inverse, attention as yellow, accent as cyan }
export const baseStyle = palette ? '\x1b[0;' + palette.text + ';' + palette.surface + 'm' : ''
export const scoreColors = palette?.score
const afterSpan = baseStyle || '\x1b[0m'

export const cellWidth = char => {
  const code = char.codePointAt(0)
  return code >= 0x1100 && (code <= 0x115f || code >= 0x2e80) ? 2 : 1
}

export function paint(text, styles) {
  const sgr = styles.filter(Boolean).join(';')
  return text && sgr ? `\x1b[${sgr}m${text}${afterSpan}` : text
}

// A line is a list of [text, styles] segments or any other value, drawn as
// its text as fit() did. It stops before the last terminal column; every
// style it opens is closed again.
export function fitLine(line, columns) {
  const segments = Array.isArray(line) ? line : [[String(line), []]]
  let used = 0, result = ''
  for (const [text, styles] of segments) {
    let piece = ''
    for (const char of safeText(text)) {
      const width = cellWidth(char)
      if (used + width >= columns) return result + paint(piece, styles)
      piece += char; used += width
    }
    result += paint(piece, styles)
  }
  return result
}

// The ruler and piano-roll cells carry arrays of string SGR parameters.
function sameStyles(left, right) {
  if (left === right) return true
  if (left.length !== right.length) return false
  for (let index = 0; index < left.length; index++) {
    if (left[index] !== right[index]) return false
  }
  return true
}

// Adjacent [char, styles] cells with the same styles become one segment.
export function cellSegments(cells) {
  const segments = []
  for (const [char, styles] of cells) {
    const last = segments.at(-1)
    if (last && sameStyles(last[1], styles)) last[0] += char
    else segments.push([char, styles])
  }
  return segments
}

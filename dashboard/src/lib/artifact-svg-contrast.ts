/**
 * SVG color parsing, 2D path/transform bounding-box geometry, and dark-theme
 * SVG text contrast rescue for HTML artifact previews.
 */

import { isInsideSynthesizedChart } from './artifact-html-dom'
import { estimateTextWidthPx } from './artifact-masc-charts'

export const NEUTRAL_COLOR_CSS_KEYWORDS = new Set([
  'inherit',
  'currentcolor',
  'transparent',
  'initial',
  'unset',
  'revert',
  'revert-layer',
])

const DARK_SVG_TEXT_NAMED_COLORS = new Set([
  'black',
  'darkslategray',
  'darkslategrey',
  'midnightblue',
  'navy',
  'darkblue',
  'darkgreen',
  'darkred',
  'maroon',
  'indigo',
])

const LIGHT_NAMED_COLORS = new Set([
  'white',
  'ivory',
  'snow',
  'linen',
  'beige',
  'whitesmoke',
  'ghostwhite',
  'aliceblue',
  'floralwhite',
  'seashell',
  'oldlace',
  'mintcream',
  'honeydew',
  'azure',
  'cornsilk',
  'lavender',
  'lightgray',
  'lightgrey',
  'silver',
  'gainsboro',
])

const RGB_FUNC_RE = /rgba?\(\s*([^)]+)\)/gi
const HEX_COLOR_RE = /#([0-9a-f]{3,8})\b/gi
const LIGHT_BG_STYLE_DECL_RE = /(?:^|;)\s*background(?:-color)?\s*:\s*([^;]+)/gi
const SVG_BACKDROP_EXCLUDE_SELECTOR = 'defs, clipPath, mask, pattern, symbol'
const SVG_PAINTER_ORDER_SELECTOR = 'rect, circle, ellipse, polygon, path, use, text, tspan'
const SVG_NUMBER_TOKEN_RE = /^[+-]?(?:\d+\.?\d*|\.\d+)(?:e[+-]?\d+)?/i
const SVG_COORD_VALUE_RE = /^([+-]?(?:\d+\.?\d*|\.\d+)(?:e[+-]?\d+)?)(px)?$/i
const SVG_PERCENT_VALUE_RE = /^([+-]?(?:\d+\.?\d*|\.\d+)(?:e[+-]?\d+)?)%$/i
const SVG_TRANSFORM_FUNC_RE = /([a-zA-Z]+)\s*\(([^)]*)\)/g

interface SvgViewBox {
  readonly minX: number
  readonly minY: number
  readonly width: number
  readonly height: number
}

interface SvgBBox {
  readonly minX: number
  readonly minY: number
  readonly maxX: number
  readonly maxY: number
}

/** 2D affine matrix `[a, c, e, b, d, f]`: x' = a*x + c*y + e, y' = b*x + d*y + f. */
type SvgMatrix = readonly [number, number, number, number, number, number]

const IDENTITY_MATRIX: SvgMatrix = [1, 0, 0, 0, 1, 0]

type SvgShapeBBoxResult =
  | { readonly kind: 'box'; readonly box: SvgBBox }
  | { readonly kind: 'empty' }
  | { readonly kind: 'unresolved' }

function parseRgbChannel(raw: string): number | null {
  const token = raw.trim()
  if (token.endsWith('%')) {
    const pct = Number.parseFloat(token.slice(0, -1))
    return Number.isFinite(pct) ? Math.max(0, Math.min(255, (pct / 100) * 255)) : null
  }
  const num = Number.parseFloat(token)
  return Number.isFinite(num) ? Math.max(0, Math.min(255, num)) : null
}

function parseRgbTuple(rawArgs: string): readonly [number, number, number, number] | null {
  const [colorPart, slashAlpha] = rawArgs.split('/')
  const parts = (colorPart ?? '').trim().split(/[\s,]+/).filter(Boolean)
  if (parts.length < 3) return null
  const r = parseRgbChannel(parts[0]!)
  const g = parseRgbChannel(parts[1]!)
  const b = parseRgbChannel(parts[2]!)
  if (r === null || g === null || b === null) return null
  let alpha = 1
  const rawAlpha = slashAlpha !== undefined ? slashAlpha.trim() : parts[3]
  if (rawAlpha !== undefined) {
    const parsed = rawAlpha.endsWith('%')
      ? Number.parseFloat(rawAlpha.slice(0, -1)) / 100
      : Number.parseFloat(rawAlpha)
    if (Number.isFinite(parsed)) alpha = parsed
  }
  return [r, g, b, alpha]
}

function parseHexTuple(hex: string): readonly [number, number, number, number] | null {
  if (hex.length === 3 || hex.length === 4) {
    const r = Number.parseInt(hex[0]! + hex[0]!, 16)
    const g = Number.parseInt(hex[1]! + hex[1]!, 16)
    const b = Number.parseInt(hex[2]! + hex[2]!, 16)
    const a = hex.length === 4 ? Number.parseInt(hex[3]! + hex[3]!, 16) / 255 : 1
    return [r, g, b, a]
  }
  if (hex.length === 6 || hex.length === 8) {
    const r = Number.parseInt(hex.slice(0, 2), 16)
    const g = Number.parseInt(hex.slice(2, 4), 16)
    const b = Number.parseInt(hex.slice(4, 6), 16)
    const a = hex.length === 8 ? Number.parseInt(hex.slice(6, 8), 16) / 255 : 1
    return [r, g, b, a]
  }
  return null
}

function isLightTuple(tuple: readonly [number, number, number, number]): boolean {
  const [r, g, b, a] = tuple
  if (a <= 0.2) return false
  return 0.2126 * r + 0.7152 * g + 0.0722 * b >= 160
}

function isLightColorValue(raw: string | null): boolean {
  if (!raw) return false
  const value = raw.replace(/!important\s*$/i, '').trim().toLowerCase()
  if (!value || NEUTRAL_COLOR_CSS_KEYWORDS.has(value) || value === 'none') return false

  HEX_COLOR_RE.lastIndex = 0
  for (let m = HEX_COLOR_RE.exec(value); m !== null; m = HEX_COLOR_RE.exec(value)) {
    const tuple = parseHexTuple(m[1]!)
    if (tuple && isLightTuple(tuple)) return true
  }

  RGB_FUNC_RE.lastIndex = 0
  for (let m = RGB_FUNC_RE.exec(value); m !== null; m = RGB_FUNC_RE.exec(value)) {
    const tuple = parseRgbTuple(m[1]!)
    if (tuple && isLightTuple(tuple)) return true
  }

  for (const tok of value.split(/[\s,()]+/)) {
    if (LIGHT_NAMED_COLORS.has(tok)) return true
  }
  return false
}

function isNearBlackSvgFill(raw: string | null): boolean {
  if (!raw) return false
  const normalized = raw.replace(/!important\s*$/i, '').trim().toLowerCase()
  if (!normalized) return false
  if (DARK_SVG_TEXT_NAMED_COLORS.has(normalized)) return true
  const hexMatch = /^#([0-9a-f]{3,8})$/.exec(normalized)
  const tuple = hexMatch
    ? parseHexTuple(hexMatch[1]!)
    : (() => {
        const rgbMatch = /^rgba?\(\s*([^)]+)\s*\)$/.exec(normalized)
        return rgbMatch ? parseRgbTuple(rgbMatch[1]!) : null
      })()
  if (!tuple) return false
  const [r, g, b, a] = tuple
  return a > 0.5 && 0.2126 * r + 0.7152 * g + 0.0722 * b <= 55 && Math.max(r, g, b) <= 85
}

function getInlineSvgLength(raw: string | null, axisSize: number): number | null {
  if (!raw) return null
  const trimmed = raw.trim().toLowerCase()
  if (trimmed.endsWith('%')) {
    const pct = Number.parseFloat(trimmed.slice(0, -1))
    return Number.isFinite(pct) && pct > 0 && axisSize > 0 ? (pct / 100) * axisSize : null
  }
  const num = Number.parseFloat(trimmed)
  return Number.isFinite(num) && num > 0 ? num : null
}

function parseSvgCoordinate(
  raw: string | null,
  axisSize: number | null,
  fallback: number | null,
): number | null {
  if (raw === null) return fallback
  const trimmed = raw.trim()
  if (!trimmed) return fallback
  const pctMatch = SVG_PERCENT_VALUE_RE.exec(trimmed)
  if (pctMatch) {
    if (axisSize === null || !(axisSize > 0)) return null
    const pct = Number.parseFloat(pctMatch[1]!)
    return Number.isFinite(pct) ? (pct / 100) * axisSize : null
  }
  const lenMatch = SVG_COORD_VALUE_RE.exec(trimmed)
  if (!lenMatch) return null
  const num = Number.parseFloat(lenMatch[1]!)
  return Number.isFinite(num) ? num : null
}

function readSvgViewBox(svg: Element): SvgViewBox | null {
  const viewBox = svg.getAttribute('viewBox')
  if (viewBox) {
    const nums = viewBox.trim().split(/[\s,]+/).map(Number)
    if (
      nums.length === 4 &&
      nums.every((n) => Number.isFinite(n)) &&
      nums[2]! > 0 &&
      nums[3]! > 0
    ) {
      return { minX: nums[0]!, minY: nums[1]!, width: nums[2]!, height: nums[3]! }
    }
  }
  const width = getInlineSvgLength(svg.getAttribute('width'), 0)
  const height = getInlineSvgLength(svg.getAttribute('height'), 0)
  return width !== null && height !== null ? { minX: 0, minY: 0, width, height } : null
}

function hasLightInlineStyleBackground(el: Element): boolean {
  const style = el.getAttribute('style')
  if (!style) return false
  LIGHT_BG_STYLE_DECL_RE.lastIndex = 0
  for (let m = LIGHT_BG_STYLE_DECL_RE.exec(style); m !== null; m = LIGHT_BG_STYLE_DECL_RE.exec(style)) {
    if (isLightColorValue(m[1] ?? null)) return true
  }
  return false
}

export function getInlineStyleProp(el: Element, propName: string): string | null {
  const style = el.getAttribute('style')
  if (!style) return null
  const lowerProp = propName.toLowerCase()
  let found: string | null = null
  for (const decl of style.split(';')) {
    const colon = decl.indexOf(':')
    if (colon === -1) continue
    if (decl.slice(0, colon).trim().toLowerCase() === lowerProp) {
      found = decl.slice(colon + 1).trim()
    }
  }
  return found
}

function setInlineStyleProp(el: Element, propName: string, value: string): void {
  const lowerProp = propName.toLowerCase()
  const style = el.getAttribute('style') ?? ''
  const kept: string[] = []
  let replaced = false
  for (const decl of style.split(';')) {
    const trimmed = decl.trim()
    if (!trimmed) continue
    const colon = trimmed.indexOf(':')
    if (colon !== -1 && trimmed.slice(0, colon).trim().toLowerCase() === lowerProp) {
      if (!replaced) {
        kept.push(`${propName}: ${value}`)
        replaced = true
      }
      continue
    }
    kept.push(trimmed)
  }
  if (!replaced) {
    kept.push(`${propName}: ${value}`)
  }
  el.setAttribute('style', kept.join('; '))
}

function hasExplicitLightSvgContainerBackdrop(svg: Element): boolean {
  let cur: Element | null = svg
  while (cur) {
    if (isLightColorValue(cur.getAttribute('bgcolor'))) return true
    if (cur === svg) {
      const svgFill = getInlineStyleProp(cur, 'fill') ?? cur.getAttribute('fill')
      if (isLightColorValue(svgFill)) return true
    }
    if (hasLightInlineStyleBackground(cur)) return true
    cur = cur.parentElement
  }
  return false
}

function parseSvgNumberList(raw: string): number[] | null {
  const nums: number[] = []
  let pos = 0
  const len = raw.length
  while (pos < len) {
    while (pos < len && /[\s,]/.test(raw[pos]!)) pos += 1
    if (pos >= len) break
    const match = SVG_NUMBER_TOKEN_RE.exec(raw.slice(pos))
    if (!match) return null
    const val = Number.parseFloat(match[0])
    if (!Number.isFinite(val)) return null
    nums.push(val)
    pos += match[0].length
  }
  return nums
}

function multiplySvgMatrices(m1: SvgMatrix, m2: SvgMatrix): SvgMatrix {
  const [a1, c1, e1, b1, d1, f1] = m1
  const [a2, c2, e2, b2, d2, f2] = m2
  return [
    a1 * a2 + c1 * b2,
    a1 * c2 + c1 * d2,
    a1 * e2 + c1 * f2 + e1,
    b1 * a2 + d1 * b2,
    b1 * c2 + d1 * d2,
    b1 * e2 + d1 * f2 + f1,
  ]
}

function parseSvgTransformList(raw: string): SvgMatrix | null {
  const trimmed = raw.trim()
  if (!trimmed) return IDENTITY_MATRIX
  let acc: SvgMatrix = IDENTITY_MATRIX
  let cursor = 0
  SVG_TRANSFORM_FUNC_RE.lastIndex = 0
  for (let m = SVG_TRANSFORM_FUNC_RE.exec(trimmed); m !== null; m = SVG_TRANSFORM_FUNC_RE.exec(trimmed)) {
    const gap = trimmed.slice(cursor, m.index)
    if (!/^[\s,]*$/.test(gap)) return null
    cursor = m.index + m[0].length
    const name = (m[1] ?? '').toLowerCase()
    const args = parseSvgNumberList(m[2] ?? '')
    if (!args) return null

    let local: SvgMatrix
    switch (name) {
      case 'translate': {
        if (args.length < 1 || args.length > 2) return null
        local = [1, 0, args[0]!, 0, 1, args[1] ?? 0]
        break
      }
      case 'scale': {
        if (args.length < 1 || args.length > 2) return null
        const sx = args[0]!
        const sy = args.length === 2 ? args[1]! : sx
        local = [sx, 0, 0, 0, sy, 0]
        break
      }
      case 'rotate': {
        if (args.length !== 1 && args.length !== 3) return null
        const rad = (args[0]! * Math.PI) / 180
        const cos = Math.cos(rad)
        const sin = Math.sin(rad)
        const rot: SvgMatrix = [cos, -sin, 0, sin, cos, 0]
        if (args.length === 3) {
          const cx = args[1]!
          const cy = args[2]!
          local = multiplySvgMatrices(
            [1, 0, cx, 0, 1, cy],
            multiplySvgMatrices(rot, [1, 0, -cx, 0, 1, -cy]),
          )
        } else {
          local = rot
        }
        break
      }
      case 'matrix': {
        if (args.length !== 6) return null
        // SVG matrix(a, b, c, d, e, f) -> [a, c, e, b, d, f]
        local = [args[0]!, args[2]!, args[4]!, args[1]!, args[3]!, args[5]!]
        break
      }
      default:
        return null
    }
    acc = multiplySvgMatrices(acc, local)
  }
  if (!/^[\s,]*$/.test(trimmed.slice(cursor))) return null
  return acc
}

function getAccumulatedSvgMatrix(el: Element, svg: Element): SvgMatrix | null {
  let acc: SvgMatrix = IDENTITY_MATRIX
  let cur: Element | null = el
  while (cur && cur !== svg) {
    const rawTransform = cur.getAttribute('transform')
    if (rawTransform && rawTransform.trim() !== '') {
      const local = parseSvgTransformList(rawTransform)
      if (!local) return null
      acc = multiplySvgMatrices(local, acc)
    }
    cur = cur.parentElement
  }
  return acc
}

function transformAabb(box: SvgBBox, m: SvgMatrix): SvgBBox {
  const [a, c, e, b, d, f] = m
  const xs = [
    a * box.minX + c * box.minY + e,
    a * box.maxX + c * box.minY + e,
    a * box.minX + c * box.maxY + e,
    a * box.maxX + c * box.maxY + e,
  ]
  const ys = [
    b * box.minX + d * box.minY + f,
    b * box.maxX + d * box.minY + f,
    b * box.minX + d * box.maxY + f,
    b * box.maxX + d * box.maxY + f,
  ]
  return {
    minX: Math.min(...xs),
    minY: Math.min(...ys),
    maxX: Math.max(...xs),
    maxY: Math.max(...ys),
  }
}

function aabbOverlaps(a: SvgBBox, b: SvgBBox, tolerance = 1): boolean {
  return (
    a.minX <= b.maxX + tolerance &&
    a.maxX >= b.minX - tolerance &&
    a.minY <= b.maxY + tolerance &&
    a.maxY >= b.minY - tolerance
  )
}

function parseSvgOpacity(raw: string | null): number | null {
  if (!raw) return null
  const trimmed = raw.replace(/!important\s*$/i, '').trim()
  if (!trimmed) return null
  const num = Number.parseFloat(trimmed)
  return Number.isFinite(num) ? num : null
}

function isTransparentSvgElement(el: Element, svg: Element): boolean {
  let cur: Element | null = el
  while (cur) {
    const opacity = parseSvgOpacity(getInlineStyleProp(cur, 'opacity') ?? cur.getAttribute('opacity'))
    if (opacity !== null && opacity <= 0.05) return true
    const fillOpacity = parseSvgOpacity(
      getInlineStyleProp(cur, 'fill-opacity') ?? cur.getAttribute('fill-opacity'),
    )
    if (fillOpacity !== null && fillOpacity <= 0.05) return true
    if (cur === svg) break
    cur = cur.parentElement
  }
  return false
}

function getEffectiveSvgFill(el: Element, svg: Element): string | null {
  let cur: Element | null = el
  while (cur) {
    const inlineFill = getInlineStyleProp(cur, 'fill')
    const candidate = inlineFill !== null && inlineFill.trim() !== ''
      ? inlineFill
      : cur.getAttribute('fill')
    if (candidate !== null && candidate.trim() !== '') {
      const normalized = candidate.replace(/!important\s*$/i, '').trim().toLowerCase()
      if (normalized !== 'inherit') return candidate
    }
    if (cur === svg) break
    cur = cur.parentElement
  }
  return null
}

function computeSvgPathBBox(d: string): SvgShapeBBoxResult {
  const len = d.length
  let pos = 0
  let cx = 0
  let cy = 0
  let sx = 0
  let sy = 0
  let hasCurrent = false
  let prevCubicCtrl: readonly [number, number] | null = null
  let prevQuadCtrl: readonly [number, number] | null = null
  let cmd: string | null = null
  let minX = Infinity
  let minY = Infinity
  let maxX = -Infinity
  let maxY = -Infinity
  let hasPoint = false

  const expand = (x: number, y: number): void => {
    if (!Number.isFinite(x) || !Number.isFinite(y)) return
    if (x < minX) minX = x
    if (x > maxX) maxX = x
    if (y < minY) minY = y
    if (y > maxY) maxY = y
    hasPoint = true
  }

  const skipSep = (): void => {
    while (pos < len && /[\s,]/.test(d[pos]!)) pos += 1
  }

  const readNum = (): number | null => {
    skipSep()
    const match = SVG_NUMBER_TOKEN_RE.exec(d.slice(pos))
    if (!match) return null
    const val = Number.parseFloat(match[0])
    if (!Number.isFinite(val)) return null
    pos += match[0].length
    return val
  }

  const readFlag = (): number | null => {
    skipSep()
    const ch = d[pos]
    if (ch === '0' || ch === '1') {
      pos += 1
      return ch === '1' ? 1 : 0
    }
    return null
  }

  const hasMoreArgs = (): boolean => {
    skipSep()
    if (pos >= len) return false
    const ch = d[pos]!
    return !/[a-zA-Z]/.test(ch)
  }

  while (pos < len) {
    skipSep()
    if (pos >= len) break
    const ch = d[pos]!
    if (/[a-zA-Z]/.test(ch)) {
      cmd = ch
      pos += 1
    } else if (cmd === null) {
      return { kind: 'unresolved' }
    }

    switch (cmd) {
      case 'M':
      case 'm': {
        const isRel = cmd === 'm' && hasCurrent
        const x = readNum()
        const y = readNum()
        if (x === null || y === null) return { kind: 'unresolved' }
        cx = isRel ? cx + x : x
        cy = isRel ? cy + y : y
        sx = cx
        sy = cy
        hasCurrent = true
        expand(cx, cy)
        prevCubicCtrl = null
        prevQuadCtrl = null
        // Subsequent coordinate pairs after M/m are implicit L/l.
        cmd = cmd === 'm' ? 'l' : 'L'
        break
      }
      case 'L':
      case 'l': {
        const isRel = cmd === 'l'
        do {
          const x = readNum()
          const y = readNum()
          if (x === null || y === null) return { kind: 'unresolved' }
          cx = isRel ? cx + x : x
          cy = isRel ? cy + y : y
          hasCurrent = true
          expand(cx, cy)
        } while (hasMoreArgs())
        prevCubicCtrl = null
        prevQuadCtrl = null
        break
      }
      case 'H':
      case 'h': {
        const isRel = cmd === 'h'
        do {
          const x = readNum()
          if (x === null) return { kind: 'unresolved' }
          cx = isRel ? cx + x : x
          hasCurrent = true
          expand(cx, cy)
        } while (hasMoreArgs())
        prevCubicCtrl = null
        prevQuadCtrl = null
        break
      }
      case 'V':
      case 'v': {
        const isRel = cmd === 'v'
        do {
          const y = readNum()
          if (y === null) return { kind: 'unresolved' }
          cy = isRel ? cy + y : y
          hasCurrent = true
          expand(cx, cy)
        } while (hasMoreArgs())
        prevCubicCtrl = null
        prevQuadCtrl = null
        break
      }
      case 'C':
      case 'c': {
        const isRel = cmd === 'c'
        do {
          const x1 = readNum()
          const y1 = readNum()
          const x2 = readNum()
          const y2 = readNum()
          const x = readNum()
          const y = readNum()
          if (
            x1 === null || y1 === null ||
            x2 === null || y2 === null ||
            x === null || y === null
          ) {
            return { kind: 'unresolved' }
          }
          const bx1 = isRel ? cx + x1 : x1
          const by1 = isRel ? cy + y1 : y1
          const bx2 = isRel ? cx + x2 : x2
          const by2 = isRel ? cy + y2 : y2
          const ex = isRel ? cx + x : x
          const ey = isRel ? cy + y : y
          expand(bx1, by1)
          expand(bx2, by2)
          expand(ex, ey)
          prevCubicCtrl = [bx2, by2]
          prevQuadCtrl = null
          cx = ex
          cy = ey
          hasCurrent = true
        } while (hasMoreArgs())
        break
      }
      case 'S':
      case 's': {
        const isRel = cmd === 's'
        do {
          const x2 = readNum()
          const y2 = readNum()
          const x = readNum()
          const y = readNum()
          if (x2 === null || y2 === null || x === null || y === null) {
            return { kind: 'unresolved' }
          }
          const bx1 = prevCubicCtrl ? 2 * cx - prevCubicCtrl[0] : cx
          const by1 = prevCubicCtrl ? 2 * cy - prevCubicCtrl[1] : cy
          const bx2 = isRel ? cx + x2 : x2
          const by2 = isRel ? cy + y2 : y2
          const ex = isRel ? cx + x : x
          const ey = isRel ? cy + y : y
          expand(bx1, by1)
          expand(bx2, by2)
          expand(ex, ey)
          prevCubicCtrl = [bx2, by2]
          prevQuadCtrl = null
          cx = ex
          cy = ey
          hasCurrent = true
        } while (hasMoreArgs())
        break
      }
      case 'Q':
      case 'q': {
        const isRel = cmd === 'q'
        do {
          const x1 = readNum()
          const y1 = readNum()
          const x = readNum()
          const y = readNum()
          if (x1 === null || y1 === null || x === null || y === null) {
            return { kind: 'unresolved' }
          }
          const bx1 = isRel ? cx + x1 : x1
          const by1 = isRel ? cy + y1 : y1
          const ex = isRel ? cx + x : x
          const ey = isRel ? cy + y : y
          expand(bx1, by1)
          expand(ex, ey)
          prevQuadCtrl = [bx1, by1]
          prevCubicCtrl = null
          cx = ex
          cy = ey
          hasCurrent = true
        } while (hasMoreArgs())
        break
      }
      case 'T':
      case 't': {
        const isRel = cmd === 't'
        do {
          const x = readNum()
          const y = readNum()
          if (x === null || y === null) return { kind: 'unresolved' }
          const bx1: number = prevQuadCtrl ? 2 * cx - prevQuadCtrl[0] : cx
          const by1: number = prevQuadCtrl ? 2 * cy - prevQuadCtrl[1] : cy
          const ex = isRel ? cx + x : x
          const ey = isRel ? cy + y : y
          expand(bx1, by1)
          expand(ex, ey)
          prevQuadCtrl = [bx1, by1]
          prevCubicCtrl = null
          cx = ex
          cy = ey
          hasCurrent = true
        } while (hasMoreArgs())
        break
      }
      case 'A':
      case 'a': {
        const isRel = cmd === 'a'
        do {
          const rx = readNum()
          const ry = readNum()
          const xRot = readNum()
          const largeArc = readFlag()
          const sweep = readFlag()
          const x = readNum()
          const y = readNum()
          if (
            rx === null || ry === null || xRot === null ||
            largeArc === null || sweep === null ||
            x === null || y === null
          ) {
            return { kind: 'unresolved' }
          }
          const ex = isRel ? cx + x : x
          const ey = isRel ? cy + y : y
          expand(cx, cy)
          expand(ex, ey)
          const arx = Math.abs(rx)
          const ary = Math.abs(ry)
          if (arx > 0 && ary > 0 && (cx !== ex || cy !== ey)) {
            const dx2 = (cx - ex) / 2
            const dy2 = (cy - ey) / 2
            const rad = (xRot * Math.PI) / 180
            const cos = Math.cos(rad)
            const sin = Math.sin(rad)
            const x1p = cos * dx2 + sin * dy2
            const y1p = -sin * dx2 + cos * dy2
            const lambda = (x1p * x1p) / (arx * arx) + (y1p * y1p) / (ary * ary)
            const scale = lambda > 1 ? Math.sqrt(lambda) : 1
            const srx = arx * scale
            const sry = ary * scale
            const rx2 = srx * srx
            const ry2 = sry * sry
            const x1p2 = x1p * x1p
            const y1p2 = y1p * y1p
            const num = Math.max(0, rx2 * ry2 - rx2 * y1p2 - ry2 * x1p2)
            const den = rx2 * y1p2 + ry2 * x1p2
            const coef = (largeArc === sweep ? -1 : 1) * (den > 0 ? Math.sqrt(num / den) : 0)
            const cxp = coef * ((srx * y1p) / sry)
            const cyp = coef * (-(sry * x1p) / srx)
            const centX = cos * cxp - sin * cyp + (cx + ex) / 2
            const centY = sin * cxp + cos * cyp + (cy + ey) / 2
            const halfW = Math.hypot(srx * cos, sry * sin)
            const halfH = Math.hypot(srx * sin, sry * cos)
            expand(centX - halfW, centY - halfH)
            expand(centX + halfW, centY + halfH)
          }
          cx = ex
          cy = ey
          hasCurrent = true
          prevCubicCtrl = null
          prevQuadCtrl = null
        } while (hasMoreArgs())
        break
      }
      case 'Z':
      case 'z': {
        cx = sx
        cy = sy
        prevCubicCtrl = null
        prevQuadCtrl = null
        cmd = null
        break
      }
      default:
        return { kind: 'unresolved' }
    }
  }

  return hasPoint ? { kind: 'box', box: { minX, minY, maxX, maxY } } : { kind: 'empty' }
}

function computeLocalShapeBBox(el: Element, vb: SvgViewBox | null): SvgShapeBBoxResult {
  const tag = el.localName.toLowerCase()
  const axisW = vb?.width ?? null
  const axisH = vb?.height ?? null
  const axisR = vb ? Math.hypot(vb.width, vb.height) / Math.SQRT2 : null

  switch (tag) {
    case 'rect': {
      const x = parseSvgCoordinate(getInlineStyleProp(el, 'x') ?? el.getAttribute('x'), axisW, 0)
      const y = parseSvgCoordinate(getInlineStyleProp(el, 'y') ?? el.getAttribute('y'), axisH, 0)
      const w = parseSvgCoordinate(getInlineStyleProp(el, 'width') ?? el.getAttribute('width'), axisW, 0)
      const h = parseSvgCoordinate(getInlineStyleProp(el, 'height') ?? el.getAttribute('height'), axisH, 0)
      if (x === null || y === null || w === null || h === null) return { kind: 'unresolved' }
      if (w <= 0 || h <= 0) return { kind: 'empty' }
      return { kind: 'box', box: { minX: x, minY: y, maxX: x + w, maxY: y + h } }
    }
    case 'circle': {
      const cx = parseSvgCoordinate(getInlineStyleProp(el, 'cx') ?? el.getAttribute('cx'), axisW, 0)
      const cy = parseSvgCoordinate(getInlineStyleProp(el, 'cy') ?? el.getAttribute('cy'), axisH, 0)
      const r = parseSvgCoordinate(getInlineStyleProp(el, 'r') ?? el.getAttribute('r'), axisR, 0)
      if (cx === null || cy === null || r === null) return { kind: 'unresolved' }
      if (r <= 0) return { kind: 'empty' }
      return { kind: 'box', box: { minX: cx - r, minY: cy - r, maxX: cx + r, maxY: cy + r } }
    }
    case 'ellipse': {
      const cx = parseSvgCoordinate(getInlineStyleProp(el, 'cx') ?? el.getAttribute('cx'), axisW, 0)
      const cy = parseSvgCoordinate(getInlineStyleProp(el, 'cy') ?? el.getAttribute('cy'), axisH, 0)
      const rx = parseSvgCoordinate(getInlineStyleProp(el, 'rx') ?? el.getAttribute('rx'), axisW, 0)
      const ry = parseSvgCoordinate(getInlineStyleProp(el, 'ry') ?? el.getAttribute('ry'), axisH, 0)
      if (cx === null || cy === null || rx === null || ry === null) return { kind: 'unresolved' }
      if (rx <= 0 || ry <= 0) return { kind: 'empty' }
      return { kind: 'box', box: { minX: cx - rx, minY: cy - ry, maxX: cx + rx, maxY: cy + ry } }
    }
    case 'polygon': {
      const rawPoints = el.getAttribute('points')
      if (!rawPoints || !rawPoints.trim()) return { kind: 'empty' }
      const nums = parseSvgNumberList(rawPoints)
      if (!nums || nums.length % 2 !== 0) return { kind: 'unresolved' }
      if (nums.length < 6) return { kind: 'empty' }
      let minX = Infinity
      let minY = Infinity
      let maxX = -Infinity
      let maxY = -Infinity
      for (let i = 0; i < nums.length; i += 2) {
        const px = nums[i]!
        const py = nums[i + 1]!
        if (px < minX) minX = px
        if (px > maxX) maxX = px
        if (py < minY) minY = py
        if (py > maxY) maxY = py
      }
      return { kind: 'box', box: { minX, minY, maxX, maxY } }
    }
    case 'path': {
      const d = el.getAttribute('d')
      if (!d || !d.trim()) return { kind: 'empty' }
      return computeSvgPathBBox(d)
    }
    case 'use':
      return { kind: 'unresolved' }
    default:
      return { kind: 'unresolved' }
  }
}

function parseFirstSvgCoord(
  raw: string | null,
  axisSize: number | null,
): number | null | 'missing' {
  if (raw === null) return 'missing'
  const trimmed = raw.trim()
  if (!trimmed) return 'missing'
  const firstToken = trimmed.split(/[\s,]+/)[0] ?? ''
  if (!firstToken) return 'missing'
  return parseSvgCoordinate(firstToken, axisSize, null)
}

function readInheritedSvgFontSize(el: Element, svg: Element): number {
  let cur: Element | null = el
  while (cur) {
    const raw = getInlineStyleProp(cur, 'font-size') ?? cur.getAttribute('font-size')
    if (raw) {
      const normalized = raw.replace(/!important\s*$/i, '').trim().toLowerCase()
      if (normalized && normalized !== 'inherit') {
        const match = SVG_COORD_VALUE_RE.exec(normalized)
        if (match) {
          const parsed = Number.parseFloat(match[1]!)
          if (Number.isFinite(parsed) && parsed > 0) return parsed
        }
        return 14
      }
    }
    if (cur === svg) break
    cur = cur.parentElement
  }
  return 14
}

function readInheritedSvgTextAnchor(el: Element, svg: Element): 'start' | 'middle' | 'end' {
  let cur: Element | null = el
  while (cur) {
    const raw = getInlineStyleProp(cur, 'text-anchor') ?? cur.getAttribute('text-anchor')
    if (raw) {
      const normalized = raw.replace(/!important\s*$/i, '').trim().toLowerCase()
      if (normalized === 'start' || normalized === 'middle' || normalized === 'end') {
        return normalized
      }
      if (normalized && normalized !== 'inherit') return 'start'
    }
    if (cur === svg) break
    cur = cur.parentElement
  }
  return 'start'
}

function hasExplicitOverridingFill(el: Element): boolean {
  const inlineFill = getInlineStyleProp(el, 'fill')
  const candidate = inlineFill !== null && inlineFill.trim() !== ''
    ? inlineFill
    : el.getAttribute('fill')
  if (candidate === null || candidate.trim() === '') return false
  return candidate.replace(/!important\s*$/i, '').trim().toLowerCase() !== 'inherit'
}

function textElementOverlapsLightBoxes(
  el: Element,
  svg: Element,
  vb: SvgViewBox | null,
  lightBoxes: readonly SvgBBox[],
): boolean {
  const matrix = getAccumulatedSvgMatrix(el, svg)
  if (!matrix) return true

  const axisW = vb?.width ?? null
  const axisH = vb?.height ?? null
  const enclosingText = el.localName.toLowerCase() === 'tspan' ? el.closest('text') : null
  const parentText = enclosingText && svg.contains(enclosingText) ? enclosingText : null

  const ownX = parseFirstSvgCoord(el.getAttribute('x'), axisW)
  const ownY = parseFirstSvgCoord(el.getAttribute('y'), axisH)
  if (ownX === null || ownY === null) return true

  const fallbackX = ownX === 'missing' && parentText
    ? parseFirstSvgCoord(parentText.getAttribute('x'), axisW)
    : 'missing'
  const fallbackY = ownY === 'missing' && parentText
    ? parseFirstSvgCoord(parentText.getAttribute('y'), axisH)
    : 'missing'
  if (fallbackX === null || fallbackY === null) return true

  const ownDx = parseFirstSvgCoord(el.getAttribute('dx'), axisW)
  const ownDy = parseFirstSvgCoord(el.getAttribute('dy'), axisH)
  if (ownDx === null || ownDy === null) return true

  const x = (ownX !== 'missing' ? ownX : fallbackX !== 'missing' ? fallbackX : 0) + (ownDx !== 'missing' ? ownDx : 0)
  const y = (ownY !== 'missing' ? ownY : fallbackY !== 'missing' ? fallbackY : 0) + (ownDy !== 'missing' ? ownDy : 0)

  const fontSize = readInheritedSvgFontSize(el, svg)
  const anchor = readInheritedSvgTextAnchor(el, svg)
  const width = Math.max(fontSize * 0.6, estimateTextWidthPx(el.textContent ?? '', fontSize))
  const minX = anchor === 'middle' ? x - width / 2 : anchor === 'end' ? x - width : x
  const maxX = minX + width
  const localBox: SvgBBox = {
    minX,
    minY: y - fontSize * 0.85,
    maxX,
    maxY: y + fontSize * 0.2,
  }
  const worldBox = transformAabb(localBox, matrix)
  if (lightBoxes.some((box) => aabbOverlaps(worldBox, box, 1))) {
    return true
  }

  if (el.localName.toLowerCase() === 'text') {
    for (const tspan of el.querySelectorAll('tspan')) {
      const hasOwnPos =
        tspan.hasAttribute('x') ||
        tspan.hasAttribute('y') ||
        tspan.hasAttribute('dx') ||
        tspan.hasAttribute('dy')
      if (!hasOwnPos || hasExplicitOverridingFill(tspan)) continue
      if (textElementOverlapsLightBoxes(tspan, svg, vb, lightBoxes)) {
        return true
      }
    }
  }
  return false
}

/**
 * Rescues hardcoded near-black SVG `<text>`/`<tspan>` fills to `var(--fg-1)` in dark theme
 * when the text is not painted over an explicit light container backdrop or an earlier light
 * SVG shape in painter/document order.
 *
 * Scope boundary: inspects presentation `fill` attributes and inline `style="fill:..."`
 * declarations; embedded/external `<style>` selector matching is intentionally out of scope.
 */
export function rescueDarkThemeSvgTextContrast(doc: Document): void {
  for (const svg of doc.querySelectorAll('svg')) {
    if (isInsideSynthesizedChart(svg)) continue
    if (hasExplicitLightSvgContainerBackdrop(svg)) continue

    const vb = readSvgViewBox(svg)
    const lightBoxes: SvgBBox[] = []
    let hasUnresolvedLightShape = false

    for (const el of svg.querySelectorAll(SVG_PAINTER_ORDER_SELECTOR)) {
      if (el.closest(SVG_BACKDROP_EXCLUDE_SELECTOR) !== null) continue
      const tag = el.localName.toLowerCase()

      if (tag === 'text' || tag === 'tspan') {
        const inlineFill = getInlineStyleProp(el, 'fill')
        const attrFill = el.getAttribute('fill')
        const explicitFill = inlineFill !== null && inlineFill.trim() !== '' ? inlineFill : attrFill
        if (!isNearBlackSvgFill(explicitFill)) continue
        if (hasUnresolvedLightShape) continue
        if (lightBoxes.length > 0 && textElementOverlapsLightBoxes(el, svg, vb, lightBoxes)) {
          continue
        }
        if (inlineFill !== null && inlineFill.trim() !== '') {
          setInlineStyleProp(el, 'fill', 'var(--fg-1)')
          if (isNearBlackSvgFill(attrFill)) {
            el.setAttribute('fill', 'var(--fg-1)')
          }
        } else {
          el.setAttribute('fill', 'var(--fg-1)')
        }
        continue
      }

      if (isTransparentSvgElement(el, svg)) continue
      const effectiveFill = getEffectiveSvgFill(el, svg)
      if (!isLightColorValue(effectiveFill)) continue

      const localResult = computeLocalShapeBBox(el, vb)
      if (localResult.kind === 'empty') continue
      if (localResult.kind === 'unresolved') {
        hasUnresolvedLightShape = true
        continue
      }
      const matrix = getAccumulatedSvgMatrix(el, svg)
      if (!matrix) {
        hasUnresolvedLightShape = true
        continue
      }
      lightBoxes.push(transformAabb(localResult.box, matrix))
    }
  }
}

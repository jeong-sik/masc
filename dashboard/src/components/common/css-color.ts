/**
 * Lightweight CSS color normalization and light/dark host helpers.
 *
 * Extracted from `alphatab-score.ts` so `rich-code-preview.ts` and
 * `pele-canvas.ts` do not pull the 55 kB AlphaTab player module eagerly.
 */

let colorProbeCtx: CanvasRenderingContext2D | null | undefined

function getColorProbeContext(): CanvasRenderingContext2D | null {
  if (colorProbeCtx !== undefined) return colorProbeCtx
  if (typeof document === 'undefined') {
    colorProbeCtx = null
    return null
  }
  try {
    const canvas = document.createElement('canvas')
    canvas.width = 1
    canvas.height = 1
    colorProbeCtx = canvas.getContext('2d', { willReadFrequently: true })
  } catch {
    colorProbeCtx = null
  }
  return colorProbeCtx
}

const RGB_RE = /^rgba?\(\s*([\d.]+)[,\s]+([\d.]+)[,\s]+([\d.]+)(?:\s*[,/]\s*([\d.]+%?))?\s*\)$/i
const HEX_RE = /^#(?:[0-9a-f]{3}|[0-9a-f]{4}|[0-9a-f]{6}|[0-9a-f]{8})$/i

/**
 * Convert a CSS color value (including OKLCH tokens) into a `#rrggbb` or
 * `rgba(...)` string accepted by canvas/SVG/alphaTab consumers.
 */
export function resolveCssColorToRgba(rawColor: string | null | undefined, fallback: string): string {
  const trimmed = rawColor?.trim()
  if (!trimmed) return fallback
  if (HEX_RE.test(trimmed) || RGB_RE.test(trimmed)) return trimmed

  const ctx = getColorProbeContext()
  if (!ctx) return fallback
  try {
    ctx.clearRect(0, 0, 1, 1)
    ctx.fillStyle = '#000000'
    ctx.fillStyle = trimmed
    const normalized = ctx.fillStyle
    if (HEX_RE.test(normalized) || RGB_RE.test(normalized)) {
      return normalized
    }
    ctx.fillRect(0, 0, 1, 1)
    const data = ctx.getImageData(0, 0, 1, 1).data
    if (data && data.length >= 4 && data[3]! > 0) {
      const a = Math.round((data[3]! / 255) * 100) / 100
      return a < 1 ? `rgba(${data[0]},${data[1]},${data[2]},${a})` : `rgb(${data[0]},${data[1]},${data[2]})`
    }
  } catch {
    // Fall back when jsdom/canvas does not implement 2D rendering or OKLCH.
  }
  return fallback
}

/** Dark is the dashboard default even if the system prefers light. */
export function isLightHost(host: HTMLElement | null): boolean {
  const owner = host?.closest('[data-theme]') ?? (typeof document === 'undefined' ? null : document.documentElement)
  return owner?.getAttribute('data-theme') === 'light'
}

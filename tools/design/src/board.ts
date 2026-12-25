// Pictures side by side in one. A long page is cut into columns, so that a
// reader who sees only so many pixels sees more of the letters.
import type { Browser } from './eyes/browser.ts'

export interface Cell { readonly picture: Buffer; readonly width: number; readonly height: number; readonly label?: string }

const GAP = 24, EDGE = 1568, PIXELS = 1_500_000, LABEL = 44, MOST = 6

/** In how many columns a page is shown largest, and at what scale. */
export function folded(width: number, height: number): { readonly columns: number; readonly scale: number } {
  let best = { columns: 1, scale: 0 }
  for (let columns = 1; columns <= MOST; columns++) {
    const wide = columns * width + (columns - 1) * GAP, high = Math.ceil(height / columns)
    const scale = Math.min(1, EDGE / wide, EDGE / high, Math.sqrt(PIXELS / (wide * high)))
    if (scale > best.scale + 0.02) best = { columns, scale }
  }
  return best
}

const url = (picture: Buffer) => `data:image/webp;base64,${picture.toString('base64')}`
const escaped = (text: string) => text.replace(/[&<>"]/g, c => `&#${c.charCodeAt(0)};`)

async function shoot(browser: Browser, html: string, width: number, height: number, scale: number, format: 'png' | 'webp'): Promise<Buffer> {
  const page = await browser.open()
  try {
    await page.call('Page.enable')
    await page.call('Emulation.setScriptExecutionDisabled', { value: true })
    await page.call('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 1, mobile: false })
    const { frameTree } = await page.call('Page.getFrameTree') as { frameTree: { frame: { id: string } } }
    const loaded = page.once('Page.loadEventFired')
    await page.call('Page.setDocumentContent', { frameId: frameTree.frame.id, html })
    await loaded
    const { data } = await page.call('Page.captureScreenshot', { format, ...(format === 'webp' ? { quality: 86 } : {}), captureBeyondViewport: true, clip: { x: 0, y: 0, width, height, scale } })
    return Buffer.from(String(data), 'base64')
  } finally { await page.close() }
}

/** One page, cut into the columns that show it largest. */
export async function fold(browser: Browser, { picture, width, height }: Cell, format: 'png' | 'webp' = 'webp'): Promise<Buffer> {
  const { columns, scale } = folded(width, height), high = Math.ceil(height / columns), wide = columns * width + (columns - 1) * GAP
  const slices = Array.from({ length: columns }, (_, i) => `<div style="width:${width}px;height:${high}px;background:url(${url(picture)}) 0 ${-i * high}px/${width}px ${height}px no-repeat"></div>`)
  return shoot(browser, `<!doctype html><body style="margin:0;display:flex;gap:${GAP}px;background:#808080">${slices.join('')}</body>`, wide, high, scale, format)
}

/** Several drawings at one height, each under its label. */
export async function side(browser: Browser, cells: readonly Cell[], tallest: number, format: 'png' | 'webp' = 'webp'): Promise<Buffer> {
  const high = Math.min(tallest, Math.max(...cells.map(c => c.height))), wide = cells.reduce((n, c) => n + c.width, GAP * (cells.length + 1))
  const labels = cells.some(c => c.label) ? LABEL : 0, whole = high + labels + GAP * 2
  const scale = Math.min(1, EDGE / wide, EDGE / whole, Math.sqrt(PIXELS / (wide * whole)))
  const size = Math.round(22 / Math.max(scale, 0.25))
  const figures = cells.map(c => `<figure style="margin:0;width:${c.width}px"><figcaption style="height:${labels}px;font:600 ${size}px/${labels}px system-ui;color:#111;white-space:nowrap">${escaped(c.label ?? '')}</figcaption><div style="width:${c.width}px;height:${Math.min(high, c.height)}px;background:url(${url(c.picture)}) 0 0/${c.width}px ${c.height}px no-repeat"></div></figure>`)
  return shoot(browser, `<!doctype html><body style="margin:0;padding:${GAP}px;box-sizing:border-box;display:flex;gap:${GAP}px;background:#c8c8c8">${figures.join('')}</body>`, wide, whole, scale, format)
}

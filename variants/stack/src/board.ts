// Pictures side by side in one. A long page is cut into columns, so that a
// reader who sees only so many pixels sees more of the letters.
import type { Browser } from './eyes/browser.ts'

export interface Sized { readonly picture: Buffer; readonly width: number; readonly height: number }
export interface Cell extends Sized { readonly label: string }

// A model sees a picture of at most this many pixels, and on its longer side.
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

async function shoot(browser: Browser, html: string, width: number, height: number, scale: number): Promise<Sized> {
  const page = await browser.open()
  try {
    await page.call('Page.enable')
    await page.call('Emulation.setScriptExecutionDisabled', { value: true })
    await page.call('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 1, mobile: false })
    const { frameTree } = await page.call('Page.getFrameTree') as { frameTree: { frame: { id: string } } }
    const loaded = page.once('Page.loadEventFired')
    await page.call('Page.setDocumentContent', { frameId: frameTree.frame.id, html })
    await loaded
    const { data } = await page.call('Page.captureScreenshot', { format: 'webp', quality: 86, captureBeyondViewport: true, clip: { x: 0, y: 0, width, height, scale } })
    return { picture: Buffer.from(String(data), 'base64'), width: Math.round(width * scale), height: Math.round(height * scale) }
  } finally { await page.close() }
}

/** One page, cut into the columns that show it largest. */
export async function fold(browser: Browser, { picture, width, height }: Sized): Promise<Sized & { readonly columns: number; readonly scale: number }> {
  const { columns, scale } = folded(width, height), high = Math.ceil(height / columns), wide = columns * width + (columns - 1) * GAP
  if (columns === 1 && scale === 1) return { picture, width, height, columns, scale }
  const slices = Array.from({ length: columns }, (_, i) => `<div style="width:${width}px;height:${high}px;background:url(${url(picture)}) 0 ${-i * high}px/${width}px ${height}px no-repeat"></div>`)
  return shoot(browser, `<!doctype html><body style="margin:0;display:flex;gap:${GAP}px;background:#808080">${slices.join('')}</body>`, wide, high, scale).then(made => ({ ...made, columns, scale }))
}

/**
 * Several drawings beside each other, each under its label. They are as large
 * as their widths allow; what of a long page finds no room then is left out,
 * and its label says so.
 */
export async function side(browser: Browser, cells: readonly Cell[]): Promise<Sized> {
  const wide = cells.reduce((n, c) => n + c.width, GAP * (cells.length + 1)), scale = Math.min(1, EDGE / wide)
  // The labels are as large to a reader whatever the scale.
  const labels = Math.round(LABEL / scale), room = Math.floor(Math.min(EDGE / scale, PIXELS / (wide * scale ** 2))) - labels - GAP * 2
  const high = Math.min(room, Math.max(...cells.map(c => c.height)))
  const figures = cells.map(({ picture, width, height, label }) => {
    const shown = Math.min(high, height), cut = shown < height ? ` (its first ${shown} of ${height}px)` : ''
    return `<figure style="width:${width}px"><figcaption>${escaped(label + cut)}</figcaption>` +
      `<div style="width:${width}px;height:${shown}px;background:url(${url(picture)}) 0 0/${width}px ${height}px no-repeat"></div></figure>`
  })
  const style = `body { margin: 0; padding: ${GAP}px; box-sizing: border-box; display: flex; gap: ${GAP}px; background: #c8c8c8; }
    figure { margin: 0; }
    figcaption { height: ${labels}px; font: 600 ${Math.round(20 / scale)}px/${labels}px system-ui; color: #111; white-space: nowrap; overflow: hidden; }`
  return shoot(browser, `<!doctype html><style>${style}</style><body>${figures.join('')}</body>`, wide, high + labels + GAP * 2, scale)
}

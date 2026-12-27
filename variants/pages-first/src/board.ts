// Pictures side by side in one. A long page is cut into columns, so that a
// reader who sees only so many pixels sees more of the letters.
import type { Browser } from './eyes/browser.ts'
import type { Frame, Region } from './eyes/look.ts'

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

/** A picture, or a part of one, as it is or blurred. */
interface Glimpse extends Cell {
  /** Of a part: how large the whole picture is in the same measure, and where in it the part begins. */
  readonly within?: Region
  readonly blur?: number
}

export interface Sheet extends Sized {
  /** At how much of its size the smallest of the pictures is shown, and the largest. */
  readonly shown: readonly [least: number, most: number]
}

/**
 * Pictures in sets, such as one before something happened and one after it. As
 * many of these sets stand in a row as find room. One that finds none in a row
 * of its own is made smaller, and all of them are where there are too many.
 */
export async function sets(browser: Browser, all: readonly (readonly Glimpse[])[]): Promise<Sheet> {
  // In the widest of the fonts that systems have for their own words, a letter of a label takes 0.7 of its size.
  const NEAR = 8, STEP = 0.95, LETTER = 14
  const fitted = all.map(set => {
    const between = NEAR * (set.length - 1), wide = set.reduce((sum, { width }) => sum + width, 0)
    return { set, between, fits: Math.min(1, (EDGE - 2 * GAP - between) / wide) }
  })
  const lay = (scale: number) => {
    let x = GAP, y = GAP, high = 0, width = 0
    const cells = fitted.flatMap(({ set, between, fits }) => {
      const drawn = set.map(({ picture, label, width, height, within = { x: 0, y: 0, width, height }, blur = 0 }, i) => {
        const by = fits * scale, w = Math.max(1, Math.floor(width * by)), h = Math.max(1, Math.floor(height * by))
        // A label goes on over the next picture where that has none.
        return { picture, label, within, by, blur: blur * by, w, h, room: set[i + 1]?.label === '' ? w : Math.max(w, label.length * LETTER) }
      })
      const wide = drawn.reduce((sum, { room }) => sum + room, between)
      if (x > GAP && x + wide > EDGE - GAP) { x = GAP; y += high + GAP; high = 0 }
      const placed = drawn.map(one => { const at = { ...one, x, y }; x += one.room + NEAR; return at })
      x += GAP - NEAR
      width = Math.max(width, x)
      high = Math.max(high, ...drawn.map(({ h }) => LABEL + h))
      return placed
    })
    return { cells, width, height: y + high + GAP }
  }
  let scale = 1, sheet = lay(scale)
  while (sheet.height > EDGE || sheet.width * sheet.height > PIXELS) { scale *= STEP; sheet = lay(scale) }
  const { cells, width, height } = sheet, sizes = fitted.map(({ fits }) => fits * scale)
  // What is seen through a blurred pane keeps its edges. A picture that is blurred itself mixes there with what is around it.
  const figures = cells.map(({ picture, label, within, by, blur, x, y, w, h }) => `<figure style="left:${x}px;top:${y}px"><figcaption>${escaped(label)}</figcaption>` +
    `<div style="width:${w}px;height:${h}px;background:url(${url(picture)}) ${-within.x * by}px ${-within.y * by}px/${within.width * by}px ${within.height * by}px no-repeat">${blur ? `<div style="height:100%;backdrop-filter:blur(${blur}px)"></div>` : ''}</div></figure>`)
  const style = `body { margin: 0; background: #c8c8c8; } figure { position: absolute; margin: 0; }
    figcaption { height: ${LABEL}px; font: 600 20px/${LABEL}px system-ui; color: #111; white-space: nowrap; }`
  return { ...(await shoot(browser, `<!doctype html><style>${style}</style><body>${figures.join('')}</body>`, width, height, 1)), shown: [Math.min(...sizes), Math.max(...sizes)] }
}

/** A name and, under it, how far the page goes on. */
const NAMES = 48
/** In how many columns pages of one size are shown largest, and at what scale. */
export function tiled(count: number, { width, height }: Pick<Frame, 'width' | 'height'>): { readonly columns: number; readonly scale: number } {
  let best = { columns: 1, scale: 0 }
  for (let columns = 1; columns <= count; columns++) {
    const rows = Math.ceil(count / columns), area = (scale: number) => (columns * (width * scale + GAP) + GAP) * (rows * (height * scale + NAMES + GAP) + GAP)
    let scale = Math.min(1, ((EDGE - GAP) / columns - GAP) / width, ((EDGE - GAP) / rows - GAP - NAMES) / height)
    while (area(scale) > PIXELS) scale *= 0.98
    if (scale >= best.scale) best = { columns, scale }
  }
  return best
}

/** The first screens of some pages in their order, as large as they find room together. Tells where each of them lies. */
export async function spread(browser: Browser, frame: Pick<Frame, 'width' | 'height'>, pages: readonly Cell[]): Promise<Sized & { readonly scale: number; readonly at: readonly Region[] }> {
  const { columns, scale } = tiled(pages.length, frame), width = Math.floor(frame.width * scale), height = Math.floor(frame.height * scale)
  const at = pages.map((_, i): Region => ({ x: GAP + (i % columns) * (width + GAP), y: GAP + NAMES + Math.floor(i / columns) * (height + NAMES + GAP), width, height }))
  const figures = pages.map((page, i) => {
    const more = page.height - frame.height
    return `<figure style="left:${at[i]!.x}px;top:${at[i]!.y - NAMES}px"><b>${escaped(page.label)}</b><span>${more > 0 ? `+${more}px below` : ''}</span>` +
      `<div style="background:url(${url(page.picture)}) 0 0/${page.width * scale}px ${page.height * scale}px no-repeat"></div></figure>`
  })
  const style = `body { margin: 0; background: #c8c8c8; } figure { position: absolute; margin: 0; width: ${width}px; color: #111; }
    b, span { display: block; height: ${NAMES / 2}px; font: 600 20px/${NAMES / 2}px system-ui; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; } span { font-size: 16px; font-weight: 400; }
    div { height: ${height}px; }`
  const wide = GAP + columns * (width + GAP), high = GAP + Math.ceil(pages.length / columns) * (height + NAMES + GAP)
  return { ...(await shoot(browser, `<!doctype html><style>${style}</style><body>${figures.join('')}</body>`, wide, high, 1)), scale, at }
}

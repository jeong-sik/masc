// Why a poster with letters of 192px is said to look otherwise where nobody changed it.
// Draws it again as it is, and with changes that stand elsewhere, and holds the pictures
// against each other point by point: how many points differ in a tile, and by how much.
//
//   node run/poster.mjs [the sources of the engine, src if nothing is said]
import { readFile } from 'node:fs/promises'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
const engine = join(import.meta.dirname, '..', process.argv[2] ?? 'src'), from = path => import(pathToFileURL(join(engine, path)).href)
const { compose } = await from('compose.ts'), { startBrowser } = await from('eyes/browser.ts'), { draw } = await from('eyes/look.ts'), { findBrowser } = await from('find-browser.ts'), { readFrame } = await from('frames.ts')
const html = await readFile(new URL('./poster.html', import.meta.url), 'utf8'), swap = (a, b) => { if (!html.includes(a)) throw new Error(a); return html.replace(a, b) }
const CHANGES = {
  'as it is': html,
  'a line before .when': swap('<p class="when">', '<p>one more line</p><p class="when">'),
  '.who centred': swap('text-align:right', 'text-align:center'),
  'the last li gone': swap('<li>Soup by whoever has a pot</li>', ''),
  '.turn in another colour': swap('transform-origin:right bottom', 'transform-origin:right bottom;color:#9ad'),
}
const TILE = 32, eyes = await startBrowser(await findBrowser(undefined))
const shot = async (page, size) => {
  const drawing = await draw(eyes, compose({ html: page, lang: 'en', css: '', parts: [], assets: new Map() }).drawn)
  try { const { nodes } = await drawing.see(readFrame(size)); return { nodes, pixels: await drawing.pixels() } } finally { await drawing.close() }
}
const tilesOf = (a, b) => {
  const found = new Map(), { width, channels } = a, height = Math.min(a.height, b.height)
  for (let y = 0; y < height; y++) for (let x = 0; x < width; x++) {
    let most = 0
    for (let c = 0; c < 3; c++) most = Math.max(most, Math.abs(a.data[(y * width + x) * channels + c] - b.data[(y * width + x) * channels + c]))
    if (!most) continue
    const at = `${Math.floor(x / TILE)},${Math.floor(y / TILE)}`, t = found.get(at) ?? { points: 0, most: 0 }
    t.points++; t.most = Math.max(t.most, most); found.set(at, t)
  }
  return found
}
try {
  for (const size of ['1280', '390']) {
    const base = await shot(html, size)
    for (const [name, page] of Object.entries(CHANGES)) {
      const now = await shot(page, size), tiles = tilesOf(base.pixels, now.pixels), by = new Map()
      for (const [at, { points, most }] of tiles) {
        const [column, row] = at.split(',').map(Number), x = (column + 0.5) * TILE, y = (row + 0.5) * TILE
        const [e] = base.nodes.filter(n => Math.abs(x - n.x - n.w / 2) <= (n.w + TILE) / 2 && Math.abs(y - n.y - n.h / 2) <= (n.h + TILE) / 2).sort((p, q) => p.w * p.h - q.w * q.h)
        const key = e ? `${e.mark} ${e.tag} ${JSON.stringify(e.words.slice(0, 20))}` : 'nothing', one = by.get(key) ?? { tiles: 0, points: 0, most: 0 }
        one.tiles++; one.points += points; one.most = Math.max(one.most, most); by.set(key, one)
      }
      console.log(`${size} ${name}: ${tiles.size} tiles differ`)
      for (const [key, one] of by) console.log(`    ${key}: ${one.tiles} tiles, ${one.points} points, by ${one.most} of 255 at most`)
    }
  }
} finally { await eyes.close() }

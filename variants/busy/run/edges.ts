// What colour the last row and the last column of a small picture have, where the page ends within them: taken as it was
// until now, and as the engine takes it. The page has one colour, but for a small box that changes before each picture.
//   node run/edges.ts
import { startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import { type Pixels, readPng } from '../src/eyes/png.ts'
import { findBrowser } from '../src/find-browser.ts'

const TIMES = 25, SIZES = [[390, 844, 901], [600, 500, 500], [1440, 900, 1001]] as const, SCALES = [1 / 2, 1 / 4, 1 / 8]
const eyes = await startBrowser((await findBrowser(undefined))!)
const hex = ({ data, channels, width }: Pixels, x: number, y: number) => `#${[0, 1, 2].map(c => data[(y * width + x) * channels + c]!.toString(16).padStart(2, '0')).join('')}`
const edgesOf = (p: Pixels) => `${p.width}x${p.height}, last row ${hex(p, 1, p.height - 1)}, last column ${hex(p, p.width - 1, 1)}`
try {
  for (const [width, height, long] of SIZES) {
    const page = await draw(eyes, `<!doctype html><style>body{margin:0;height:${long}px;background:#b5532a} i{position:absolute;left:40px;top:40px;width:80px;height:80px;background:#000}</style><i></i>`)
    const { palette } = await page.see({ width, height, fixed: false, dark: false })
    console.log(`a page of ${width}x${long}px on a screen ${height}px high, all #b5532a: its colours are ${palette.map(p => `${p.hex} ${(p.share * 100).toFixed(2)}%`).join(', ')}`)
    for (const scale of SCALES) for (const [part, high] of [['page', long], ['screen', height]] as const) {
      const clip = { x: 0, y: 0, width, height: high }, before = new Map<string, number>(), now = new Map<string, number>()
      for (let i = 0; i < TIMES; i++) {
        await page.run((n: number) => { document.querySelector('i')!.style.background = n % 2 ? '#fff' : '#000' }, i)
        const { data } = await page.call('Page.captureScreenshot', { format: 'png', optimizeForSpeed: true, captureBeyondViewport: true, clip: { ...clip, scale } })
        for (const [seen, picture] of [[before, readPng(Buffer.from(String(data), 'base64'))], [now, await page.pixels(clip, scale)]] as const) seen.set(edgesOf(picture), (seen.get(edgesOf(picture)) ?? 0) + 1)
      }
      const told = (seen: Map<string, number>) => [...seen].map(([edges, n]) => `${edges} (${n} times)`).join(' | ')
      console.log(`  the ${part} at 1/${1 / scale}: before ${told(before)}\n    now ${told(now)}`)
    }
    await page.close()
  }
  console.log(`${process.platform}, ${eyes.product}`)
} finally { await eyes.close() }

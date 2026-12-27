// node run/empty.ts: draws each of these plain red pictures twice, from an AVIF
// that the tools of macOS made and from the PNG that it was made of. Where a
// browser leaves the place of one white, that has to be told, and else nothing.
import { readdir, readFile } from 'node:fs/promises'
import { compose } from '../src/compose.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import { findBrowser } from '../src/find-browser.ts'
import { frameOf } from '../src/serve/draft.ts'
import { ended } from './held.ts'

const WIDTH = 200, HEIGHT = 100
/** What the browser says of the picture itself. Runs inside the page. */
async function asked(): Promise<object> {
  const img = document.images[0]!, { complete, naturalWidth, naturalHeight } = img
  return { complete, naturalWidth, naturalHeight, decode: await img.decode().then(() => 'done', (e: Error) => e.name) }
}
const browser = await startBrowser((await findBrowser(undefined))!), folder = new URL('./empty/', import.meta.url)
async function see(file: string) {
  const data = (await readFile(new URL(file, folder))).toString('base64'), html = `<body style="margin:0;background:#fff"><img alt="" style="display:block;width:${WIDTH}px;height:${HEIGHT}px" src="data:image/${file.split('.').at(-1)};base64,${data}"><p>Bread</p></body>`
  const drawing = await draw(browser, compose({ html, css: '', lang: 'en', parts: [], assets: new Map() }).drawn)
  try {
    const { measured } = await drawing.see(frameOf('390')), { data: points, width, channels } = await drawing.pixels(), at = (HEIGHT / 2 * width + WIDTH / 2) * channels
    // White has as much of green as of red.
    return { isEmpty: points[at + 1]! > 200, told: measured.filter(m => m.check === 'picture' && m.say).map(m => m.say), says: await drawing.run(asked) }
  } finally { await drawing.close() }
}
let failed = 0
const files = (await readdir(folder)).filter(f => /\.(?:avif|png)$/.test(f)).toSorted()
for (const file of files) {
  const { isEmpty, told, says } = await see(file), isRight = isEmpty === told.length > 0
  if (!isRight) failed++
  console.log(`${isRight ? '' : 'FAILED '}${file}: ${isEmpty ? 'nothing is drawn' : 'it is drawn'}, ${told.length ? `told: ${told.join('; ')}` : 'nothing told'}; ${JSON.stringify(says)}`)
}
await browser.close()
ended(failed, files.length, 'pictures failed')

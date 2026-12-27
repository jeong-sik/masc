// Opens the pages of an unpacked release from the disk, and holds them against
// the drawings that lie in it.
import { mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { startBrowser } from '../src/eyes/browser.ts'
import { QUALITY } from '../src/eyes/look.ts'
import { findBrowser } from '../src/find-browser.ts'
import { frameOf } from '../src/serve/draft.ts'
import { lengthOf } from '../src/frames.ts'
import { fineness } from '../src/studio.ts'
import { visit } from '../test/visit.ts'

const [release = '', out = ''] = process.argv.slice(2), eyes = await startBrowser((await findBrowser(undefined))!)
await mkdir(out, { recursive: true })
try {
  for (const drawing of (await readdir(join(release, 'drawings'))).sort()) for (const file of ['page.html', 'sheet.html']) {
    const name = drawing.replace('.webp', '').replace('-', ' '), frame = frameOf(name), page = await visit(eyes, join(release, file), name)
    const { long, fonts } = await page.run(() => ({ long: document.documentElement.scrollHeight, fonts: [...document.fonts].map(f => `${f.family} ${f.weight} ${f.status}`) }))
    const whole = { x: 0, y: 0, width: frame.width, height: lengthOf(frame, long) }
    const { data } = await page.call('Page.captureScreenshot', { format: 'webp', quality: QUALITY, captureBeyondViewport: true, clip: { ...whole, scale: fineness({ frame, whole }) } })
    await page.close()
    const picture = Buffer.from(String(data), 'base64'), same = picture.equals(await readFile(join(release, 'drawings', drawing)))
    if (!same) { process.exitCode = 1; await writeFile(join(out, `${file}.${drawing}`), picture); await writeFile(join(out, `drawing.${drawing}`), await readFile(join(release, 'drawings', drawing))) }
    console.log(`${file} at ${name}: ${same ? 'the drawing, to the last byte' : 'ANOTHER PICTURE'}; ${fonts.join(', ')}`)
  }
} finally { await eyes.close() }

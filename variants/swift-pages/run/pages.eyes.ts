// Writes the example pages as SwiftUI, with where Chromium has everything at three widths.
import { mkdir, readFile, writeFile } from 'node:fs/promises'
import { dirname, join } from 'node:path'
import { startBrowser } from '../src/eyes/browser.ts'
import type { Area, LayoutBox } from '../src/eyes/layout.ts'
import { openFetcher } from '../src/fetch.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts, withCustomFound } from '../src/fonts.ts'
import { readFrame } from '../src/frames.ts'
import { typeFor } from '../src/native/code.ts'
import { swiftFiles } from '../src/native/swift/files.ts'
import { screenOf } from '../src/native/tree.ts'
import { dressed } from '../src/native/typeface.ts'
import { isWords } from '../src/native/words.ts'
import { openHand } from '../src/studio.ts'
import { wantedBy } from '../src/wanted.ts'

const [out, ...pages] = process.argv.slice(2) as [string, ...string[]], WIDTHS = [360, 390, 430]
const browser = await startBrowser((await findBrowser(undefined))!), fonts = openFonts('/tmp/design-fonts'), fetcher = openFetcher(fonts), hand = openHand(browser, fonts)
const areas = (box: LayoutBox, all: Record<string, Area> = {}): Record<string, Area> => { if (box.mark && box.at) all[box.mark] = box.at; for (const kid of box.kids) if (!isWords(kid)) areas(kid, all); return all }
for (const name of pages) {
  const html = await readFile(join('scripts/planted', `${name}.html`), 'utf8')
  await fetcher.bring(wantedBy([html], new Map()))
  const job = { html, lang: 'ko', foundation: undefined, parts: [], assets: new Map(), frames: [] }, at390 = readFrame('390')!
  const { screen: read, lost } = screenOf(await hand.layout(job, at390), { frame: at390, pictureAt: () => undefined })
  const from = performance.now(), { screen, faces, lost: unset } = await dressed(read, withCustomFound(fonts, [])), made = performance.now() - from, { files, fonts: worn, lost: unsaid } = swiftFiles({ name, screen, faces, named: new Map(), tells: true }), put = async (file: string, data: string | Buffer) => { await mkdir(dirname(join(out, name, file)), { recursive: true }); await writeFile(join(out, name, file), data) }
  for (const [file, data] of files) await put(file, data)
  for (const face of worn) await put(`Fonts/${face.file}`, face.font.bytes)
  await put('main.swift', `import SwiftUI\n\nlet content: @MainActor (CGFloat) -> AnyView = { width in AnyView(${typeFor(name)}Content()) }, ground = Color(0x${screen.ground.slice(1).toUpperCase()})\nMainActor.assumeIsolated { check() }\n`)
  const was: Record<string, Record<string, Area>> = {}
  for (const width of WIDTHS) was[width] = areas(await hand.layout(job, readFrame(`${width}`)!))
  await put('was.json', JSON.stringify(was))
  await put('screen.json', JSON.stringify(screen))
  await put('lost.txt', [...lost, ...unset, ...unsaid].map(l => `${l.outcome} ${l.what}: ${l.say}`).join('\n'))
  await put('was.390.webp', (await hand.make({ ...job, frames: [at390] })).shown[0]!.picture)
  console.log(name, [...files.keys()].length, 'files', `fonts in ${made.toFixed(0)} ms:`, [...faces.values()].map(f => `${f.file} ${(f.font.bytes.length / 1e6).toFixed(1)}MB scale ${f.scale.toFixed(3)} middle ${f.middle?.toFixed(3)}`).join('; '))
}
await browser.close()

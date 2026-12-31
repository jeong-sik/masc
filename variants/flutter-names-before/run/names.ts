// Writes one small page as a package for Flutter under several names of a design, the way a release has it.
import { mkdir, writeFile } from 'node:fs/promises'
import { dirname, join } from 'node:path'
import { componentsOf } from '../src/carry/components/part.ts'
import { laidOn, nativeOf, phoneAmong } from '../src/carry/native.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { openFetcher } from '../src/fetch.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts, withCustomFound } from '../src/fonts.ts'
import { packageFor } from '../src/native/flutter/code.ts'
import { openHand } from '../src/studio.ts'
import { wantedBy } from '../src/wanted.ts'

const [out, ...names] = process.argv.slice(2) as [string, ...string[]], PHONE = phoneAmong([])!
const html = '<style>body { margin: 0; font: 400 16px/24px "Noto Sans KR"; color: #2b1a10; background: #fff } main { padding: 20px } button { border: 0; padding: 12px 16px; background: #b06c34; color: #fff; font: inherit }</style><main><h1>느린 빵</h1><p>오늘 구운 빵이에요</p><button>주문하기</button><label>메모 <input></label><svg width="24" height="24" viewBox="0 0 9 9"><path d="M1 1h7v7z"/></svg></main>'
const browser = await startBrowser((await findBrowser(undefined))!), fonts = openFonts('/tmp/design-fonts'), hand = openHand(browser, fonts)
const job = { html, lang: 'ko', foundation: undefined, parts: [], assets: new Map(), frames: [] }
await openFetcher(fonts).bring(wantedBy([html], new Map()))
const laid = await laidOn(PHONE, frame => hand.layout(job, frame)), components = componentsOf([], html).components
for (const name of names) {
  const { files } = await nativeOf({ name, phone: { ...laid, fonts: withCustomFound(fonts, []) }, source: { sheet: html, lang: job.lang, parts: [], components }, values: undefined, tells: false, pictures: new Map(), svgs: new Map() })
  for (const [file, data] of files) if (/^(?:lib|fonts|pictures)\/|^pubspec\.yaml$/.test(file)) { const to = join(out, name, file); await mkdir(dirname(to), { recursive: true }); await writeFile(to, data) }
  await writeFile(join(out, name, 'package.txt'), packageFor(name))
  console.log(name, packageFor(name), [...files.keys()].filter(file => file.startsWith('lib/')).join(' '))
}
await browser.close()

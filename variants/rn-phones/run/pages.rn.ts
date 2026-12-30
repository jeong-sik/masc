// Writes the example pages as React Native, with where Chromium has everything at three widths.
import { existsSync } from 'node:fs'
import { mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import { dirname, join } from 'node:path'
import { handed, SVG } from '../src/carry/pictures.ts'
import { dataUrl } from '../src/compose.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import type { Area, LayoutBox } from '../src/eyes/layout.ts'
import { openFetcher } from '../src/fetch.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts, withCustomFound } from '../src/fonts.ts'
import { readFrame } from '../src/frames.ts'
import { typeFor } from '../src/native/code.ts'
import { reactNativeFiles } from '../src/native/react-native/files.ts'
import { screenOf } from '../src/native/tree.ts'
import { leadOf, nodesOf } from '../src/native/screen.ts'
import { dressed, faceKey } from '../src/native/typeface.ts'
import { isWords } from '../src/native/words.ts'
import { openHand } from '../src/studio.ts'
import { wantedBy } from '../src/wanted.ts'

const [out, ...pages] = process.argv.slice(2) as [string, ...string[]], WIDTHS = [360, 390, 430]
const TYPES: Readonly<Record<string, string>> = { jpg: 'image/jpeg', png: 'image/png', webp: 'image/webp', avif: 'image/avif', svg: SVG }
const browser = await startBrowser((await findBrowser(undefined))!), fonts = openFonts('/tmp/design-fonts'), fetcher = openFetcher(fonts), hand = openHand(browser, fonts)
const areas = (box: LayoutBox, all: Record<string, Area> = {}): Record<string, Area> => { if (box.mark && box.at) all[box.mark] = box.at; for (const kid of box.kids) if (!isWords(kid)) areas(kid, all); return all }
for (const name of pages) {
  const own = existsSync(join('run', `${name}.html`)), html = await readFile(join(own ? 'run' : 'scripts/planted', `${name}.html`), 'utf8')
  const assets = new Map(await Promise.all((own ? await readdir(join('run', name)) : []).map(async file => [file, { name: file, type: TYPES[file.split('.').at(-1)!]!, data: await readFile(join('run', name, file)) }] as const)))
  await fetcher.bring(wantedBy([html], new Map()))
  const job = { html, lang: 'ko', foundation: undefined, parts: [], assets, frames: [] }, at390 = readFrame('390')!
  const pictures = new Map([...assets.values()].map(({ name: file, type, data }) => [dataUrl(type, data), file])), svgs = new Map([...assets.values()].flatMap(one => (one.type === SVG ? [[one.name, handed(one.name, one).data.toString()] as const] : [])))
  const { screen: read, lost } = screenOf(await hand.layout(job, at390), { frame: at390, pictureAt: address => {
    const known = pictures.get(address), [, type, text = ''] = /^data:(image\/svg\+xml),([^]*)$/.exec(address) ?? []
    if (known || !type) return known
    const file = `styles-${pictures.size}.svg`; pictures.set(address, file); svgs.set(file, decodeURIComponent(text)); return file
  } })
  const { screen, faces, lost: unset } = await dressed(read, withCustomFound(fonts, []), () => new Map()), made = reactNativeFiles({ name, screen, faces, named: new Map(), svgs, tells: true })
  const put = async (file: string, data: string | Buffer) => { await mkdir(dirname(join(out, name, file)), { recursive: true }); await writeFile(join(out, name, file), data) }
  for (const [file, data] of made.files) await put(file, data)
  // A file is made for one design: two of them have other spaces and lines under the same name.
  for (const face of made.fonts) { await put(`../fonts/${face.file}`, face.font.bytes); await put(`fonts/${face.file}`, face.font.bytes) }
  for (const file of made.pictures) await put(`../pictures/${file}`, assets.get(file)!.data)
  await put('entry.tsx', `import { AppRegistry } from 'react-native'\nimport { SafeAreaProvider } from 'react-native-safe-area-context'\nimport { ${typeFor(name)}Screen } from './${typeFor(name)}Screen'\n\nconst Page = () => <SafeAreaProvider initialMetrics={{ insets: { top: 0, right: 0, bottom: 0, left: 0 }, frame: { x: 0, y: 0, width: 390, height: 844 } }}><${typeFor(name)}Screen /></SafeAreaProvider>\nAppRegistry.registerComponent('Screen', () => Page)\nAppRegistry.runApplication('Screen', { rootTag: document.getElementById('root')! as never })\n`)
  await put('faces.css', made.fonts.map(face => `@font-face { font-family: '${face.postscript}'; src: url('./fonts/${face.file}') }`).join('\n'))
  const was: Record<string, Record<string, Area>> = {}
  for (const width of WIDTHS) was[width] = areas(await hand.layout(job, readFrame(`${width}`)!))
  await put('was.json', JSON.stringify(was))
  // Lines that are lower than their letters get room above and below, which their margins take back.
  await put('over.json', JSON.stringify(Object.fromEntries(nodesOf(screen).flatMap(node => { if (node.is !== 'words' || !node.mark) return []; const over = Math.max(...node.runs.map(({ type }) => (faces.get(faceKey(type))?.tall ?? 1.2) * type.size)) - leadOf(node.runs); return over > 0.5 ? [[node.mark, over]] : [] }))))
  await put('lost.txt', [...lost, ...unset, ...made.lost].map(l => `${l.outcome} ${l.what}: ${l.say}`).join('\n'))
  await put('was.390.webp', (await hand.make({ ...job, frames: [at390] })).shown[0]!.picture)
  console.log(name, [...made.files.keys()].join(' '), 'fonts', made.fonts.map(f => f.file).join(' '))
}
await browser.close()

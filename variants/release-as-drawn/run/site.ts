// Does what DESIGN.md says, word for word, as somebody who got the release: puts
// its lines into a page of another site and into a site of React. The site of
// React is held against the drawings, and all that React says about it is told.
import { mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { build } from 'esbuild'
import { startBrowser, type Page } from '../src/eyes/browser.ts'
import { QUALITY } from '../src/eyes/look.ts'
import { findBrowser } from '../src/find-browser.ts'
import { lengthOf } from '../src/frames.ts'
import { frameOf } from '../src/serve/draft.ts'
import { fineness } from '../src/studio.ts'
import { visit } from '../test/visit.ts'

const [site = '', name = '', out = ''] = process.argv.slice(2), release = join(site, name), guide = await readFile(join(release, 'DESIGN.md'), 'utf8')
/** The lines of code in that language that the guide has. */
const lines = (language: string) => new RegExp(`^(\`{3,})${language}\\n([^]*?)\\n\\1$`, 'm').exec(guide)?.[2] ?? ''
const lang = /<html[^>]* lang="([^"]+)"/.exec(await readFile(join(release, 'sheet.html'), 'utf8'))?.[1] ?? ''
const head = `<meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">`
const wrong = (say: string) => { process.exitCode = 1; console.log(`NOT RIGHT: ${say}`) }
await mkdir(out, { recursive: true })

// React says what it has to say to the console, and a page keeps it here.
const KEEPS = `<script>var SAID = []; for (const kind of ['error', 'warn']) console[kind] = (...all) => SAID.push(kind + ': ' + all.map(String).join(' ').slice(0, 900)); addEventListener('error', e => SAID.push('thrown: ' + e.message))</script>`
const written = lines('tsx'), page = /import \{ (\w+) \} from/.exec(written)?.[1], inPage = lines('html')
if (!page) { wrong('DESIGN.md has no lines for React'); process.exit() }
await writeFile(join(site, `${name}.tsx`), `${written}\nimport { StrictMode } from 'react'\nimport { createRoot } from 'react-dom/client'\n\ncreateRoot(document.getElementById('root')!).render(<StrictMode><${page} /></StrictMode>)\n`)
await build({
  entryPoints: [join(site, `${name}.tsx`)], bundle: true, outdir: join(release, 'built'), jsx: 'automatic', jsxDev: true, format: 'iife', loader: { '.woff2': 'file', '.svg': 'file' }, logLevel: 'warning',
  // A page on a disk may load no modules, so the script says by itself where it lies. That is beside components/, as its files are written to stand.
  define: { 'import.meta.url': 'HERE', 'process.env.NODE_ENV': '"development"' }, banner: { js: 'var HERE = document.currentScript.src;' },
})
await writeFile(join(site, `${name}.html`), `<!doctype html>\n<html lang="${lang}"><head>${head}${KEEPS}<link rel="stylesheet" href="${name}/built/${name}.css"><script src="${name}/built/${name}.js" defer></script></head><body><div id="root" style="display: contents"></div></body></html>\n`)

interface Clip { readonly x: number; readonly y: number; readonly width: number; readonly height: number; readonly scale: number }
const eyes = await startBrowser((await findBrowser(undefined))!)
const allOf = async (shown: Page, frame: string): Promise<Clip> => {
  const asked = frameOf(frame), long = await shown.run(() => document.documentElement.scrollHeight), whole = { x: 0, y: 0, width: asked.width, height: lengthOf(asked, long) }
  return { ...whole, scale: fineness({ frame: asked, whole }) }
}
const shoot = async (shown: Page, clip: Clip): Promise<Buffer> => {
  const { data } = await shown.call('Page.captureScreenshot', { format: 'webp', quality: QUALITY, captureBeyondViewport: true, clip })
  return Buffer.from(String(data), 'base64')
}
/** The addresses of a page that no picture came from, and how many it asks for. An image without an address asks for none: nothing filled its hole. */
const emptyIn = (shown: Page) => shown.run(async () => {
  const all = [...document.images].filter(i => i.getAttribute('src')), came = await Promise.all(all.map(i => i.decode().then(() => true, () => false)))
  return { all: all.length, none: all.flatMap((i, at) => (came[at] ? [] : [i.getAttribute('src') ?? ''])) }
})
try {
  const said = new Set<string>()
  for (const drawing of (await readdir(join(release, 'drawings'))).sort()) {
    const frame = drawing.replace('.webp', '').replace('-', ' '), shown = await visit(eyes, join(site, `${name}.html`), frame)
    // React draws in its own time, after the page has been read.
    for (const one of await shown.run(async () => {
      for (let turns = 0; turns < 250 && !document.getElementById('root')?.firstElementChild; turns++) await new Promise(done => setTimeout(done, 20))
      document.body.getBoundingClientRect()
      const worn = [...document.querySelectorAll('*')].flatMap(e => [...getComputedStyle(e).backgroundImage.matchAll(/url\("([^"]+)"\)/g)].map(([, src]) => Object.assign(new Image(), { src }).decode()))
      await Promise.all([document.fonts.ready, ...worn, ...[...document.images].map(i => i.decode().catch(() => { (globalThis as unknown as { SAID: string[] }).SAID.push(`no picture: ${i.src}`) }))])
      return (globalThis as unknown as { SAID: string[] }).SAID
    })) said.add(one)
    const clip = await allOf(shown, frame), picture = await shoot(shown, clip), drawn = await readFile(join(release, 'drawings', drawing))
    if (picture.equals(drawn)) console.log(`${name} in React at ${frame}: the drawing, to the last byte`)
    else {
      // A value beside words is a text of its own in React, and a browser rounds the width of every text up to a 64th
      // of a px. What follows it can stand that much aside, which moves the edge of a box by a whole point where it
      // was about to go there. That is all that may differ: with the texts joined, as the page has them, nothing does.
      const cuts = await shown.run(() => {
        const texts = () => { const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT); let all = 0; while (walker.nextNode()) all++; return all }, before = texts()
        document.body.normalize()
        return before - texts()
      })
      if ((await shoot(shown, clip)).equals(drawn)) console.log(`${name} in React at ${frame}: the drawing, to the last byte, once ${cuts} texts are joined to those before them`)
      else wrong(`${name} in React at ${frame} is ANOTHER PICTURE, also with ${cuts} texts joined to those before them`)
      await writeFile(join(out, `react.${drawing}`), picture); await writeFile(join(out, `drawing.${drawing}`), drawn)
    }
    await shown.close()
  }
  console.log(said.size ? `React says:\n${[...said].map(one => `  ${one}`).join('\n')}` : 'React has nothing to say')

  if (inPage) {
    // The site has styles of its own, under the names that the parts have too, and takes the space from every element.
    const inner = (file: string) => readFile(join(release, file), 'utf8'), names = [...inPage.matchAll(/components\/([\w-]+)\.js/g)].map(m => m[1]!)
    const classes = [...new Set((await Promise.all(names.map(n => inner(`parts/${n}.html`)))).flatMap(html => [...html.matchAll(/class="([\w -]+)/g)].flatMap(m => m[1]!.trim().split(/\s+/))))]
    const OWN = `<style>* { margin: 0; padding: 0 } body { padding: 24px; font: 16px/1.5 serif; background: rgb(250, 250, 210); color: rgb(0, 0, 100) } p, h2, ul { margin-top: 12px } ${classes.map(c => `.${c.replace(/^\d/, d => `\\3${d} `)} { outline: 1px dotted rgb(0, 0, 100) }`).join(' ')}</style>`
    const around = (id: string) => `<section id="${id}"><h2>Words of the site</h2><p class="${classes.join(' ')}">A line of it, with <a href="#a">a link</a>.</p><ul><li>one</li><li>two</li></ul></section>`
    const shownWith = async (file: string, lines: string) => {
      await writeFile(join(site, file), `<!doctype html>\n<html lang="${lang}"><head>${head}<title>Another site</title></head>\n<body>${around('before')}\n${lines}\n${around('after')}${OWN}</body></html>\n`)
      const shown = await visit(eyes, join(site, file), '390')
      const found = await shown.run((names: readonly string[]) => ({
        undrawn: names.filter(one => ![...document.querySelectorAll(one)].some(e => e.hasAttribute('data-drawn'))), leaves: names.filter(one => [...document.querySelectorAll(one)].some(e => getComputedStyle(e).display !== 'contents')),
        around: [...document.querySelectorAll('section, section *')].map(e => { const style = getComputedStyle(e); return [...style].filter(name => !/^(?:perspective|transform)-origin$/.test(name)).map(name => `${name}: ${style.getPropertyValue(name)}`).join('; ') }),
        words: (document.querySelector('[data-wear]') ?? document.body).textContent!.replace(/\s+/g, ' ').trim(),
      }), names)
      await writeFile(join(out, `${file}.webp`), await shoot(shown, await allOf(shown, '390')))
      const empty = await emptyIn(shown)
      await shown.close()
      return { ...found, empty }
    }
    const without = await shownWith(`${name}-without.html`, ''), found = await shownWith(`${name}-part.html`, inPage)
    if (found.undrawn.length) wrong(`${found.undrawn.join(', ')} was not drawn`)
    if (found.leaves.length) wrong(`${found.leaves.join(', ')} has a box of its own`)
    const others = found.around.flatMap((is, i) => (is === without.around[i] ? [] : [`${is.split('; ').filter(one => !without.around[i]!.includes(one)).join('; ')}`]))
    if (others.length) wrong(`the site around the part did not stay as it was: ${others.slice(0, 4).join(' | ')}`)
    else console.log(`${found.around.length} elements of the site around the part are as they are without it`)
    console.log(`the part of DESIGN.md says: ${found.words}`)
    console.log(`the part of DESIGN.md has ${found.empty.all} pictures`)
    for (const src of found.empty.none) wrong(`the part of DESIGN.md has no picture at ${src}`)
  }

  // Every part that is an element, by itself and with nothing given to it, as a site that does not know the page would use it.
  const elements = (await readdir(join(release, 'components'))).filter(f => f.endsWith('.js')).map(f => f.slice(0, -3)), has = await readdir(join(release, 'pictures')).catch(() => []), files = await readdir(join(release, 'components'))
  if (elements.length) {
    const sheets = files.filter(f => f.endsWith('.scoped.css')).map(f => `<link rel="stylesheet" href="${name}/components/${f}">`).join('')
    await writeFile(join(site, `${name}-bare.html`), `<!doctype html>\n<html lang="${lang}"><head>${head}${sheets}${elements.map(e => `<script src="${name}/components/${e}.js" defer></script>`).join('')}</head><body>${elements.map(e => `<${e}></${e}>`).join('\n')}</body></html>\n`)
    const shown = await visit(eyes, join(site, `${name}-bare.html`), '390'), { all, none } = await emptyIn(shown)
    console.log(`${elements.join(', ')} with nothing given: ${all} pictures; pictures/ has ${has.join(', ')}`)
    for (const src of none) wrong(`a part with nothing given has no picture at ${src}`)
    await writeFile(join(out, 'bare.390.webp'), await shoot(shown, await allOf(shown, '390')))
  }
} finally { await eyes.close() }

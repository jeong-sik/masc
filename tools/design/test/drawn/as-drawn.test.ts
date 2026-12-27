// What a release gives of a page is held here against the drawing of it, element
// by element and point by point: sheet.html, and the page that a site of React
// has when somebody does what DESIGN.md says. elements.test.ts compares the
// markup, and unpacked.test.ts whole releases with their fonts and pictures.
import assert from 'node:assert/strict'
import { mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { basename, dirname, join } from 'node:path'
import { test } from 'node:test'
import { carry } from '../../src/carry/carry.ts'
import { PAGE } from '../../src/carry/components/part.ts'
import { compose } from '../../src/compose.ts'
import { startBrowser } from '../../src/eyes/browser.ts'
import { browser, drawing } from '../program.ts'
import { markupOf, run } from '../reacted.ts'
import { visit } from '../visit.ts'

const DESIGNS: Readonly<Record<string, { readonly sheet: string; readonly parts: Readonly<Record<string, string>> }>> = {
  'a part keeps the space that it gives itself where the page takes that from every element': {
    // Of two rules that weigh the same, that of the page wins.
    sheet: '<style>* { margin: 0; padding: 0 } h2 { font-size: 28px }</style><main><day-card day="Thursday">Rye</day-card><day-card day="Friday">Oats</day-card></main>',
    parts: { 'day-card': '<style>.card { margin: 10px; padding: 24px } h2 { font-size: 20px; margin-bottom: 8px }</style><article class="card"><h2>{day}</h2><p><slot></slot></p></article>' },
  },
  'what a page says of elements beside each other, and right inside of another, means those of its parts as well': {
    sheet: `<style>.list > * { border-left: 4px solid } .list > article + article { margin-top: 40px; border-top: 2px solid } .list > :first-child { padding-top: 12px }
      .row { display: flex } .row > * { flex: 1 } .card > :last-child { color: rgb(200, 0, 0) } h2 + p { letter-spacing: 2px }</style>
      <div class="list"><day-card day="Thursday">Rye <b slot="more">and <more-link>oats</more-link></b></day-card><day-card day="Friday">Oats</day-card><more-link>Next week</more-link></div>
      <div class="row"><day-card day="Saturday">Barley</day-card><more-link>All the days of a month</more-link></div>`,
    parts: {
      'day-card': '<article class="card"><h2>{day}</h2><p><slot></slot></p><slot name="more"><i>nothing more</i></slot></article>',
      'more-link': '<style>.more { display: block } p > .more, b > .more { display: inline }</style><a class="more" href="#more"><slot></slot></a>',
    },
  },
  'what a part says of the page around it holds': {
    sheet: '<main class="night"><day-card day="Thursday">Rye</day-card><day-card day="Friday">Oats</day-card></main>',
    parts: { 'day-card': '<style>:root { --row: 48px } .card { min-height: var(--row) } .night .card { background: rgb(20, 20, 40) } .card + .card { border-top: 2px solid } .card + .card::before { content: "and then" }</style><article class="card"><h2>{day}</h2><slot></slot></article>' },
  },
}

/** Where every element stands that a drawing has, and each property of its look. The element of a part is not one of them. */
const looks = () => [...document.body.querySelectorAll('*')].filter(e => !e.localName.includes('-')).map(e => {
  const { x, y, width, height } = e.getBoundingClientRect(), style = getComputedStyle(e)
  const look: Record<string, string> = { place: [x, y, width, height].join(' '), ...Object.fromEntries([...style].map(name => [name, style.getPropertyValue(name)])) }
  return { tag: e.localName, look }
})

for (const [what, { sheet, parts: written }] of Object.entries(DESIGNS)) test(what, { ...drawing, timeout: 60_000 }, async t => {
  const folder = await mkdtemp(join(tmpdir(), 'design-as-drawn-')), eyes = await startBrowser(browser!), parts = Object.entries(written).map(([name, html]) => ({ name, html }))
  t.after(async () => { await eyes.close(); await rm(folder, { recursive: true, force: true }) })
  const page = compose({ html: sheet, lang: 'en', css: '', parts, assets: new Map() }).leaving('')
  const { files } = await carry({ name: 'slow-bread', version: '1.0.0', story: [], lang: 'en', foundation: undefined, sheet, parts, assets: new Map(), pages: [{ name: undefined, html: page }], drawings: [] }, { whole: async () => undefined })
  for (const { name, data } of files) { await mkdir(dirname(join(folder, name)), { recursive: true }); await writeFile(join(folder, name), data) }
  const react = new Map(files.filter(f => f.name.endsWith('.tsx')).map(f => [basename(f.name), f.data.toString()])), guide = files.find(f => f.name.endsWith('/DESIGN.md'))!.data.toString()
  const styles = [...guide.matchAll(/^import '\.\/(.+\.css)'$/gm)].map(([, file]) => `<link rel="stylesheet" href="${file}">`)
  await writeFile(join(folder, 'react.html'), `<!doctype html>\n<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">${styles.join('')}</head><body>${markupOf(run(react, PAGE, {}))}</body></html>\n`)

  const seen = async (file: string) => {
    const opened = await visit(eyes, join(folder, file), '390'), elements = await opened.run(looks), { data } = await opened.call('Page.captureScreenshot', { format: 'png' })
    await opened.close()
    return { elements, picture: String(data) }
  }
  const drawn = await seen('slow-bread/page.html')
  for (const file of ['slow-bread/sheet.html', 'react.html']) {
    const { elements, picture } = await seen(file)
    assert.deepEqual(elements.map(e => e.tag), drawn.elements.map(e => e.tag), file)
    const others = elements.flatMap(({ tag, look }, i) => Object.entries(drawn.elements[i]!.look).filter(([name, value]) => look[name] !== value).map(([name, value]) => `${tag}: ${name} is ${look[name]}, and ${value} in the drawing`))
    assert.deepEqual(others, [], file)
    // What belongs to no element, such as words that a style puts before one, shows in the picture alone.
    assert.ok(picture === drawn.picture, `${file} is not what was drawn`)
  }
})

// What a release gives of a page is held here against the drawing of it, element
// by element and point by point: sheet.html, and the page that a site of React
// has when somebody does what DESIGN.md says, also where the site has styles of
// its own. elements.test.ts compares the markup, and unpacked.test.ts whole
// releases with their fonts and pictures.
import assert from 'node:assert/strict'
import { mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { basename, dirname, join } from 'node:path'
import { test } from 'node:test'
import { carry } from '../../src/carry/carry.ts'
import { PAGE, PAGE_OF } from '../../src/carry/components/part.ts'
import { type Asset, compose } from '../../src/compose.ts'
import { toCss } from '../../src/css.ts'
import { startBrowser } from '../../src/eyes/browser.ts'
import { ground } from '../../src/ground.ts'
import { decided } from '../decided.ts'
import { browser, drawing } from '../program.ts'
import { markupOf, run } from '../reacted.ts'
import { visit } from '../visit.ts'

interface Design { readonly foundation?: string; readonly sheet: string; readonly parts: Readonly<Record<string, string>> }
const DESIGNS: Readonly<Record<string, Design>> = {
  'a part keeps the space that it gives itself where the page takes that from every element': {
    // Of two rules that weigh the same, that of the page wins.
    sheet: '<style>* { margin: 0; padding: 0 } h2 { font-size: 28px }</style><main><day-card day="Thursday">Rye</day-card><day-card day="Friday">Oats</day-card></main>',
    parts: { 'day-card': '<style>.card { margin: 10px; padding: 24px } h2 { font-size: 20px; margin-bottom: 8px }</style><article class="card"><h2>{day}</h2><p><slot></slot></p></article>' },
  },
  'what a page says of elements beside each other, and right inside of another, means those of its parts as well': {
    sheet: `<style>html { display: grid; gap: 4rem; font-size: 62.5%; background: rgb(250, 240, 220) } body { margin: 0; font-size: 1.6em } .list > * { border-left: 0.4rem solid } .list > article + article { margin-top: 40px; border-top: 2px solid } .list > :first-child { padding-top: 12px }
      .row { display: flex } .row > * { flex: 1 } .card > :last-child { color: rgb(200, 0, 0) } h2 + p { letter-spacing: 2px }</style>
      <div class="list"><day-card day="Thursday">Rye <b slot="more">and <more-link>oats</more-link></b></day-card><day-card day="Friday">Oats</day-card><more-link>Next week</more-link></div>
      <div class="row"><day-card day="Saturday">Barley</day-card><more-link>All the days of a month</more-link></div>`,
    parts: {
      'day-card': '<article class="card"><h2>{day}</h2><p><slot></slot></p><slot name="more"><i>nothing more</i></slot></article>',
      'more-link': '<style>.more { display: block } p > .more, b > .more { display: inline }</style><a class="more" href="#more"><slot></slot></a>',
    },
  },
  'what a part says of the page around it holds': {
    // An empty page is white behind its ground, and what is behind it in a site is not. These two colours need no rounding on white, which a browser does one way or the other.
    sheet: '<style>body { margin: 0; background: linear-gradient(90deg, rgb(0 120 0 / 40%) 50%, transparent 50%) }</style><main class="night"><day-card day="Thursday">Rye</day-card><day-card day="Friday">Oats</day-card></main>',
    parts: { 'day-card': '<style>:root { --row: 48px } .card { min-height: var(--row) } .night .card { background: rgb(20, 20, 40) } .card + .card { border-top: 2px solid } .card + .card::before { content: "and then" }</style><article class="card"><h2>{day}</h2><slot></slot></article>' },
  },
  'a ground without a colour lies on that of html, which shows alone where body takes its own back': {
    foundation: 'foundation bread "slow"\nscreen = 390px..1440px\ncolour\n  paper = #fdf6ea\n  ink = #221a12',
    sheet: `<style>html { --paper: rgb(200, 0, 0); background: rgb(10, 10, 20); color: rgb(230, 230, 240) } p { border-left: 8px solid var(--paper) } body { min-height: 100vh; color: rgb(250, 240, 220); background: linear-gradient(90deg, rgb(0 120 0 / 40%) 50%, transparent 50%) }
      @media (min-width: 900px) { body { background: none; color: inherit } }</style><h1>Rye</h1><p>Until six.</p>`,
    parts: {},
  },
  'a page has the sizes, the colours and the pictures of its foundation and of its attributes': {
    foundation: 'foundation bread "slow"\nscreen = 390px..1440px\ncolour\n  paper = #fdf6ea | dark: #1b1410\n  ink = #221a12 | dark: #f0e6d8\ntype\n  text.face = "Gowun Batang", serif\n  text.size = 16px..18px\n  title.size = text.size * (1.5..2)',
    sheet: `<html class="day"><head><style>html, body { height: 100% } @media (min-width: 900px) { body { background: none } } main { padding: 1.5rem } body.wide main { max-width: 40rem } h1 { font-size: var(--title-size) } .day h1::after { content: " today" } .mark { position: absolute; right: 8px; top: 8px; width: 2rem }
      .far { width: 120px } ::placeholder { color: rgb(200, 0, 0) } main > * + * { margin-top: 0.75rem } :where(a, button) { color: rgb(0, 90, 160) }</style></head><body class="wide">
      <main><h1>Rye</h1><p lang="ko">느린빵은 오전 11시에 나와요. 식빵은 오후에 다시 구워요.</p><svg class="mark" viewBox="0 0 10 10"><circle cx="5" cy="5" r="4" fill="rgb(180, 90, 40)" stroke="#333"/></svg>
      <p><img src="asset:loaf.svg" width="40" height="20" alt=""></p><p><img class="far" src="asset:loaf.svg" alt=""></p><ul><li>one <a href="#more">more</a></li><li>two</li></ul><ol type="a"><li>three</li></ol><button>Order</button> <input placeholder="Name">
      <details open><summary>Hours</summary>10 to 6</details><hr><table><tr><th>Rye</th><td>1</td></tr></table></main></body></html>`,
    parts: {},
  },
}
const LOAF: Asset = { name: 'loaf.svg', type: 'image/svg+xml', data: Buffer.from('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 30 20" width="30" height="20"><rect width="30" height="20" rx="8" fill="#b06a2c"/></svg>') }
/** What sites say of every element, as the first page of Vite does, and a reset such as that of Tailwind. All of it would show in the page.
    What the page is in has no words above it, so that the page can stand at the top. */
const SITE = `:root { font: 18px/145% sans-serif; letter-spacing: 0.2px; color: #6b6375; color-scheme: dark; --paper: red; --text-size: 40px; --row: 5px }
  body { margin: 0; background: #234; text-align: center; text-transform: uppercase } header { height: 300px; overflow: hidden }
  @layer base { *, ::before, ::after { margin: 0; padding: 0; border: 0 solid; box-sizing: border-box } img, svg { display: block; vertical-align: middle } img { max-width: 100%; height: auto } ul { list-style: none }
    h1, h2 { font-size: inherit; font-weight: inherit } button, input { font: inherit; color: inherit; background: transparent } ::placeholder { color: teal; opacity: 1 } }
  h1, h2, main h1, main article h2 { font: italic 500 56px/118% serif; letter-spacing: -1.6px; margin: 32px 0; color: #08060d } p, li { margin: 20px 0; color: olive } a { color: teal; text-decoration: none } b { font-weight: 100 }
  button { padding: 20px; border: 3px solid; border-radius: 9px } img { width: 90%; border: 5px solid } svg, path, circle, rect { fill: lime; stroke: red; opacity: 0.5 } table, hr, summary { background: yellow } *::before { content: "!" }
  html::before, body::before, #root::before { content: none }`

/** Where every element stands on the page that is this one, and each property of its look. The element of a part is not one of them. */
const looks = (within: string) => {
  // The margin of what stands first pushes body down, and the element that stands for it in a site holds that margin.
  const root = document.querySelector(within)!, from = (root === document.body ? document.documentElement : root).getBoundingClientRect()
  return [...root.querySelectorAll('*')].filter(e => !e.localName.includes('-')).map(e => {
    const { x, y, width, height } = e.getBoundingClientRect(), style = getComputedStyle(e)
    // Where a page begins further down, the last digits of these are others.
    const look: Record<string, string> = { place: [x - from.x, y - from.y, width, height].map(n => n.toFixed(3)).join(' '), ...Object.fromEntries([...style].map(name => [name, style.getPropertyValue(name)])) }
    // A release writes out how a name of the foundation comes to be. What it comes to shows on what wears it.
    for (const name of Object.keys(look)) if (name.startsWith('--')) delete look[name]
    // A page that says nothing of it is light, and in a site it has to say so.
    if (look['color-scheme'] === 'normal') look['color-scheme'] = 'light'
    return { tag: e.localName, look }
  })
}

type Looks = readonly ReturnType<typeof looks>[number][]

for (const [what, { foundation, sheet, parts: written }] of Object.entries(DESIGNS)) test(what, { ...drawing, timeout: 120_000 }, async t => {
  const folder = await mkdtemp(join(tmpdir(), 'design-as-drawn-')), eyes = await startBrowser(browser!), parts = Object.entries(written).map(([name, html]) => ({ name, html })), assets = new Map([[LOAF.name, LOAF]])
  t.after(async () => { await eyes.close(); await rm(folder, { recursive: true, force: true }) })
  const made = foundation === undefined ? undefined : decided(foundation), page = compose({ html: sheet, lang: 'en', css: made ? toCss(made.read, made.values) + ground(made.values) : '', parts, assets }).leaving('')
  const { files } = await carry({ name: 'slow-bread', version: '1.0.0', story: [], lang: 'en', foundation: made, sheet, parts, assets, page, drawings: [], phone: undefined }, { whole: async () => undefined })
  for (const { name, data } of files) { await mkdir(dirname(join(folder, name)), { recursive: true }); await writeFile(join(folder, name), data) }
  const react = new Map(files.filter(f => f.name.endsWith('.tsx')).map(f => [basename(f.name), f.data.toString()])), guide = files.find(f => f.name.endsWith('/DESIGN.md'))!.data.toString()
  const styles = [...guide.matchAll(/^import '\.\/(.+\.css)'$/gm)].map(([, file]) => `<link rel="stylesheet" href="${file}">`).join(''), stands = markupOf(run(react, PAGE, {})).replaceAll('file:///release/', 'slow-bread/')
  const site = (head: string, around = '') => `<!doctype html>\n<html lang="de"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">${head}</head><body>${around}<div id="root">${stands}</div></body></html>\n`
  const own = `<style>${SITE}</style>`, header = '<header><h1>A site</h1><p class="own">Its <a href="#own">words</a></p><button>Go</button> <img src="slow-bread/pictures/loaf.svg" alt=""></header>'
  for (const [name, html] of [['react', site(`<style>body { margin: 0 }</style>${styles}`)], ['site', site(own, header)], ['site-first', site(`${own}${styles}`, header)], ['site-last', site(`${styles}${own}`, header)]] as const) await writeFile(join(folder, `${name}.html`), html)

  const others: string[] = []
  for (const frame of ['390', '1440 dark']) {
    const seen = async (file: string, within: string) => {
      const opened = await visit(eyes, join(folder, file), frame), elements = await opened.run(looks, within), all = await opened.run(looks, 'body')
      // Half a point is rounded another way further down, so both stand at the top for the picture.
      await opened.run(() => document.querySelector('body > header')?.remove())
      const { data } = await opened.call('Page.captureScreenshot', { format: 'png' })
      await opened.close()
      // What a site has before the page stands before what the page is in, and the page itself.
      return { elements, before: all.slice(0, -elements.length - 2), picture: String(data) }
    }
    const same = (is: Looks, was: Looks, file: string) => {
      assert.deepEqual(is.map(e => e.tag), was.map(e => e.tag), file)
      others.push(...is.flatMap(({ tag, look }, i) => Object.entries(was[i]!.look).filter(([name, value]) => look[name] !== value).map(([name, value]) => `${file} at ${frame}, ${tag}: ${name} is ${look[name]}, and was ${value}`)))
    }
    const drawn = await seen('slow-bread/page.html', 'body'), stood = `[${PAGE_OF}]`, bare = await seen('site.html', stood)
    assert.equal(bare.before.length, 6)
    // Whichever is loaded first, nothing of the site shows in the page, and nothing of the page in the site.
    for (const [file, within, before] of [['slow-bread/sheet.html', 'body', []], ['react.html', stood, []], ['site-first.html', stood, bare.before], ['site-last.html', stood, bare.before]] as const) {
      const is = await seen(file, within)
      same(is.elements, drawn.elements, file)
      same(is.before, before, `what stands before it in ${file}`)
      // What belongs to no element, such as words that a style puts before one, shows in the picture alone.
      if (is.picture !== drawn.picture) others.push(`${file} at ${frame} is another picture`)
    }
  }
  assert.deepEqual(others, [])
})

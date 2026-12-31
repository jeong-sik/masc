// What a page takes from a release, held against a drawing, which says what a
// part means.
import assert from 'node:assert/strict'
import { mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test, type TestContext } from 'node:test'
import { elementFile } from '../src/carry/components/element.ts'
import { type Components, componentsOf, PAGE } from '../src/carry/components/part.ts'
import { reactFiles } from '../src/carry/components/react.ts'
import { sheetFile } from '../src/carry/sheet.ts'
import { compose } from '../src/compose.ts'
import type { Part } from '../src/expand.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { browser, drawing } from './program.ts'
import { markupOf, run } from './reacted.ts'
import { visit } from './visit.ts'

const PARTS = [
  { name: 'ui-button', html: '<style>.b { color: red }</style>\n<button class="b {tone=plain}" type="{type=button}" disabled="{disabled}" title="{title}"><slot name="icon"></slot><slot>Press {title}</slot></button>\n' },
  { name: 'ui-card', html: `<article id="{id}" data-x="\`\${id}\` \\ {{id}} { id }"><h3><slot name="head">No <b>head</b> &amp; {title=Untitled}</slot></h3><slot></slot>
  <ui-button title="{title}" tone="{tone}"><svg slot="icon" viewBox="0 0 8 8"><style>.s{fill:red}</style><path class="s" d="M1 1" stroke-width="{w=2}"/></svg>{action=Go}</ui-button><textarea>
{title}</textarea></article>` },
  { name: 'ui-twice', html: '<p title="{title}"><slot></slot> and <slot></slot><slot name="note"><i>none</i></slot></p>' },
  { name: 'ui-outer', html: '<ui-card title="{title}"><slot name="top" slot="head"></slot><slot></slot></ui-card>' },
  { name: 'ui-link', html: '<a href="{to}"><img src="asset:{file}" alt="">{to}</a>' },
  { name: 'ui-row', html: '<tr><td>{label}</td><td><slot></slot></td></tr>' },
  { name: 'ui-table', html: '<table><tbody><ui-row label="{first=one}"/><ui-row label="two"><ui-button>in a row</ui-button></ui-row></tbody></table>' },
]
const SHEET = `<p>Press <ui-button>K</ui-button> or <ui-button tone="loud" title="&quot;q&quot; &amp; {b}" disabled="yes"></ui-button>.</p>
<ui-card id="one" title="&lt;First&gt;" tone=""><p>Body <ui-button type="reset">in it</ui-button></p></ui-card>
<ui-card id="two" action=""><b slot="head">A head</b> loose <i slot="head">and more</i> <span slot="nowhere">gone</span></ui-card>
<ui-twice>again <b>bold</b></ui-twice><ui-twice>x<em slot="note">a note</em></ui-twice><ui-twice><em slot="note">a note</em></ui-twice><ui-twice><ui-button>both times</ui-button></ui-twice>
<ui-outer title="out"><u slot="top">handed on</u> and the rest</ui-outer><ui-outer/>
<ui-link to="#a" file="loaf.svg"></ui-link><ui-link to="&#1; java&#10;script:stop()" file="none.svg"/>
<ui-table/><ui-card><ui-table slot="head" first="in a head"></ui-table></ui-card>`

/** A folder with the elements of a release in it, and a browser that opens pages there. */
async function disk(t: TestContext, components: Components) {
  const folder = await mkdtemp(join(tmpdir(), 'design-elements-')), file = join(folder, 'page.html'), eyes = await startBrowser(browser!)
  t.after(async () => { await eyes.close(); await rm(folder, { recursive: true, force: true }) })
  const scripts = new Map([...components.values()].filter(c => c.element).map(c => [c.name, elementFile(c, components, 'try', new Map([['loaf.svg', 'loaf.svg']]))]))
  await mkdir(join(folder, 'components'))
  for (const [name, code] of scripts) await writeFile(join(folder, 'components', `${name}.js`), code)
  /** What stands in the page, to the last text. A picture lies elsewhere in each, and has the same name. */
  const held = async (page: string) => {
    await writeFile(file, page)
    const opened = await visit(eyes, file, '390'), found = await opened.run(() => {
      for (const image of document.images) image.setAttribute('src', image.getAttribute('src')!.replace(/^.*[/:]/, ''))
      const texts = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT), all: string[] = []
      // A text without a letter draws nothing, and no page that is read has one.
      while (texts.nextNode()) if (texts.currentNode.nodeValue) all.push(texts.currentNode.nodeValue)
      return { markup: document.body.innerHTML, all }
    })
    return { opened, found }
  }
  return { scripts, held }
}
/** The markup in an element as a drawing has it: what the parts draw there stands in the place of their own elements, there are no comments, and nothing says which slot it went to. */
function bare(root: Element, parts: string): string {
  const copy = root.cloneNode(true) as Element, comments = document.createTreeWalker(copy, NodeFilter.SHOW_COMMENT), all: Node[] = []
  while (comments.nextNode()) all.push(comments.currentNode)
  for (const one of all) one.parentNode?.removeChild(one)
  for (const one of [...copy.querySelectorAll(parts)].reverse()) one.replaceWith(...one.childNodes)
  for (const one of copy.querySelectorAll('[slot]')) one.removeAttribute('slot')
  copy.normalize()
  return copy.innerHTML
}
const drawnOf = (sheet: string, parts: readonly Part[]) => compose({ html: sheet, lang: 'en', css: '', parts, assets: new Map() }).leaving('')
/** The page that takes the parts as elements, with the files of these. */
const sheetOf = (sheet: string, parts: readonly Part[], components: Components, names: readonly string[]) =>
  sheetFile({ sheet, lang: 'en', parts, components, styles: [], scripts: names.map(name => `components/${name}.js`), address: () => undefined }).page

test('an element of a release draws what its part draws', { ...drawing, timeout: 300_000 }, async t => {
  const { components } = componentsOf(PARTS, SHEET), { scripts, held } = await disk(t, components), sheet = (names: readonly string[]) => sheetOf(SHEET, PARTS, components, names)
  const drawn = await held(drawnOf(SHEET, PARTS)), names = [...scripts.keys()], one = await held(sheet(names))
  assert.deepEqual(one.found, drawn.found)
  // An element can be there before those that it stands in, or that stand in it.
  assert.deepEqual((await held(sheet(names.toReversed()))).found, drawn.found)
  // A page can hold the files inside itself, without the rule of this one. There they run before it has been read to its end.
  const whole = sheet(names).replace(/<meta http-equiv=[^>]*>/, '').replace(/ src="components\/([\w-]+)\.js"([^>]*)>/g, (_, name: string, others: string) => `${others}>${scripts.get(name)}`)
  assert.deepEqual((await held(whole)).found, drawn.found)
  // One that comes to the page later is drawn as well, and what a script gave it stays what it was.
  assert.deepEqual(await one.opened.run(() => {
    const late = document.createElement('ui-button'), inside = document.createElement('b'), place = document.body.appendChild(document.createElement('div'))
    let pressed = 0
    inside.onclick = () => { pressed++ }
    late.setAttribute('title', 'late'); late.append(inside); place.append(late); inside.click()
    return [place.querySelector('button')?.title, place.querySelector('ui-button'), pressed]
  }), ['late', null, 1])
})

/** Where a framework draws, it takes the script of an element without the word that has it give way. */
const staying = (page: string) => page.replaceAll(' data-gives-way=""', '')

function standing(parts: string) { return { markup: bare(document.body, parts), boxes: [...new Set([...document.querySelectorAll(parts)].map(e => getComputedStyle(e).display))] } }
standing.uses = [bare]

test('an element that stays where it is holds what its part draws, and has no box of its own', { ...drawing, timeout: 60_000 }, async t => {
  const { components } = componentsOf(PARTS, SHEET), { scripts, held } = await disk(t, components), names = [...scripts.keys()], drawn = await held(drawnOf(SHEET, PARTS))
  for (const order of [names, names.toReversed()]) {
    const { opened } = await held(staying(sheetOf(SHEET, PARTS, components, order)))
    assert.deepEqual(await opened.run(standing, names.join(',')), { markup: drawn.found.markup, boxes: ['contents'] })
  }
})

/**
 * Changes an element of a part step by step, with the calls that React makes, and a plain element likewise. After every
 * step it has to show what one shows that is written with the same words and attributes. Gives the first that does not.
 */
async function changed(part: string, parts: string, chances: readonly number[]): Promise<string | undefined> {
  const WORDS = ['rye', 'oats and', ' ', ''], SLOTS = ['', '', 'icon', 'head', 'top', 'note', 'nowhere'], ATTRIBUTES = ['title', 'tone']
  const place = document.body.appendChild(document.createElement('div')), one = document.createElement(part), plain = document.createElement('div'), given = new Map<Node, Node>(), steps: string[] = []
  let used = 0, isWorded = false
  const any = <T>(all: readonly T[]): T => all[Math.floor(chances[used++ % chances.length]! * all.length)]!
  const made = (): Node => {
    const node = any([true, false, false]) ? document.createTextNode(any(WORDS)) : Object.assign(document.createElement(any(['b', 'ui-button', 'ui-twice'])), { textContent: any(WORDS), slot: any(SLOTS) })
    if (node instanceof Element && !node.slot) node.removeAttribute('slot')
    return node
  }
  const insert = (node: Node, twin: Node) => {
    const before = any([null, ...[...plain.childNodes].filter(n => n !== twin)])
    plain.insertBefore(twin, before)
    if (before) one.insertBefore(node, given.get(before)!); else one.appendChild(node)
    given.set(twin, node)
  }
  const say = (node: Node, words: string) => { if (node instanceof Text) node.nodeValue = words; else node.textContent = words }
  const add = () => { const twin = made(); insert(twin.cloneNode(true), twin) }
  /** Changes one of those that stand there, if any does. */
  const withOne = (change: (twin: Node, node: Node) => void) => { if (plain.childNodes.length) { const twin = any([...plain.childNodes]); change(twin, given.get(twin)!) } }
  const STEPS: Readonly<Record<string, () => void>> = {
    add,
    take: () => withOne((twin, node) => { plain.removeChild(twin); one.removeChild(node) }),
    move: () => withOne((twin, node) => insert(node, twin)),
    say: () => withOne((twin, node) => { const words = any(WORDS); say(twin, words); say(node, words) }),
    send: () => withOne((twin, node) => { const slot = any(SLOTS); for (const n of [twin, node]) if (n instanceof Element) { if (slot) n.setAttribute('slot', slot); else n.removeAttribute('slot') } }),
    name: () => { const attribute = any(ATTRIBUTES), words = any([undefined, ...WORDS]); for (const e of [plain, one]) if (words === undefined) e.removeAttribute(attribute); else e.setAttribute(attribute, words) },
    // React sets words that stand alone as a whole, and clears them before anything else comes.
    words: () => { const words = any(WORDS); for (const e of [plain, one]) e.textContent = words; isWorded = true },
  }
  const looks = async () => {
    // What changes inside of a given element is heard a moment later.
    await new Promise(done => { setTimeout(done) })
    const fresh = document.createElement(part)
    for (const { name, value } of plain.attributes) fresh.setAttribute(name, value)
    fresh.append(...[...plain.childNodes].map(n => n.cloneNode(true)))
    place.append(fresh)
    const [found, wanted] = [bare(one, parts), bare(fresh, parts)]
    fresh.remove()
    return found === wanted ? undefined : `${part}, ${steps.join(', ')}: ${found} and not ${wanted}`
  }
  // The first of them are there before it comes to the page.
  for (let n = any([0, 1, 2, 3]); n > 0; n--) add()
  place.append(one)
  while (used < chances.length) {
    const wrong = await looks(), [step, take] = any(Object.entries(STEPS))
    if (wrong) return wrong
    if (isWorded) for (const e of [plain, one]) e.textContent = ''
    isWorded = false
    steps.push(step)
    take()
  }
  return await looks()
}
changed.uses = [bare]

test('what a framework puts into an element, changes there and takes away again shows as if it had been written so', { ...drawing, timeout: 300_000 }, async t => {
  const { components } = componentsOf(PARTS, ''), { scripts, held } = await disk(t, components), names = [...scripts.keys()], { opened } = await held(staying(sheetOf('', PARTS, components, names)))
  // mulberry32, so that every run takes the same steps.
  let seed = 1
  const chance = () => { seed = (seed + 0x6D2B79F5) | 0; let t = Math.imul(seed ^ (seed >>> 15), 1 | seed); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return ((t ^ (t >>> 14)) >>> 0) / 2 ** 32 }
  for (const part of ['ui-button', 'ui-card', 'ui-twice', 'ui-outer']) for (let round = 0; round < 10; round++) assert.equal(await opened.run(changed, part, names.join(','), Array.from({ length: 100 }, chance)), undefined)
  // What stays is the same element as before, so whoever writes into a field goes on writing, and it hides as any other does.
  assert.deepEqual(await opened.run(() => {
    const card = document.createElement('ui-outer'), field = document.createElement('input'), more = document.createElement('p'), shown = () => getComputedStyle(card).display
    card.appendChild(field)
    document.body.append(card)
    field.focus()
    field.value = 'half a word'
    card.insertBefore(more, field)
    card.setAttribute('title', 'Friday')
    card.removeChild(more)
    const found = [card.contains(field), document.activeElement === field, field.value, card.querySelector('textarea')?.textContent?.trim()], boxes = [shown()]
    card.style.display = 'none'; boxes.push(shown())
    card.style.display = ''; boxes.push(shown())
    card.hidden = true; boxes.push(shown())
    return [...found, ...boxes]
  }), [true, true, 'half a word', 'Friday', 'contents', 'none', 'contents', 'none'])
})

test('what is given empty is there, and what is not given, or is space alone, is not: in a drawing, as elements and in React', { ...drawing, timeout: 60_000 }, async t => {
  const parts = [
    { name: 'tick-box', html: '<label title="{note}"><input type="checkbox" checked="{on}"><slot>Take it</slot></label>' },
    { name: 'two-boxes', html: '<p><tick-box on="{on}" note="{note}">\n<slot></slot>\n</tick-box><tick-box on>{word}</tick-box></p>' },
  ]
  const { components } = componentsOf(parts, ''), { scripts, held } = await disk(t, components), react = new Map(reactFiles(components, 'try', new Map()).files.map(f => [f.file, f.text]))
  const ticked = '<label><input type="checkbox" checked="">Take it</label>'
  for (const [attributes, props, first] of [
    ['', {}, '<label><input type="checkbox">Take it</label>'],
    [' on note="" word=""', { on: true, note: '', word: '' }, '<label title=""><input type="checkbox" checked="">Take it</label>'],
  ] as const) {
    const sheet = `<two-boxes${attributes}>\n</two-boxes>`, wanted = `<p>${first}${ticked}</p>`
    const [drawn, elements] = [await held(drawnOf(sheet, parts)), await held(sheetOf(sheet, parts, components, [...scripts.keys()]))]
    assert.deepEqual([drawn.found.markup.trim(), elements.found.markup.trim(), markupOf(run(react, 'TwoBoxes', props))], [wanted, wanted, wanted])
  }
})

test('a word stands right beside a part, and apart from it only where somebody wrote a space: in a drawing, as elements and in React', { ...drawing, timeout: 60_000 }, async t => {
  // The lines that a part is laid out in are not drawn, also where a style or a comment stands among them. What is inside of it is as in any page.
  const STYLE = '<style>.t { color: brown }</style>', TERM = '<b class="t"><slot></slot></b>', parts = Object.entries({
    'on-lines': `<!-- A term. -->\n${STYLE}\n${TERM}\n`, 'style-last': `${STYLE} <!-- A term. -->\n\n  ${TERM}\n\n${STYLE}\n`, 'no-element': `${STYLE}\n(<slot></slot>)\n`,
    'a-space': ` ${STYLE}${TERM} <!-- A term. -->`, 'in-side': '<b class="t">\n<slot></slot></b>\n',
  }).map(([name, html]) => ({ name, html }))
  const sheet = `<p>${parts.map(({ name }) => `<${name}>느린빵</${name}>은`).join('')}</p>`, wanted = '<p><b class="t">느린빵</b>은<b class="t">느린빵</b>은(느린빵)은 <b class="t">느린빵</b> 은<b class="t"> 느린빵</b>은</p>'
  const { components } = componentsOf(parts, sheet), { scripts, held } = await disk(t, components), react = new Map(reactFiles(components, 'try', new Map()).files.map(f => [f.file, f.text]))
  const [drawn, elements] = [await held(drawnOf(sheet, parts)), await held(sheetOf(sheet, parts, components, [...scripts.keys()]))]
  // No comment is drawn, and all the white space in one place is one space. An element of React also says which part it is of.
  const seen = [drawn.found.markup, elements.found.markup, markupOf(run(react, PAGE, {}).inside)].map(markup => markup.replace(/<!--.*?-->| data-part="[^"]*"/g, '').replace(/\s+/g, ' ').trim())
  assert.deepEqual(seen, [wanted, wanted, wanted])
})

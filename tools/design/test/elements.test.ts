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
import { type Drawn, run } from './reacted.ts'
import { visit } from './visit.ts'

const PARTS = [
  { name: 'ui-button', html: '<style>.b { color: red }</style>\n<button class="b {tone=plain}" type="{type=button}" disabled="{disabled}" title="{title}"><slot name="icon"></slot><slot>Press {title}</slot></button>\n' },
  { name: 'ui-card', html: `<article id="{id}" data-x="\`\${id}\` \\ {{id}} { id }"><h3><slot name="head">No <b>head</b> &amp; {title=Untitled}</slot></h3><slot></slot>
  <ui-button title="{title}" tone="{tone}"><svg slot="icon" viewBox="0 0 8 8"><style>.s{fill:red}</style><path class="s" d="M1 1" stroke-width="{w=2}"/></svg>{action=Go}</ui-button><textarea>
{title}</textarea></article>` },
  { name: 'ui-twice', html: '<p data-tag="{tag=first}"><slot></slot> and <slot></slot><slot name="note"><i>none</i></slot></p>' },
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
  /** What stands in the page, to the last text. Custom element hosts stay connected with `display: contents`; we also unwrap a clone to verify exact DOM parity with `compose()`. */
  const held = async (page: string) => {
    await writeFile(file, page)
    const opened = await visit(eyes, file, '390'), tags = [...scripts.keys()], found = await opened.run((hostTags: string[]) => {
      for (const image of document.images) image.setAttribute('src', image.getAttribute('src')!.replace(/^.*[/:]/, ''))
      const hosts = hostTags.length ? [...document.body.querySelectorAll<HTMLElement>(hostTags.join(','))] : []
      const allContents = hosts.every(host => host.style.display === 'contents')
      const clone = document.body.cloneNode(true) as HTMLElement
      if (hostTags.length) for (const host of [...clone.querySelectorAll(hostTags.join(','))].reverse()) host.replaceWith(...host.childNodes)
      clone.normalize()
      const texts = document.createTreeWalker(clone, NodeFilter.SHOW_TEXT), all: string[] = []
      // A text without a letter draws nothing, and no page that is read has one.
      while (texts.nextNode()) if (texts.currentNode.nodeValue) all.push(texts.currentNode.nodeValue)
      return { markup: clone.innerHTML, all, hostCount: hosts.length, allContents }
    }, tags)
    return { opened, found }
  }
  return { scripts, held }
}
const drawnOf = (sheet: string, parts: readonly Part[]) => compose({ html: sheet, lang: 'en', css: '', parts, assets: new Map() }).leaving('')
/** The page that takes the parts as elements, with the files of these. */
const sheetOf = (sheet: string, parts: readonly Part[], components: Components, names: readonly string[]) =>
  sheetFile({ sheet, lang: 'en', parts, components, styles: [], scripts: names.map(name => `components/${name}.js`), address: () => undefined }).page

test('an element of a release draws what its part draws and keeps its host node VDOM-safe', { ...drawing, timeout: 300_000 }, async t => {
  const { components } = componentsOf(PARTS, SHEET), { scripts, held } = await disk(t, components), sheet = (names: readonly string[]) => sheetOf(SHEET, PARTS, components, names)
  const drawn = await held(drawnOf(SHEET, PARTS)), names = [...scripts.keys()], one = await held(sheet(names))
  const parity = ({ markup, all }: { readonly markup: string; readonly all: readonly string[] }) => ({ markup, all })
  assert.ok(one.found.hostCount > 0 && one.found.allContents, 'custom element hosts stay connected with display: contents')
  assert.deepEqual(parity(one.found), parity(drawn.found))
  // An element can be there before those that it stands in, or that stand in it.
  const rev = await held(sheet(names.toReversed()))
  assert.ok(rev.found.hostCount > 0 && rev.found.allContents)
  assert.deepEqual(parity(rev.found), parity(drawn.found))
  // A page can hold the files inside itself, without the rule of this one. There they run before it has been read to its end.
  const whole = sheet(names).replace(/<meta http-equiv=[^>]*>/, '').replace(/<script src="components\/([\w-]+)\.js" defer=""><\/script>/g, (_, name: string) => `<script>${scripts.get(name)}</script>`)
  const inline = await held(whole)
  assert.ok(inline.found.hostCount > 0 && inline.found.allContents)
  assert.deepEqual(parity(inline.found), parity(drawn.found))
  // One that comes to the page later stays connected in its parent, reacts to attribute updates, keeps slotted listeners, and does not double-render on move.
  assert.deepEqual(await one.opened.run(() => {
    const late = document.createElement('ui-button'), inside = document.createElement('b'), place = document.body.appendChild(document.createElement('div'))
    const other = document.body.appendChild(document.createElement('div'))
    let pressed = 0
    inside.onclick = () => { pressed++ }
    late.setAttribute('title', 'late'); late.append(inside); place.append(late); inside.click()
    const stayedBefore = place.querySelector('ui-button') === late
    const display = late.style.display
    late.setAttribute('title', 'later'); inside.click()
    const stayedAfter = place.querySelector('ui-button') === late
    const updatedTitle = place.querySelector('button')?.title
    other.append(late)
    // Re-rendering a multi-slot host whose slot holds another custom element must not double-wrap the cloned slot copy.
    const twice = document.createElement('ui-twice'), inner = document.createElement('ui-button')
    inner.textContent = 'Hi'
    twice.setAttribute('tag', 'v1'); twice.append(inner); other.append(twice)
    twice.setAttribute('tag', 'v2')
    const twiceButtons = [...twice.querySelectorAll('button')].map(b => b.textContent)
    return [stayedBefore, stayedAfter, display, updatedTitle, pressed, late.querySelectorAll('button').length, twice.querySelector('p')?.getAttribute('data-tag'), twiceButtons]
  }), [true, true, 'contents', 'later', 2, 1, 'v2', ['Hi', 'Hi']])
})

/** What React makes of its elements. It has names of its own for some attributes, and leaves one out that is undefined or false. */
const AS_WRITTEN: Readonly<Record<string, string>> = { defaultChecked: 'checked', className: 'class' }
const markupOf = (one: unknown): string => {
  if (typeof one === 'string') return one
  const { tag, props, inside } = one as Drawn, attributes = Object.entries(props).filter(([name, value]) => name !== 'data-part' && value !== undefined && value !== false)
  return `<${tag}${attributes.map(([name, value]) => ` ${AS_WRITTEN[name] ?? name}="${value === true ? '' : value}"`).join('')}>${inside.map(markupOf).join('')}${tag === 'input' ? '' : `</${tag}>`}`
}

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
  // No comment is drawn, and all the white space in one place is one space.
  const seen = [drawn.found.markup, elements.found.markup, markupOf(run(react, PAGE, {}))].map(markup => markup.replace(/<!--.*?-->/g, '').replace(/\s+/g, ' ').trim())
  assert.deepEqual(seen, [wanted, wanted, wanted])
})

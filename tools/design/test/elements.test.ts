// The elements that a page takes from a release, held against a drawing, which
// says what a part means.
import assert from 'node:assert/strict'
import { mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { elementFile } from '../src/carry/components/element.ts'
import { componentsOf } from '../src/carry/components/part.ts'
import { sheetFile } from '../src/carry/sheet.ts'
import { compose } from '../src/compose.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { browser, drawing } from './program.ts'
import { visit } from './visit.ts'

const PARTS = [
  { name: 'ui-button', html: '<style>.b { color: red }</style>\n<button class="b {tone=plain}" type="{type=button}" disabled="{disabled}" title="{title}"><slot name="icon"></slot><slot>Press {title}</slot></button>\n' },
  { name: 'ui-card', html: `<article id="{id}" data-x="\`\${id}\` \\ {{id}} { id }"><h3><slot name="head">No <b>head</b> &amp; {title=Untitled}</slot></h3><slot></slot>
  <ui-button title="{title}" tone="{tone}"><svg slot="icon" viewBox="0 0 8 8"><style>.s{fill:red}</style><path class="s" d="M1 1" stroke-width="{w=2}"/></svg>{action=Go}</ui-button><textarea>
{title}</textarea></article>` },
  { name: 'ui-twice', html: '<p><slot></slot> and <slot></slot><slot name="note"><i>none</i></slot></p>' },
  { name: 'ui-outer', html: '<ui-card title="{title}"><slot name="top" slot="head"></slot><slot></slot></ui-card>' },
  { name: 'ui-link', html: '<a href="{to}"><img src="asset:{file}" alt="">{to}</a>' },
  { name: 'ui-row', html: '<tr><td>{label}</td><td><slot></slot></td></tr>' },
  { name: 'ui-table', html: '<table><tbody><ui-row label="{first=one}"/><ui-row label="two"><ui-button>in a row</ui-button></ui-row></tbody></table>' },
]
const SHEET = `<p>Press <ui-button>K</ui-button> or <ui-button tone="loud" title="&quot;q&quot; &amp; {b}" disabled="yes"></ui-button>.</p>
<ui-card id="one" title="&lt;First&gt;" tone=""><p>Body <ui-button type="reset">in it</ui-button></p></ui-card>
<ui-card id="two" action=""><b slot="head">A head</b> loose <i slot="head">and more</i> <span slot="nowhere">gone</span></ui-card>
<ui-twice>again <b>bold</b></ui-twice><ui-twice><em slot="note">a note</em></ui-twice><ui-twice><ui-button>both times</ui-button></ui-twice>
<ui-outer title="out"><u slot="top">handed on</u> and the rest</ui-outer><ui-outer/>
<ui-link to="#a" file="loaf.svg"></ui-link><ui-link to="&#1; java&#10;script:stop()" file="none.svg"/>
<ui-table/><ui-card><ui-table slot="head" first="in a head"></ui-table></ui-card>`

test('an element of a release draws what its part draws', { ...drawing, timeout: 300_000 }, async t => {
  const folder = await mkdtemp(join(tmpdir(), 'design-elements-')), file = join(folder, 'page.html'), eyes = await startBrowser(browser!)
  t.after(async () => { await eyes.close(); await rm(folder, { recursive: true, force: true }) })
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
  const { components } = componentsOf(PARTS), scripts = new Map([...components.values()].filter(c => c.element).map(c => [c.name, elementFile(c, components, 'try', new Map([['loaf.svg', 'loaf.svg']]))]))
  await mkdir(join(folder, 'components'))
  for (const [name, code] of scripts) await writeFile(join(folder, 'components', `${name}.js`), code)
  const drawn = await held(compose({ html: SHEET, lang: 'en', css: '', parts: PARTS, assets: new Map() }).leaving(''))
  const sheet = (names: readonly string[]) => sheetFile({ sheet: SHEET, lang: 'en', parts: PARTS, components, styles: [], scripts: names.map(name => `components/${name}.js`), address: () => undefined }).page
  const names = [...scripts.keys()], one = await held(sheet(names))
  assert.deepEqual(one.found, drawn.found)
  // An element can be there before those that it stands in, or that stand in it.
  assert.deepEqual((await held(sheet(names.toReversed()))).found, drawn.found)
  // A page can hold the files inside itself, without the rule of this one. There they run before it has been read to its end.
  const whole = sheet(names).replace(/<meta http-equiv=[^>]*>/, '').replace(/<script src="components\/([\w-]+)\.js" defer=""><\/script>/g, (_, name: string) => `<script>${scripts.get(name)}</script>`)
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

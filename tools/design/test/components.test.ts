import assert from 'node:assert/strict'
import { test } from 'node:test'
import { transformSync } from 'esbuild'
import { elementFile } from '../src/carry/components/element.ts'
import { componentsOf } from '../src/carry/components/part.ts'
import { reactFiles } from '../src/carry/components/react.ts'
import { partOf, written } from '../src/tree.ts'

/** Words that would end whatever they are written into, if they could. */
const HOSTILE = '`${stop()}` */ }} {\' \'} </script><!-- "q" \'s\' \\ \\n \u2028 // --> &amp; ]]>'
const inMarkup = (words: string) => words.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('"', '&quot;')

const made = (parts: Record<string, string>, { pictures = new Map(), sheet = '' }: { readonly pictures?: ReadonlyMap<string, string>; readonly sheet?: string } = {}) => {
  const { components, lost } = componentsOf(Object.entries(parts).map(([name, html]) => ({ name, html })))
  const react = reactFiles(components, 'try 1.0.0', pictures, sheet)
  return {
    lost: [...lost, ...react.lost], react: new Map(react.files.map(f => [f.file, f.text])),
    elements: new Map([...components.values()].filter(c => c.element).map(c => [c.name, elementFile(c, components, `x\n${HOSTILE}`, pictures)])),
  }
}

interface Drawn { readonly tag: string; readonly props: Readonly<Record<string, unknown>>; readonly inside: readonly unknown[] }
/** Runs the component of a file and gives back the elements that it makes. */
function run(files: ReadonlyMap<string, string>, name: string, props: Readonly<Record<string, unknown>>): Drawn {
  const h = (tag: unknown, given: Record<string, unknown> | null, ...inside: unknown[]): unknown => {
    const kept = inside.flat(9).filter(i => i !== undefined && i !== null)
    return typeof tag === 'function' ? (tag as (props: object) => unknown)({ ...given, ...(kept.length ? { children: kept } : {}) }) : tag === null ? kept : { tag, props: given ?? {}, inside: kept }
  }
  const load = (file: string): Record<string, (props: object) => Drawn> => {
    const { code } = transformSync(files.get(file)!, { loader: 'tsx', jsx: 'transform', jsxFactory: 'h', jsxFragment: 'null', format: 'cjs', define: { 'import.meta.url': '"file:///release/components/"' } }), out = { exports: {} }
    new Function('module', 'exports', 'require', 'h', code)(out, out.exports, (from: string) => load(`${from.slice('./'.length)}.tsx`), h)
    return out.exports
  }
  return load(`${name}.tsx`)[name]!(props)
}
const wordsIn = (one: unknown): string => (typeof one === 'string' ? one : (one as Drawn).inside.map(wordsIn).join(''))

test('no word of a part ends the code that it is written into', () => {
  const html = `<!-- ${HOSTILE.replaceAll('-->', '')} --><p class="a {tone=${inMarkup(HOSTILE.replaceAll('}', ''))}}" title="${inMarkup(HOSTILE)}" style="--x: '${inMarkup(HOSTILE.replaceAll("'", ''))}'">${inMarkup(HOSTILE)}</p>`
  const { elements, react } = made({ 'day-row': html }), page: { innerHTML?: string } = {}
  new Function('document', 'customElements', 'HTMLElement', elements.get('day-row')!)({ createElement: () => page }, { define: () => undefined }, class {})
  assert.equal(page.innerHTML, written(partOf(html)))
  const { props, inside } = run(react, 'DayRow', {})
  assert.deepEqual([props['title'], props['className'], inside.join('')], [HOSTILE, `a ${HOSTILE.replaceAll('}', '')}`, HOSTILE])
  assert.deepEqual(props['style'], { '--x': `'${HOSTILE.replaceAll("'", '')}'` })
})

test('what a style says twice counts where it stands last', () => {
  const { react } = made({ 'day-row': '<p style="margin: 0; margin-top: 4px; margin: 8px"></p>' })
  assert.deepEqual(Object.entries(run(react, 'DayRow', {}).props['style'] as object), [['marginTop', '4px'], ['margin', '8px']])
})

test('a component takes what the attributes and slots of its part take', () => {
  const { react } = made({
    'ui-button': '<button type="{type=button}" disabled="{disabled}" title="{title}" tabindex="{tab}" data-is="a {title}"><slot name="icon"></slot><slot>Press</slot></button>',
    'ui-row': '<li><ui-button title="{note}" disabled="yes" tab="3"><b slot="icon">!</b>{word=Go} on</ui-button></li>',
  })
  const [button] = run(react, 'UiRow', {}).inside as [Drawn], { type, disabled, title, tabIndex } = button.props
  assert.deepEqual([button.tag, type, disabled, title, tabIndex, button.props['data-is']], ['button', 'button', true, undefined, 3, 'a '])
  assert.deepEqual([(button.inside[0] as Drawn).tag, (button.inside[0] as Drawn).props['slot'], button.inside.slice(1).join('')], ['b', undefined, 'Go on'])
  assert.deepEqual(run(react, 'UiButton', {}).inside, ['Press'])
})

test('a part hands on what it was given, and the inner one keeps its own words when that is nothing', () => {
  const { react } = made({ 'out-er': '<in-ner><slot name="top" slot="head"></slot><slot></slot></in-ner>', 'in-ner': '<div><h2><slot name="head">none</slot></h2><slot></slot></div>' })
  const [bare] = run(react, 'OutEr', {}).inside as [Drawn], [head, rest] = run(react, 'OutEr', { top: 'above', children: 'below' }).inside as [Drawn, string]
  assert.deepEqual([bare.inside, head.inside, rest], [['none'], ['above'], 'below'])
})

test('a part that would never end is left out of itself, and told', () => {
  const { lost, react } = made({ 'a-b': '<p><c-d></c-d>a</p>', 'c-d': '<p><a-b></a-b>c</p>' })
  assert.deepEqual(run(react, 'AB', {}).inside, ['a'])
  assert.deepEqual(lost.map(l => l.what), ['c-d', 'a-b'])
})

test('a row of a table is a component and no element, and so is what is built from it', () => {
  const { elements, lost, react } = made({ 'day-row': '<tr><td>{day}</td></tr>', 'week-table': '<table><tbody><day-row day="one"/></tbody></table>', 'day-name': '<b>{day}</b>' })
  assert.deepEqual([[...elements.keys()], lost.map(l => l.what)], [['day-name'], ['day-row', 'week-table']])
  const [body] = run(react, 'WeekTable', {}).inside as [Drawn], [row] = body.inside as [Drawn], [cell] = row.inside as [Drawn]
  assert.deepEqual([row.tag, cell.inside], ['tr', ['one']])
})

test('an option of a list is a component and no element, and so is a list that is given its options', () => {
  const { elements, react } = made({ 'loaf-option': '<option value="{id}">{name}</option>', 'loaf-list': '<select><loaf-option id="1" name="rye"></loaf-option></select>', 'any-list': '<select><slot></slot></select>', 'two-loaves': '<select><option>rye</option></select>' })
  assert.deepEqual([...elements.keys()], ['two-loaves'])
  const [option] = run(react, 'LoafList', {}).inside as [Drawn]
  assert.deepEqual([option.tag, option.props['value'], option.inside], ['option', '1', ['rye']])
})

test('white space between tags is left out of a component only where no style of the design draws it', () => {
  const LIST = '<ul class="a">\n  <li>rye</li>\n  <li>fig</li>\n</ul>'
  const words = (css: string) => [
    made({ 'a-list': `<style>${css}</style>${LIST}` }), made({ 'a-list': LIST, 'b-other': `<style>${css}</style><p></p>` }), made({ 'a-list': LIST }, { sheet: `<style>${css}</style><a-list></a-list>` }),
  ].map(({ react }) => wordsIn(run(react, 'AList', {})))
  for (const css of ['ul > li { display: inline-block }', '@media (max-width: 600px) { .b, .a > li:not(.b, .c) { float: left } }', '.a { color: red; & li { position: absolute } }']) assert.deepEqual(words(css), Array(3).fill('rye fig'), css)
  for (const css of ['li { display: flex }', 'li::before { display: inline }', 'p, li.b { display: none }']) assert.deepEqual(words(css), Array(3).fill('ryefig'), css)
  // What a part is given can come to stand where every space counts, and a part itself can be put there.
  const HOURS = '<p>Thu 10 to 6\nFri 10 to 8</p>'
  const hours = (sheet: string, note = '<div><slot></slot></div>') => wordsIn(run(made({ 'day-note': note, 'a-foot': `<footer><day-note>${HOURS}</day-note></footer>` }, { sheet }).react, 'AFoot', {}))
  assert.equal(hours('<a-foot></a-foot>'), 'Thu 10 to 6 Fri 10 to 8')
  assert.equal(hours('<a-foot></a-foot>', '<pre><slot></slot></pre>'), 'Thu 10 to 6\nFri 10 to 8')
  assert.equal(hours('<style>main { white-space: pre-line }</style><main><a-foot></a-foot></main>'), 'Thu 10 to 6\nFri 10 to 8')
  assert.equal(hours('<style>p.c { white-space: pre-line }</style><p class="c">x</p><a-foot></a-foot>'), 'Thu 10 to 6 Fri 10 to 8')
})

test('nothing that would run is in a component, and it is told', () => {
  const { elements, lost, react } = made({
    'run-ner': '<a href="{to}" title="{only}" onclick="stop()">go</a><script>stop()</script>', 'out-er': '<p><run-ner to="#a" only="one" onclick="stop()"></run-ner></p>',
    'fra-me': '<div><iframe srcdoc="<p>{words}</p>"></iframe><iframe srcdoc="<p>bread</p>"></iframe></div>',
  })
  for (const code of [...elements.values(), ...react.values()]) assert.doesNotMatch(code, /stop\(\)(?!})|onclick/)
  assert.deepEqual(new Set(lost.map(l => l.what)), new Set(['onclick of a', 'script', 'onclick of run-ner', 'srcdoc']))
  // Words that a site gives are never read as a page.
  assert.deepEqual((run(react, 'FraMe', { words: '<script>stop()</script>' }).inside as readonly Drawn[]).map(frame => frame.props['srcDoc']), [undefined, '<p>bread</p>'])
  assert.doesNotMatch(elements.get('fra-me')!, /\{words\}/)
  // An attribute that a part asks for is a word for it, whatever its name is.
  assert.equal((run(react, 'OutEr', {}).inside[0] as Drawn).props['title'], 'one')
})

test('a component fetches what a site gives it, and nothing else', () => {
  const AT = 'https://there.example', { elements, lost, react } = made({
    'loaf-pic': `<style>.a { background: url(${AT}/1) }</style><img class="a" src="{photo=${AT}/2}" alt="{word}">`,
    'out-er': `<p><loaf-pic photo="${AT}/3" word="${AT}/word"></loaf-pic><loaf-pic photo="{first}"></loaf-pic><a href="${AT}/link">go</a></p>`,
    // What it is given goes to a picture two parts further in.
    'far-out': `<div><out-er first="${AT}/4"></out-er></div>`,
  })
  assert.deepEqual(lost.map(l => l.what).sort(), [1, 2, 3, 4].map(n => `${AT}/${n}`))
  for (const code of [...elements.values(), ...react.values()]) assert.doesNotMatch(code, /there\.example\/\d/)
  const [bare, given] = run(react, 'OutEr', { first: 'https://a.site/loaf.png' }).inside as readonly Drawn[]
  assert.deepEqual([bare!.props['src'], bare!.props['alt'], given!.props['src']], [undefined, `${AT}/word`, 'https://a.site/loaf.png'])
})

test('a picture is found by the name that a component is given', () => {
  const { react } = made({ 'loaf-pic': '<img src="asset:{file=loaf.svg}" alt="">' }, { pictures: new Map([['loaf.svg', 'loaf.svg'], ['a/crust', 'a-crust.png']]) })
  assert.deepEqual([{}, { file: 'a/crust' }].map(props => run(react, 'LoafPic', props).props['src']), ['file:///release/pictures/loaf.svg', 'file:///release/pictures/a-crust.png'])
})

test('an element finds its pictures beside its own file, where that is a module too', () => {
  const code = made({ 'loaf-pic': '<img src="asset:loaf.svg" alt="">' }, { pictures: new Map([['loaf.svg', 'loaf.svg']]) }).elements.get('loaf-pic')!, script = { src: 'https://a.site/design/components/loaf-pic.js' }
  for (const currentScript of [script, null]) {
    const page: { innerHTML?: string } = {}, querySelector = (selector: string) => (script.src.endsWith(/\$="([^"]+)"/.exec(selector)?.[1] ?? '?') ? script : null)
    new Function('document', 'customElements', 'HTMLElement', code)({ createElement: () => page, currentScript, querySelector, baseURI: 'https://a.site/menu/today.html' }, { define: () => undefined }, class {})
    assert.match(page.innerHTML!, /src="https:\/\/a\.site\/design\/pictures\/loaf\.svg"/)
  }
})

test('a part that a search in the page would open is told, since React only knows it hidden', () => {
  const { lost } = made({ 'day-more': '<div hidden="{how}">more</div>', 'day-list': '<day-more how="until-found"></day-more><day-more how="yes"></day-more><p hidden></p>' })
  assert.deepEqual(lost.map(l => [l.in, l.outcome]), [['components/DayList.tsx', 'approximated']])
})

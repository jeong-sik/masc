import assert from 'node:assert/strict'
import { test } from 'node:test'
import { elementFile } from '../src/carry/components/element.ts'
import { componentsOf, PAGE, scopeRootOf } from '../src/carry/components/part.ts'
import { reactFiles } from '../src/carry/components/react.ts'
import { reactFor } from '../src/carry/starts.ts'
import { drawnOf, isText, partOf, written } from '../src/tree.ts'
import { type Drawn, run } from './reacted.ts'

/** Words that would end whatever they are written into, if they could. */
const HOSTILE = '`${stop()}` */ }} {\' \'} </script><!-- "q" \'s\' \\ \\n \u2028 // --> &amp; ]]>'
const inMarkup = (words: string) => words.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('"', '&quot;')

const made = (parts: Record<string, string>, { pictures = new Map(), sheet = '' }: { readonly pictures?: ReadonlyMap<string, string>; readonly sheet?: string } = {}) => {
  const { components, lost } = componentsOf(Object.entries(parts).map(([name, html]) => ({ name, html })), sheet)
  const react = reactFiles(components, 'try 1.0.0', pictures)
  return {
    lost: [...lost, ...react.lost], react: new Map(react.files.map(f => [f.file, f.text])),
    elements: new Map([...components.values()].filter(c => c.element).map(c => [c.name, elementFile(c, components, `x\n${HOSTILE}`, pictures)])),
  }
}

const wordsIn = (one: unknown): string => (typeof one === 'string' ? one : (one as Drawn).inside.map(wordsIn).join(''))
/** Runs the file of an element as a page does, and gives the markup that it keeps. A module is not told which script it is. */
function markupIn(code: string, from = 'https://a.site/day-row.js', isModule = false): string | undefined {
  const template: { innerHTML?: string } = {}, script = { src: from, hasAttribute: () => false }
  const page = { createElement: () => template, currentScript: isModule ? null : script, querySelector: (selector: string) => (from.endsWith(/\$="([^"]+)"/.exec(selector)?.[1] ?? '?') ? script : null), baseURI: 'https://a.site/menu/today.html', adoptedStyleSheets: [] }
  new Function('document', 'customElements', 'HTMLElement', 'CSSStyleSheet', code)(page, { define: () => undefined }, class {}, class { replaceSync() {} })
  return template.innerHTML
}

test('no word of a part ends the code that it is written into', () => {
  const html = `<p class="a {tone=${inMarkup(HOSTILE.replaceAll('}', ''))}}" title="${inMarkup(HOSTILE)}" style="--x: '${inMarkup(HOSTILE.replaceAll("'", ''))}'">${inMarkup(HOSTILE)}</p>`
  const { elements, react } = made({ 'day-row': `<!-- ${HOSTILE.replaceAll('-->', '')}\n${HOSTILE.replaceAll('-->', '')} -->${html}` })
  assert.equal(markupIn(elements.get('day-row')!), written(partOf(html)))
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

test('the page is a component too, in which a brace is a letter and a slot an element', () => {
  const { react } = made({ 'day-row': '<li title="{day}">{day} <slot>closed</slot></li>' }, { sheet: '<ul>\n <day-row day="Thu">{day}</day-row>\n <day-row day="Fri"></day-row>\n</ul><p title="{a=b}">{day} <slot name="hours">10 to 6</slot></p>' })
  const [list, line] = run(react, PAGE, {}).inside as readonly Drawn[]
  assert.deepEqual([wordsIn(list), wordsIn(line), line!.props['title']], ['Thu {day}Fri closed', '{day} 10 to 6', '{a=b}'])
})

test('one element stands for html and body in React, with what the two have and whose page it is', () => {
  const sheet = '<html class="a" lang="en" title="x" style="color: red"><body class="b" title="y" style="margin: 0" data-page-of="other"><p>1</p></body></html>'
  const standing = (html: string) => run(new Map(reactFiles(componentsOf([], html, { design: 'loaf', lang: 'ko' }).components, 'loaf', new Map()).files.map(f => [f.file, f.text])), PAGE, {}).props
  assert.deepEqual(standing(sheet), { lang: 'en', className: 'a b', title: 'y', style: { color: 'red', margin: '0' }, 'data-page-of': 'loaf' })
  assert.deepEqual(standing('<p>1</p>'), { lang: 'ko', 'data-page-of': 'loaf' })
})

test('no part takes a name that a file for React has for something else', () => {
  const { react } = made({ 'react-node': '<b><slot></slot></b>', 'component-props': '<button type="{type}"></button>', 'a-card': '<p title="{t}"><a-card-props></a-card-props></p>', 'a-card-props': '<i>{x}</i>' })
  for (const [file, text] of react) {
    const names = [...text.matchAll(/^(?:import (?:type )?\{ (.+) \}|export (?:interface|function) (\w+))/gm)].flatMap(m => (m[1] ?? m[2]!).split(', '))
    assert.deepEqual(names, [...new Set(names)], file)
  }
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

test('a row of a table is all that its component makes, whatever stands before it', () => {
  // React calls a space beside the rows of a table a mistake.
  const { react } = made({ 'day-row': '<!-- A day. --> <style>.a { color: red }</style> <tr class="a"><td>{day}</td></tr> ', 'day-link': '<!-- A day. --> <style>.b { color: red }</style> <a class="b">{day}</a> ' })
  assert.equal(run(react, 'DayRow', {}).tag, 'tr')
  // Beside a word it is drawn, and once.
  assert.equal(wordsIn({ inside: run(react, 'DayLink', { day: 'Thu' }) }), ' Thu ')
})

test('an option of a list is a component and no element, and so is a list that is given its options', () => {
  const { elements, react } = made({ 'loaf-option': '<option value="{id}">{name}</option>', 'loaf-list': '<select><loaf-option id="1" name="rye"></loaf-option></select>', 'any-list': '<select><slot></slot></select>', 'two-loaves': '<select><option>rye</option></select>' })
  assert.deepEqual([...elements.keys()], ['two-loaves'])
  const [option] = run(react, 'LoafList', {}).inside as [Drawn]
  assert.deepEqual([option.tag, option.props['value'], option.inside], ['option', '1', ['rye']])
})

test('a list in React shows the option that is chosen on the page, and React hears of it on the list', () => {
  const PARTS = {
    'ui-select': '<p>{label} <select><option value="" disabled selected>Choose</option><slot></slot></select></p>', 'day-select': '<div><ui-select label="Day"><slot></slot></ui-select></div>',
    'own-select': '<select><option>rye</option><option selected="{far}" value="2">fig</option></select>',
  }
  const under = (one: unknown, tag: string): readonly Drawn[] => (Array.isArray(one) ? one.flatMap(o => under(o, tag)) : typeof one === 'string' ? [] : [...((one as Drawn).tag === tag ? [one as Drawn] : []), ...under((one as Drawn).inside, tag)])
  /** The words that the list of a page shows. React takes the first option that is known by what it is told, and else goes by the options. */
  const shown = (sheet: string) => {
    const [list] = under(run(made(PARTS, { sheet }).react, PAGE, {}), 'select'), options = under(list, 'option'), told = list!.props['defaultValue'], says = options.filter(o => o.props['selected'])
    return { words: wordsIn(told === undefined ? says.at(-1) ?? options[0] : options.find(o => (o.props['value'] ?? wordsIn(o)) === told)), warns: says.length > 0 }
  }
  for (const [sheet, words] of [
    ['<ui-select><option>Thu</option></ui-select>', 'Choose'], ['<ui-select><option>Thu</option><option selected>\n Fri  noon </option></ui-select>', 'Fri noon'], ['<day-select><option selected>Thu</option><option>Fri</option></day-select>', 'Thu'],
    ['<own-select></own-select>', 'rye'], ['<own-select far></own-select>', 'fig'], ['<select><option selected>one</option><optgroup label="more"><option selected value="2">two</option></optgroup></select>', 'two'], ['<select value="b"><option>a</option><option>b</option></select>', 'a'],
  ] as const) assert.deepEqual(shown(sheet), { words, warns: false }, sheet)
  // These would show another one, so they say it themselves. React shows that too, with a warning.
  for (const sheet of ['<select><option value="">a</option><option value="" selected>b</option></select>', '<select multiple><option>a</option><option selected>b</option></select>']) assert.deepEqual(shown(sheet), { words: 'b', warns: true }, sheet)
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

test('a line end beside something that draws nothing is no space around a part', () => {
  const textsOf = (html: string) => drawnOf(partOf(html)).filter(isText).map(t => t.value)
  for (const undrawn of ['<style>b{}</style>', '<script>0</script>', '<template><i>No</i></template>', '<link rel="icon" href="a.svg">', '<meta name="a" content="b">', '<title>No</title>', '<!-- No -->']) {
    assert.deepEqual([textsOf(`<b>Rye</b>\n${undrawn}\n`), textsOf(`\n${undrawn}\n<b>Rye</b>`)], [[], []], undrawn)
  }
  // A line that is broken is drawn, so what stands before it is inside of the part.
  assert.deepEqual(textsOf('<b>Rye</b>\n<br>\n'), ['\n'])
})

test('words beside an element are one text in a component, as in the page', () => {
  // A browser rounds the place of each text, so one in two pieces is drawn a hair elsewhere. These need more than one line of code.
  const WORDS = ' is baked in the night and sold out by nine, on every day but Monday, when the oven is cold and nobody is here. '
  assert.equal(run(made({ 'a-note': `<p><b>Rye</b>${WORDS}<b>Fig</b></p>` }).react, 'ANote', {}).inside[1], WORDS)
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
  const code = made({ 'loaf-pic': '<img src="asset:loaf.svg" alt="">' }, { pictures: new Map([['loaf.svg', 'loaf.svg']]) }).elements.get('loaf-pic')!
  for (const isModule of [false, true]) assert.match(markupIn(code, 'https://a.site/design/components/loaf-pic.js', isModule)!, /src="https:\/\/a\.site\/design\/pictures\/loaf\.svg"/)
})

test('a part that a search in the page would open is told, since React only knows it hidden', () => {
  const { lost } = made({ 'day-more': '<div hidden="{how}">more</div>', 'day-list': '<day-more how="until-found"></day-more><day-more how="yes"></day-more><p hidden></p>' })
  assert.deepEqual(lost.map(l => [l.in, l.outcome]), [['components/DayList.tsx', 'approximated']])
})

test('a design runs with an older React unless something on its page or in a part came to React later', () => {
  const needed = (sheet: string, inside = '') => reactFor(componentsOf([{ name: 'day-row', html: `<p>${inside}</p>` }], sheet).components)
  assert.deepEqual(['<button disabled enterkeyhint="next">1</button>', '<img loading="lazy" alt="">', '<table><tr><td align="center">1</td></tr></table>', '<svg slot="a"></svg>'].map(sheet => needed(sheet)), ['17', '17', '17', '19'])
  assert.deepEqual(['<section inert>1</section>', '<i popover>1</i>', '<img fetchpriority="{how}">', '<center>1</center>', '<svg><set to="1"/></svg>', '<table border="1"></table>'].map(inside => needed('<day-row></day-row>', inside)), Array(6).fill('19'))
})

test('scopeRootOf scopes only when every top-level branch is a plain element without conflicting data-part', () => {
  const { components } = componentsOf([
    { name: 'ui-card', html: '<style>.c { color: red }</style><article class="c"><slot></slot></article>' },
    { name: 'ui-wrap', html: '<style>.w { color: blue }</style><ui-card><span class="w"><slot></slot></span></ui-card>' },
    { name: 'ui-slot', html: '<style>b { color: green }</style><slot></slot>' },
    { name: 'ui-mixed', html: '<style>.m { color: purple }</style><h2 class="m">Hi</h2><slot></slot>' },
    { name: 'ui-author', html: '<style>.a { color: orange }</style><div data-part="custom" class="a">Hi</div>' },
    { name: 'ui-row', html: '<style>.r { color: brown }</style><tr class="r"><td>1</td></tr>' },
    { name: 'ui-plain', html: '<span>Hi</span>' },
  ], '')
  assert.equal(scopeRootOf(components.get('ui-card')!, components), 'ui-card, [data-part="ui-card"]')
  assert.equal(scopeRootOf(components.get('ui-row')!, components), '[data-part="ui-row"]')
  for (const name of ['ui-wrap', 'ui-slot', 'ui-mixed', 'ui-author']) {
    assert.equal(scopeRootOf(components.get(name)!, components), undefined, name)
  }
  const react = new Map(reactFiles(components, 'try 1.0.0', new Map()).files.map(f => [f.file, f.text]))
  assert.equal(run(react, 'UiCard', {}).props['data-part'], 'ui-card')
  assert.equal(run(react, 'UiAuthor', {}).props['data-part'], 'custom')
  // One without styles has no need to say it.
  assert.equal(run(react, 'UiPlain', {}).props['data-part'], undefined)
  assert.doesNotMatch(react.get('UiMixed.tsx')!, /data-part=/)
})

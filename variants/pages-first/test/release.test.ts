import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { createHash } from 'node:crypto'
import { mkdtemp, readdir, readFile, rm, unlink, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { promisify } from 'node:util'
import { carry, type Release } from '../src/carry/carry.ts'
import { placeOf, put } from '../src/carry/folder.ts'
import { facesIn } from '../src/carry/fonts.ts'
import { type Parcel, tar } from '../src/carry/tar.ts'
import { type Asset, face } from '../src/compose.ts'
import { OURS } from '../src/expand.ts'
import { families } from '../src/faces.ts'
import { openFonts, type WholeFonts } from '../src/fonts.ts'
import { openFont } from '../src/sfnt.ts'
import { decided } from './decided.ts'
import { letterless } from './letterless.ts'
import { type Drawn, run } from './reacted.ts'

const parcel = (name: string, text = name): Parcel => ({ name, data: Buffer.from(text) })

/** What another program finds in a tar. The sum of every head has to be right, and a long path stands in two pieces. */
function untar(packed: Buffer): Map<string, string> {
  const files = new Map<string, string>(), word = (at: number, length: number) => packed.toString('latin1', at, at + length).replace(/\0[^]*$/, '')
  for (let at = 0; packed[at];) {
    const size = parseInt(word(at + 124, 12), 8), head = Buffer.from(packed.subarray(at, at + 512)), prefix = word(at + 345, 155)
    assert.equal(parseInt(word(at + 148, 8), 8), head.fill(' ', 148, 156).reduce((sum, byte) => sum + byte, 0))
    files.set(`${prefix && `${prefix}/`}${word(at, 100)}`, packed.toString('utf8', at + 512, at + 512 + size))
    at += 512 + Math.ceil(size / 512) * 512
  }
  return files
}

test('the same files make the same tar in any order, and come out of it as they were', () => {
  const long = `${'folder-'.repeat(12)}/${'name-'.repeat(15)}.txt`, files = [parcel('b/page.html', 'x'.repeat(512)), parcel('b/a.txt', '느린빵'), parcel('b/none', ''), parcel(long)]
  assert.deepEqual(tar(files), tar(files.toReversed()))
  assert.deepEqual(untar(tar(files)), new Map(files.map(f => [f.name, f.data.toString()])))
})

test('no file of a tar lands outside its folder or on another file', () => {
  for (const name of ['../a', 'a/../b', '/a', 'a//b', 'a/', '.', 'a\\b', 'a\nb', 'a\0b', '빵', '', `a/${'b'.repeat(101)}`]) assert.throws(() => tar([parcel(name)]), /path/, JSON.stringify(name))
  assert.throws(() => tar([parcel('a/Day.webp'), parcel('a/day.webp')]), /path/)
})

test('a release comes to a disk whole or not at all, and leaves every other one as it is', async t => {
  const out = await mkdtemp(join(tmpdir(), 'design-put-')), first = { name: 'loaf', version: '1.0.0' }, lies = async () => (await readdir(out, { recursive: true })).filter(name => /\.(html|tar)$/.test(name)).sort()
  t.after(() => rm(out, { recursive: true, force: true }))
  // The second file wants a folder where the first one lies.
  await assert.rejects(put(out, first, [parcel('loaf/page'), parcel('loaf/page/more')]))
  assert.deepEqual(await readdir(out), [], 'what stopped halfway leaves something')
  const files = [parcel('loaf/page.html'), parcel('loaf/parts/day.html')]
  await put(out, first, files)
  // The next version has no part any more.
  await put(out, { name: 'loaf', version: '1.0.1' }, [parcel('loaf/page.html')])
  const both = ['loaf-1.0.0/loaf-1.0.0.tar', 'loaf-1.0.0/loaf/page.html', 'loaf-1.0.0/loaf/parts/day.html', 'loaf-1.0.1/loaf-1.0.1.tar', 'loaf-1.0.1/loaf/page.html']
  assert.deepEqual(await lies(), both)
  // Here everything is written, and the move is what fails.
  await assert.rejects(put(out, first, [parcel('loaf/other.html')]))
  assert.deepEqual([await lies(), (await readdir(out)).length], [both, 2])
  assert.ok((await readFile(join(placeOf(out, first), 'loaf-1.0.0.tar'))).equals(tar(files)))
})

const HOSTILE = '# */ </style></script> ${x} `y` ``z`` <b> [a](javascript:x) *b* _c_ \\ "q" | 10시~6시, 1~2개 &lt;'
const FONT = { family: 'Gowun Batang', weight: '400', italic: false, stretch: undefined, level: undefined, data: Buffer.from('letters') }
const picture = (name: string, type = 'image/svg+xml'): [string, Asset] => [name, { name, type, data: Buffer.from(name) }]
const release: Release = {
  name: 'slow-bread', version: '1.0.0', story: [`chosen by a person\n${HOSTILE}`], lang: 'ko',
  foundation: decided(`foundation bread "${HOSTILE.replaceAll('"', '')}"\nscreen = 390px..1440px\ncolour\n  ink = #111 | dark: #eee  because ${HOSTILE}\ntype\n  text.face = "Gowun Batang", "Dongle", serif`),
  sheet: '<img src="asset:a/../../Day"><img src="asset:day.svg"><img src="asset:a-day.svg"><img src="asset:.env"><day-row only="one"></day-row>',
  // Two of the parts have names that come to one name in React, but for a capital.
  parts: [{ name: 'day-row', html: `<!-- ${HOSTILE} --><p title="{only}"><slot></slot></p>` }, { name: 'a-bc', html: '<i>1</i>' }, { name: 'a-b-c', html: '<i>2</i>' }],
  assets: new Map([picture('a/../../Day'), picture('day.svg'), picture('a-day.svg'), picture('unused.png', 'image/png'), picture('../../.zshenv')]),
  pages: [{ name: undefined, html: `<!doctype html>\n<html><head><style data-from="fonts">${face(FONT, FONT.data)}</style></head><body></body></html>\n` }], drawings: [{ frame: '1440 dark', picture: Buffer.from('drawn') }],
}
const fontless: WholeFonts = { whole: async () => undefined }
/** The files of a release by their paths inside it, and what it lost. */
async function carried(change: Partial<Release> = {}, fonts = fontless) {
  const { files, lost } = await carry({ ...release, ...change }, fonts), held = new Map(files.map(f => [f.name.slice('slow-bread/'.length), f.data]))
  return { files, lost, held, text: (name: string) => held.get(name)?.toString() ?? '' }
}

test('a release holds what its list says, under paths that no name of an author reaches out of', async () => {
  const { files, held, text } = await carried({}, { whole: async () => ({ data: Buffer.from('whole'), licence: Buffer.from('OFL') }) })
  assert.deepEqual([...untar(tar(files)).keys()].filter(name => !/^slow-bread(\/[\w-][\w.-]*)+$/.test(name)), [])
  const listed = (JSON.parse(text('release.json')) as { files: Record<string, { sha256: string }> }).files
  assert.deepEqual(new Map(Object.entries(listed).map(([name, { sha256 }]) => [name, sha256])), new Map([...held].filter(([name]) => name !== 'release.json').map(([name, data]) => [name, createHash('sha256').update(data).digest('hex')])))
  // Three of the pictures are used, two of them under names that some disks take for one.
  const pictures = [...held.keys()].filter(name => name.startsWith('pictures/'))
  assert.deepEqual([pictures.length, new Set(pictures.map(p => p.toLowerCase())).size, pictures.filter(p => !text('sheet.html').includes(p))], [3, 3, []])
  assert.equal(text('story.txt').trim().split('\n').length, 1)
})

test('sheet.html stands on its files in the order of a drawing, and asks nobody else', async () => {
  const { held, lost, text } = await carried({
    sheet: `<!-- <head> --><html lang="en"><head><title>bread</title><link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=A"><style>.sheet { background: url(asset:day.svg) }</style><script>stop()</script></head>
      <body onload="stop()"><img src="https://there.example/a.png"><day-row only="one"></day-row><loaf-pic file="a-day.svg"/><table><tbody><day-cells day="two"/></tbody></table><p><day-box></day-box></p></body></html>`,
    parts: [
      { name: 'day-row', html: '<style>.row { background: url(asset:a/../../Day) }</style><p title="{only}"></p>' }, { name: 'loaf-pic', html: '<img src="asset:{file}" alt="">' },
      { name: 'day-cells', html: '<!-- Two cells. --><style>.cells { color: red }</style><tr><td>{day}</td></tr>' }, { name: 'day-box', html: '<div>a block</div>' },
    ],
  }), sheet = text('sheet.html')
  const order = ['ground.css', 'foundation.css', 'components/day-row.css', 'components/day-cells.css', '<title>', 'pictures/day.svg'].map(one => sheet.indexOf(one))
  assert.ok(order.every((at, i) => at > (order[i - 1] ?? 0)), JSON.stringify(order))
  assert.doesNotMatch(sheet, /googleapis|there\.example|stop\(\)/)
  assert.deepEqual([...held].filter(([, data]) => data.includes(OURS)).map(([name]) => name), [], 'nothing that stands in a drawing for its eyes is handed over')
  // What the page names is there, and what it does not is not.
  for (const [, file] of sheet.matchAll(/(?:href="|src="|url\()([^")]+)/g)) assert.ok(held.has(file!), file)
  assert.equal([...held.keys()].filter(name => name.startsWith('pictures/')).length, 3)
  assert.match(text('components/day-row.css'), /@layer components/)
  assert.match(text('components/day-row.css'), /@scope \(day-row, \[data-part="day-row"\]\)/)
  assert.match(text('components/day-row.css'), /url\(\.\.\/pictures\/a-Day\.svg\)/)
  // The attribute of a part is a word for it. A browser takes what follows a part for its content until an end tag comes.
  assert.match(sheet, /<day-row only="one"><\/day-row><loaf-pic file="a-day\.svg"><\/loaf-pic>/)
  // A row of a table is written out, since no element can be one. Styled non-element parts carry data-part for @scope matching.
  assert.match(sheet, /<tbody><tr data-part="day-cells"><td>two<\/td><\/tr><\/tbody>/)
  assert.match(text('components/day-cells.css'), /@scope \(\[data-part="day-cells"\]\)/)
  assert.deepEqual(['components/day-cells.js', 'components/DayCells.tsx'].map(name => held.has(name)), [false, true])
  assert.deepEqual(lost.filter(l => l.in === 'sheet.html').map(l => l.what), ['script', 'onload of body', 'https://there.example/a.png', 'div in p'])
})

test('every picture that a part can show comes along, and the guide writes the way to it', async () => {
  const { held, lost, text } = await carried({
    sheet: '<day-loaf photo="asset:day.svg" file="roll.svg"></day-loaf>', assets: new Map(['day.svg', 'roll.svg', 'loaf.svg', 'bun.svg', 'unused.svg'].map(name => picture(name))),
    // The page has only the first, and gives it all that it takes. The second hands words of its own on to that one.
    parts: [{ name: 'day-loaf', html: '<p><img src="{photo}" alt=""><img src="asset:{file=loaf.svg}" alt=""></p>' }, { name: 'day-pair', html: '<day-loaf photo="{first=asset:day.svg}" file="{second=bun.svg}"></day-loaf><img src="asset:{third=gone.svg}" alt="">' }],
  })
  assert.deepEqual([...held.keys()].filter(name => name.startsWith('pictures/')).sort(), ['bun', 'day', 'loaf', 'roll'].map(name => `pictures/${name}.svg`))
  assert.deepEqual(lost.filter(l => l.in === 'pictures/').map(l => l.what), ['gone.svg'])
  // Both what stands in the page and what a part has when nothing is given to it.
  for (const line of ['<day-loaf photo="slow-bread/pictures/day.svg" file="roll.svg"></day-loaf>', '<day-pair first="slow-bread/pictures/day.svg" second="bun.svg" third="gone.svg">']) assert.ok(text('DESIGN.md').includes(line), line)
})

test('the page is there for React, also beside a part of the same name, and what a component cannot say is told', async () => {
  const { files, lost, text } = await carried({ sheet: '<html lang="ko"><title>Rye</title><style>.b { background: url(asset:day.svg) }</style><body class="night"><page></page></body></html>', parts: [{ name: 'page', html: '<style>.a { color: red }</style><p class="a">inner</p>' }] })
  // Many disks take Page.css and page.css for one file, and a tar with both is refused.
  assert.ok(tar(files).length > 0)
  assert.match(text('components/Page.tsx'), /inner/)
  assert.match(text('components/Page_.tsx'), /<Page \/>/)
  assert.match(text('components/Page_.css'), /url\(\.\.\/pictures\/day\.svg\)/)
  assert.doesNotMatch(text('components/Page_.css'), /@scope/)
  assert.deepEqual(lost.filter(l => l.in === 'components/Page').map(l => l.what), ['title of head', 'class of body', 'lang of html'])
})

test('each of several pages has a file of its own, and is a component that brings what it alone wears', async () => {
  const parts = [{ name: 'site-nav', html: '<style>.nav { color: red }</style><nav class="nav"><a href="menu.html">메뉴</a></nav>' }, { name: 'pages', html: '<style>.p { color: red }</style><b class="p">1</b>' }]
  const sheet = `<style>.no::after { counter-reset: n var(--page-number); content: counter(n) } .all { background: url(asset:day.svg) }</style><header><site-nav></site-nav><a href="menu.html">차림</a></header>
    <main data-page="home"><h1>골목 식당</h1><a href="menu.html">메뉴 보기</a></main><main data-page="menu"><style>.dish { background: url(asset:day.svg) }</style><p class="dish">국밥</p><pages></pages><form action="home.html"><button>담기</button></form></main><footer class="no"></footer>`
  const { files, held, lost, text } = await carried({ sheet, parts, pages: ['home', 'menu'].map(name => ({ name, html: `<title>${name}</title>` })) })
  // Many disks take Pages.css and pages.css for one file, and a tar with both is refused.
  assert.ok(tar(files).length > 0)
  assert.deepEqual([...held.keys()].filter(name => /\.html$|^components\/[A-Z].*\.tsx$/.test(name)).sort(), ['components/Home.tsx', 'components/Menu.tsx', 'components/Pages.tsx', 'components/SiteNav.tsx', 'home.html', 'menu.html', 'parts/pages.html', 'parts/site-nav.html', 'sheet.html'])
  assert.deepEqual(['home', 'menu'].map(name => text(`${name}.html`)), ['<title>home</title>', '<title>menu</title>'])
  // What all of them wear is there once, and the numbers and styles of one go with it.
  assert.match(text('pages.css'), /url\(pictures\/day\.svg\)/)
  assert.doesNotMatch(text('pages.css'), /\.dish/)
  const react = new Map([...held].flatMap(([name, data]): [string, string][] => (name.endsWith('.tsx') ? [[name.slice('components/'.length), data.toString()]] : [])))
  const stylesIn = (all: readonly unknown[]): string[] => (all as readonly (Drawn | string)[]).flatMap(one => (typeof one === 'string' ? [] : one.tag === 'style' ? [one.inside.join('')] : stylesIn(one.inside)))
  assert.deepEqual(['Home', 'Menu'].map(name => stylesIn(run(react, name, {}) as unknown as readonly unknown[])), [
    [':root { --page-number: 1; --page-count: 2 }'], [':root { --page-number: 2; --page-count: 2 }', '.dish { background: url(file:///release/pictures/day.svg) }'],
  ])
  // A press on the button does nothing in a file that sends nothing, and a part cannot say which page is open.
  assert.deepEqual(lost.filter(l => l.what === 'form' || l.what === 'aria-current').map(l => l.in), ['menu.html', 'components/site-nav'])
  const asked = [...text('DESIGN.md').matchAll(/(?:href="|src="|import '\.\/|from '\.\/)slow-bread\/([^"']+)|`([\w-]+\.(?:html|css|json))`/g)].map(m => m[1] ?? m[2]!)
  assert.ok(asked.includes('pages.css') && asked.includes('menu.html'))
  assert.deepEqual(asked.filter(file => !held.has(file) && !held.has(`${file}.tsx`)), [])
})

test('a part and a picture of a release run nothing either, and one that never did goes out as it came', async () => {
  const drawing = (inside: string): Asset => ({ name: inside, type: 'image/svg+xml', data: Buffer.from(`<?xml version="1.0"?>\n<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 9 9">${inside}<foreignObject><p title='a &lt; b'>1<br/>2</p></foreignObject></svg>`) })
  const { lost, held, text } = await carried({
    sheet: '<img src="asset:a.svg"><img src="asset:b.svg"><day-row></day-row>', assets: new Map([['a.svg', { ...drawing('<script>stop()</script><image href="https://there.example/a.png"/>'), name: 'a.svg' }], ['b.svg', { ...drawing(''), name: 'b.svg' }]]),
    parts: [{ name: 'day-row', html: '<P onclick="stop()">{day}<img src="https://there.example/b.png"></P><script>stop()</script>' }, { name: 'day-name', html: '<P>{day}' }],
  })
  assert.deepEqual([text('parts/day-row.html'), text('parts/day-name.html')], ['<p>{day}<img></p>', '<P>{day}'])
  assert.deepEqual(held.get('pictures/b.svg'), drawing('').data)
  // What has been written anew has to be a drawing still, and by the rules of XML.
  assert.equal(text('pictures/a.svg').trim(), '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 9 9"><image></image><foreignObject><p title="a &#60; b">1<br></br>2</p></foreignObject></svg>')
  assert.deepEqual(lost.filter(l => l.in === 'pictures/a.svg').map(l => l.what), ['script', 'https://there.example/a.png'])
})

test('a whole font goes out as it came, and with its licence', async t => {
  const folder = await mkdtemp(join(tmpdir(), 'design-fonts-')), fonts = openFonts(folder), family = families.get('gowun batang')!, regular = { weight: '400', italic: false }
  t.after(() => rm(folder, { recursive: true, force: true }))
  const font = openFont(letterless()), whole = () => fonts.whole(family.family, regular)
  await fonts.add(family, regular, font, undefined)
  assert.equal(await whole(), undefined)
  await fonts.add(family, regular, font, 'OFL')
  const found = await whole()
  assert.deepEqual([found?.data.toString('latin1', 0, 4), found?.licence.toString()], ['wOF2', 'OFL'])
  for (const file of await readdir(folder)) if (file.endsWith('.ttf')) await writeFile(join(folder, file), 'something else')
  assert.equal(await whole(), undefined)
})

test('the fonts of a drawn page can lie in files with the same measures', () => {
  const cut = { ...FONT, level: { hangul: 0.9, capital: 0.7, middle: 0.38 } }, rules = [cut, { ...FONT, family: 'Fraunces', weight: '100 900', italic: true, stretch: '75% 125%' }].map(c => face(c, c.data))
  // Only what the engine wrote counts, and not what an author wrote before or after it.
  const other = `<style data-from="fonts">${face({ ...FONT, family: 'Dongle' }, FONT.data)}</style>`
  const found = facesIn(`<!doctype html>\n<!--${other}--><html><head><style data-from="foundation"></style><style data-from="fonts">${rules.join('\n')}</style>${other}</head><body>${other}</body></html>`)
  assert.deepEqual(found.map(f => [f.family, f.weight, f.italic]), [['Gowun Batang', '400', false], ['Fraunces', '100 900', true]])
  assert.deepEqual(found.map(f => f.rule('there.woff2')), rules.map(r => r.replace(/url\([^)]*\)/, 'url("there.woff2")')))
})

test('a foundation goes out before there is a page, in the same files, and none of them names one that is not there', async () => {
  const whole = await carried()
  // The second one has parts already, one of which is no element that a page could take.
  for (const parts of [[], [...release.parts, { name: 'a-line', html: '<tr><td><day-row></day-row></td></tr>' }]]) {
    const alone = await carried({ sheet: undefined, parts })
    for (const name of ['foundation.txt', 'foundation.css', 'ground.css', 'tailwind.css', 'tokens.json', 'tokens.dark.json']) assert.ok(whole.held.get(name)?.equals(alone.held.get(name) ?? Buffer.alloc(0)), name)
    assert.equal(alone.text('specimen.html'), release.pages[0]!.html)
    for (const file of ['page.html', 'sheet.html', 'Page.tsx', '<Page']) assert.deepEqual([...alone.held].filter(([, data]) => data.includes(file)).map(([name]) => name), [], file)
    assert.equal([...alone.held.keys()].filter(name => name.endsWith('.tsx')).length, parts.length)
  }
})

test('a font that is not in the folder leaves no rule behind that asks for it', async () => {
  const { lost, text } = await carried()
  assert.doesNotMatch(text('foundation.css'), /@font-face/)
  assert.deepEqual(lost.filter(l => l.in === 'fonts/').map(l => l.what), ['Gowun Batang 400', 'Dongle'])
})

test('words of an author stay words in the guide', async () => {
  const { text } = await carried(), guide = text('DESIGN.md')
  assert.ok(guide.includes('javascript:x'))
  // What is escaped is a letter, and what stands between two fences of one length is code. Nothing that is left may mean anything.
  const left = guide.replace(/\\[^]|(?<!`)(`+)(?!`)[^]*?(?<!`)\1(?!`)/g, '')
  assert.doesNotMatch(left, /[`<[*_~]|&\w+;/)
  assert.doesNotMatch(guide, /^# (?!slow-bread$)/m)
})

test('whoever does what the guide says loads files that are there, each after what it stands on', async () => {
  // Two of them are shorter in the page than the row of a day, and no page without a framework can have them.
  const parts = [
    { name: 'a-b', html: '<tr><td>1</td></tr>' }, { name: 'day-row', html: '<style>.day { color: red }</style><p class="day"><slot></slot><b-c></b-c></p>' },
    { name: 'b-c', html: '<style>.c { color: red }</style><i class="c">!</i>' }, { name: 'page', html: '<style>.a { color: red }</style><p class="a">1</p>' },
  ]
  const { held, text } = await carried({ parts, sheet: '<style>.b { color: red }</style><table><tbody><a-b></a-b></tbody></table><day-row>Thursday</day-row><page></page>' })
  const asked = [...text('DESIGN.md').matchAll(/(?:href="|src="|import '\.\/|from '\.\/)slow-bread\/([^"']+)/g)].map(m => m[1]!), first = ['ground.css', 'foundation.css', 'components/day-row.css', 'components/b-c.css']
  assert.deepEqual(asked, [...first, 'components/day-row.js', 'components/b-c.js', ...first, 'components/page.css', 'components/Page_.css', 'components/Page_'])
  assert.deepEqual(asked.filter(file => !held.has(file) && !held.has(`${file}.tsx`)), [])
})

test('the guide documents scoped part styles while still naming global keyframes and unscoped page selectors', async () => {
  const partCss = `/* It isn't .old */ .card, .a:not(.b) > h3 { content: 'x' } ul li, .day a[href$=".pdf"] { margin: 0.5em } @keyframes rise { 0.5% { top: 0 } }`
  const pageCss = `.hero { color: red } section p { margin: 0 }`
  const { text } = await carried({
    sheet: `<style>${pageCss}</style><day-row></day-row>`,
    parts: [{ name: 'day-row', html: `<style>${partCss}</style><p class="card"></p>` }],
  })
  const guide = text('DESIGN.md')
  const start = guide.indexOf('## Components'), end = guide.indexOf('## Files')
  assert.ok(start >= 0 && end > start, guide)
  const componentsSection = guide.slice(start, end)
  // Lines of code stand between fences of the same letter that names stand between.
  const told = new Set([...componentsSection.replace(/^(`{3,}).*\n[^]*?\n\1$/gm, '').matchAll(/`([^`]+)`/g)].map(m => m[1]))
  assert.ok(told.has('@layer components') && told.has('@scope'), componentsSection)
  // Scoped part classes/elements do not leak globally; @keyframes and unscoped Page.css selectors do.
  assert.deepEqual(['rise', 'hero', 'section p'].filter(name => !told.has(name)), [])
  assert.deepEqual(['card', 'a', 'b', 'day', 'ul li', 'pdf', 'old', '5', 'h3'].filter(name => told.has(name)), [])
  // Wrapper or mixed top-level parts fall back to @layer components without @scope and have their global classes reported.
  const wrapped = await carried({
    sheet: '<ui-wrap>hi</ui-wrap>',
    parts: [
      { name: 'ui-card', html: '<article><slot></slot></article>' },
      { name: 'ui-wrap', html: '<style>.wrap-only { color: blue }</style><ui-card><slot></slot></ui-card>' },
    ],
  })
  assert.match(wrapped.text('components/ui-wrap.css'), /@layer components \{\n  \.wrap-only \{ color: blue \}\n\}/)
  assert.doesNotMatch(wrapped.text('components/ui-wrap.css'), /@scope/)
  assert.match(wrapped.text('DESIGN.md'), /`wrap-only`/)
})

test('verify.mjs ships in every release and detects hash drift, missing files, extra files, and token inconsistencies', async t => {
  const runNode = promisify(execFile)
  const check = async (dir: string) => {
    try {
      const { stdout, stderr } = await runNode(process.execPath, [join(dir, 'verify.mjs')])
      return { ok: true as const, stdout, stderr }
    } catch (error) {
      const e = error as { stdout?: string; stderr?: string; code?: number }
      return { ok: false as const, stdout: e.stdout ?? '', stderr: e.stderr ?? '', code: e.code }
    }
  }

  const out = await mkdtemp(join(tmpdir(), 'design-verify-'))
  t.after(() => rm(out, { recursive: true, force: true }))
  const { files, held, text } = await carried()
  assert.ok(held.has('verify.mjs'))
  const manifest = JSON.parse(text('release.json')) as { files: Record<string, { sha256: string; bytes: number }> }
  assert.ok('verify.mjs' in manifest.files)
  assert.match(text('DESIGN.md'), /`verify\.mjs`/)
  await put(out, release, files)
  const dir = join(placeOf(out, release), release.name)

  // Fresh unpacked release passes verification.
  const clean = await check(dir)
  assert.equal(clean.ok, true, clean.stderr)
  assert.match(clean.stdout, /^OK slow-bread@1\.0\.0: \d+ files verified, \d+ tokens\n$/)

  // Tampering with any shipped file fails with a clear hash mismatch.
  const originalCss = await readFile(join(dir, 'foundation.css'))
  await writeFile(join(dir, 'foundation.css'), `${originalCss.toString('utf8')}/* drifted */\n`)
  const tampered = await check(dir)
  assert.equal(tampered.ok, false)
  assert.match(tampered.stderr, /hash mismatch: foundation\.css/)
  await writeFile(join(dir, 'foundation.css'), originalCss)

  // Unexpected untracked files inside the release directory fail verification.
  await writeFile(join(dir, 'stale.css'), 'body { color: red }\n')
  const extra = await check(dir)
  assert.equal(extra.ok, false)
  assert.match(extra.stderr, /unexpected file: stale\.css/)
  await unlink(join(dir, 'stale.css'))

  // Missing a listed file fails verification.
  const originalGuide = await readFile(join(dir, 'DESIGN.md'))
  await unlink(join(dir, 'DESIGN.md'))
  const missing = await check(dir)
  assert.equal(missing.ok, false)
  assert.match(missing.stderr, /missing file: DESIGN\.md/)
  await writeFile(join(dir, 'DESIGN.md'), originalGuide)

  // Broken token completeness (dangling alias, even if release.json hashes are recomputed) fails verification.
  const originalTokens = await readFile(join(dir, 'tokens.json'), 'utf8')
  const brokenTokens = originalTokens.replace('"colour": {', '"colour": {\n    "ghost": {"$value":"{colour.nobody}"},')
  const brokenManifest = JSON.parse(await readFile(join(dir, 'release.json'), 'utf8')) as { files: Record<string, { sha256: string; bytes: number }> }
  brokenManifest.files['tokens.json'] = { sha256: createHash('sha256').update(brokenTokens).digest('hex'), bytes: Buffer.byteLength(brokenTokens) }
  await writeFile(join(dir, 'tokens.json'), brokenTokens)
  await writeFile(join(dir, 'release.json'), `${JSON.stringify(brokenManifest, null, 2)}\n`)
  const broken = await check(dir)
  assert.equal(broken.ok, false)
  assert.match(broken.stderr, /references missing token "\{colour\.nobody\}"/)
  assert.match(broken.stderr, /missing custom property "--ghost"/)
  assert.match(broken.stderr, /tokens\.dark\.json: missing token "colour\.ghost"/)

  // A release without a foundation also passes verify.mjs cleanly.
  const plainOut = await mkdtemp(join(tmpdir(), 'design-verify-plain-'))
  t.after(() => rm(plainOut, { recursive: true, force: true }))
  const plain = await carried({ foundation: undefined })
  await put(plainOut, release, plain.files)
  const plainCheck = await check(join(placeOf(plainOut, release), release.name))
  assert.equal(plainCheck.ok, true, plainCheck.stderr)
  assert.match(plainCheck.stdout, /^OK slow-bread@1\.0\.0: \d+ files verified\n$/)
})

import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { createHash } from 'node:crypto'
import { mkdtemp, readdir, readFile, rm, unlink, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { test } from 'node:test'
import { promisify } from 'node:util'
import { carry, type Release } from '../src/carry/carry.ts'
import { componentsOf } from '../src/carry/components/part.ts'
import { placeOf, put } from '../src/carry/folder.ts'
import { facesIn } from '../src/carry/fonts.ts'
import { type Start, startsOf } from '../src/carry/starts.ts'
import { type Parcel, tar } from '../src/carry/tar.ts'
import { type Asset, face } from '../src/compose.ts'
import { OURS } from '../src/expand.ts'
import { families } from '../src/faces.ts'
import { openFonts, type WholeFonts } from '../src/fonts.ts'
import { openFont } from '../src/sfnt.ts'
import { decided } from './decided.ts'
import { missedIn } from './guided.ts'
import { letterless } from './letterless.ts'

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
const release = {
  name: 'slow-bread', version: '1.0.0', story: [`chosen by a person\n${HOSTILE}`], lang: 'ko',
  foundation: decided(`foundation bread "${HOSTILE.replaceAll('"', '')}"\nscreen = 390px..1440px\ncolour\n  ink = #111 | dark: #eee  because ${HOSTILE}\ntype\n  text.face = "Gowun Batang", "Dongle", serif`),
  sheet: '<img src="asset:a/../../Day"><img src="asset:day.svg"><img src="asset:a-day.svg"><img src="asset:.env"><day-row only="one"></day-row>',
  // Two of the parts have names that come to one name in React, but for a capital.
  parts: [{ name: 'day-row', html: `<!-- ${HOSTILE} --><p title="{only}"><slot></slot></p>` }, { name: 'a-bc', html: '<i>1</i>' }, { name: 'a-b-c', html: '<i>2</i>' }],
  assets: new Map([picture('a/../../Day'), picture('day.svg'), picture('a-day.svg'), picture('unused.png', 'image/png'), picture('../../.zshenv')]),
  page: `<!doctype html>\n<html><head><style data-from="fonts">${face(FONT, FONT.data)}</style></head><body></body></html>\n`, drawings: [{ frame: '1440 dark', picture: Buffer.from('drawn') }], phone: undefined,
} satisfies Release
const fontless: WholeFonts = { whole: async () => undefined }
/** The files of a release by their paths inside it, and what it lost. */
async function carried(change: Partial<Release> = {}, fonts = fontless) {
  const { files, lost } = await carry({ ...release, ...change }, fonts), held = new Map(files.map(f => [f.name.slice('slow-bread/'.length), f.data]))
  const text = (name: string) => held.get(name)?.toString() ?? '', { begin } = JSON.parse(text('release.json')) as { begin: readonly Start[] }
  return { files, lost, held, text, begin }
}

test('a release holds what its list says, under paths that no name of an author reaches out of', async () => {
  const { files, held, text } = await carried({}, { whole: async family => ({ family, data: Buffer.from('whole'), licence: Buffer.from('OFL') }) })
  assert.deepEqual([...untar(tar(files)).keys()].filter(name => !/^slow-bread(\/[\w-][\w.-]*)+$/.test(name)), [])
  const listed = (JSON.parse(text('release.json')) as { files: Record<string, { sha256: string }> }).files
  assert.deepEqual(new Map(Object.entries(listed).map(([name, { sha256 }]) => [name, sha256])), new Map([...held].filter(([name]) => name !== 'release.json').map(([name, data]) => [name, createHash('sha256').update(data).digest('hex')])))
  // Three of the pictures are used, two of them under names that some disks take for one.
  const pictures = [...held.keys()].filter(name => name.startsWith('pictures/'))
  assert.deepEqual([pictures.length, new Set(pictures.map(p => p.toLowerCase())).size, pictures.filter(p => !text('sheet.html').includes(p))], [3, 3, []])
  assert.equal(text('story.txt').trim().split('\n').length, 1)
})

test('a page that no app shows as its screen has no code for apps, and the release says so', async () => {
  const { held, lost } = await carried(), told = (all: typeof lost) => all.filter(one => one.in === 'screen.json').length
  assert.deepEqual([[...held.keys()].filter(name => /^(?:swift|compose|react-native|lib)\/|^(?:Package\.swift|build\.gradle\.kts|pubspec\.yaml|screen\.(?:json|d\.ts))$/.test(name)), told(lost)], [[], 1])
  // Where nobody has written a page yet, none is missed.
  assert.equal(told((await carried({ sheet: undefined })).lost), 0)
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
  assert.match(text('components/day-row.css'), /url\(\.\.\/pictures\/a-Day\.svg\)/)
  // The attribute of a part is a word for it. A browser takes what follows a part for its content until an end tag comes.
  assert.match(sheet, /<day-row only="one"><\/day-row><loaf-pic file="a-day\.svg"><\/loaf-pic>/)
  // A row of a table is written out, since no element can be one. What it is stands in its own file.
  assert.match(sheet, /<tbody><tr><td>two<\/td><\/tr><\/tbody>/)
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
  assert.deepEqual(lost.filter(l => l.in === 'components/Page').map(l => l.what), ['title of head'])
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
  assert.deepEqual(found.map(f => [f.family, f.weight, f.italic, f.isLevelled]), [['Gowun Batang', '400', false, true], ['Fraunces', '100 900', true, false]])
  assert.deepEqual(found.map(f => f.rule('there.woff2')), rules.map(r => r.replace(/url\([^)]*\)/, 'url("there.woff2")')))
})

test('a foundation goes out before there is a page, in the same files, and none of them names one that is not there', async () => {
  const whole = await carried()
  // The second one has parts already, one of which is no element that a page could take.
  for (const parts of [[], [...release.parts, { name: 'a-line', html: '<tr><td><day-row></day-row></td></tr>' }]]) {
    const alone = await carried({ sheet: undefined, parts })
    for (const name of ['foundation.txt', 'foundation.css', 'ground.css', 'tailwind.css', 'tokens.json', 'tokens.dark.json']) assert.ok(whole.held.get(name)?.equals(alone.held.get(name) ?? Buffer.alloc(0)), name)
    for (const file of ['page.html', 'sheet.html', 'Page.tsx', '<Page']) assert.deepEqual([...alone.held].filter(([, data]) => data.includes(file)).map(([name]) => name), [], file)
    assert.deepEqual(alone.begin.map(({ kit, opens }) => [kit, alone.held.has(opens)]), [['web', true], ['react', true]])
    assert.equal([...alone.held.keys()].filter(name => name.endsWith('.tsx')).length, parts.length)
  }
})

test('the page of a release is the one that was drawn, with a word before its fonts that they are for it alone', async () => {
  for (const [sheet, file] of [[release.sheet, 'page.html'], [undefined, 'specimen.html']] as const) {
    const page = (await carried({ sheet })).text(file), word = /(?<=<style data-from="fonts">)\/\*[^*]+\*\/\n(?=@font-face )/.exec(page)
    assert.ok(word, file)
    assert.equal(page.replace(word[0], ''), release.page)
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
  const { held, text, begin } = await carried({ parts, sheet: '<style>.b { color: red }</style><table><tbody><a-b></a-b></tbody></table><day-row>Thursday</day-row><page></page>' })
  const asked = [...text('DESIGN.md').matchAll(/(?:href="|src="|import '\.\/|from '\.\/)slow-bread\/([^"']+)/g)].map(m => m[1]!), first = ['ground.css', 'foundation.css']
  // A part that goes into another site has the styles that keep to it. In React the page brings all of its own in one sheet.
  assert.deepEqual(asked, [
    ...first, 'components/day-row.scoped.css', 'components/b-c.scoped.css', 'components/day-row.js', 'components/b-c.js',
    'components/Page_.css', 'components/Page_',
  ])
  assert.deepEqual(asked.filter(file => !held.has(file) && !held.has(`${file}.tsx`)), [])
  // A program is told the same lines, and which file to read first.
  assert.deepEqual(begin.map(({ kit, opens }) => [kit, held.has(opens)]), [['web', true], ['react', true]])
  for (const { code } of begin.flatMap(one => one.writes)) assert.ok(text('DESIGN.md').includes(`\n${code}\n`), code)
})

test('whoever takes one kind of code has every file that it asks for, and none that is only for another kind', async () => {
  const fonts: WholeFonts = { whole: async family => ({ family, data: Buffer.from('whole'), licence: Buffer.from('OFL') }) }
  /** The files that this one asks for. An element keeps the address of the folder of its pictures. */
  const askedIn = (file: string, text: string) => [
    ...[...text.matchAll(/(?:href="|src="|url\(|new URL\('|from ')((?:\.{1,2}\/)*[\w-][\w./-]*[\w-])['")]/g)].map(([, to]) => join(dirname(file), to!)).map(to => (file.endsWith('.tsx') && !/\.\w+$/.test(to) ? `${to}.tsx` : to)),
    ...[...text.matchAll(/\$\{pictures\}([\w.-]+)/g)].map(([, name]) => `pictures/${name}`),
  ]
  const sheet = '<style>.sheet { background: url(asset:day.svg) }</style><day-row only="one"></day-row><table><tbody><day-cells></day-cells></tbody></table>'
  const parts = [{ name: 'day-row', html: '<style>.row { background: url(asset:a/../../Day) }</style><p title="{only}"><img src="asset:a-day.svg" alt=""><slot></slot></p>' }, { name: 'day-cells', html: '<tr><td>1</td></tr>' }]
  for (const change of [{ sheet, parts }, { sheet: undefined, parts }]) {
    const { held, begin, text } = await carried(change, fonts)
    for (const { kit, opens, writes, takes } of begin) {
      const own = takes.filter(file => /\.(?:html|css|js|tsx)$/.test(file)).flatMap(file => askedIn(file, text(file))).filter(file => file !== 'components/react.tsx')
      const lines = writes.flatMap(({ code }) => [...code.matchAll(/slow-bread\/([\w./-]+)/g)].map(([, file]) => file!)).map(file => (/\.\w+$/.test(file) ? file : `${file}.tsx`))
      assert.ok(own.length > 0 && lines.length > 0, `${kit} asks for nothing`)
      assert.deepEqual([opens, 'DESIGN.md', ...lines, ...own].filter(file => !takes.includes(file)), [], kit)
      assert.deepEqual(takes.filter(file => !held.has(file)), [], kit)
    }
    assert.deepEqual(missedIn(text('DESIGN.md'), begin, [...held.keys()]), [])
    const [web, react] = begin.map(({ takes }) => takes)
    assert.deepEqual([web!.filter(file => file.endsWith('.tsx')), react!.filter(file => file.endsWith('.js') || file === 'sheet.html')], [[], []])
  }
})

// The board shows no file of a release that says how to begin with something that it has no name for. Its own test reads this file, too.
test('the board of the studio knows every kind of code that a release can have', async () => {
  const known = JSON.parse(await readFile(new URL('../../../dashboard/src/api/fixtures/design-studio-answers.json', import.meta.url), 'utf8')) as { release_files: { begin: readonly Start[] } }
  const { components } = componentsOf([], '<p>1</p>'), all = startsOf({ name: 'loaf', foundation: undefined, components, called: new Map(), apps: { called: new Map(), widgets: new Map() }, isTyped: false, isLinked: false, files: new Set(), takes: new Map(), address: () => undefined })
  assert.deepEqual(known.release_files.begin.map(({ kit }) => kit), all.map(({ kit }) => kit))
})

test('the guide names what the styles of the parts can share with a site', async () => {
  const css = `/* It isn't .old */ .card, .a:not(.b) > h3 { content: 'x' } ul li, .day a[href$=".pdf"] { margin: 0.5em } @keyframes rise { 0.5% { top: 0 } }`
  // The styles of the second one hold everywhere, since nothing of it can say whose it is. So a site has to know that they are about every such li.
  for (const [markup, isOpen] of [['<p class="card"></p>', false], ['<slot></slot>', true]] as const) {
    const { text } = await carried({ sheet: '<day-row></day-row>', parts: [{ name: 'day-row', html: `<style>${css}</style>${markup}` }] })
    // Lines of code stand between fences of the same letter that names stand between.
    const told = new Set([...text('DESIGN.md').replace(/^(`{3,}).*\n[^]*?\n\1$/gm, '').matchAll(/`([^`]+)`/g)].map(m => m[1]))
    assert.deepEqual(['card', 'a', 'b', 'day', 'rise'].filter(name => !told.has(name)), [])
    assert.deepEqual(['pdf', 'old', '5', 'h3', 'ul li'].filter(name => told.has(name)), isOpen ? ['ul li'] : [])
  }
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

  // One without a foundation passes as well, and so does a draft that somebody took without giving it out.
  for (const [version, says] of [['1.0.0', /^OK slow-bread@1\.0\.0: \d+ files verified\n$/], [undefined, /^OK slow-bread: \d+ files verified\n$/]] as const) {
    const plainOut = await mkdtemp(join(tmpdir(), 'design-verify-plain-'))
    t.after(() => rm(plainOut, { recursive: true, force: true }))
    await put(plainOut, release, (await carried({ foundation: undefined, version })).files)
    const plainCheck = await check(join(placeOf(plainOut, release), release.name))
    assert.equal(plainCheck.ok, true, plainCheck.stderr)
    assert.match(plainCheck.stdout, says)
  }
})

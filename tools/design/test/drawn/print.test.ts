// What leaves for paper, held against the page that it was made from: where
// its pictures lie, what its words are, and what is told of it.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { isDictionary, type Pdf, readPdf, type Value } from '../../src/carry/pdf.ts'
import { picturesOn } from '../../src/carry/pictured.ts'
import { print, type Wish } from '../../src/carry/print.ts'
import { compose } from '../../src/compose.ts'
import { type Browser, startBrowser } from '../../src/eyes/browser.ts'
import { readPng } from '../../src/eyes/png.ts'
import { browser as program, start } from '../program.ts'

const FRAME = { width: 600, height: 400, fixed: true, dark: false }, INK = '#26150d'

/** A picture of so many px both ways, half dark and half pale, as the simplest file that a browser reads. */
function bitmap(across: number): string {
  const HEAD = 54, ABOUT = 40, file = Buffer.alloc(HEAD + across * across * 4, 0x55)
  file.fill(0, 0, HEAD).fill(0xcc, HEAD + (across * across * 4) / 2).write('BM', 'latin1')
  for (const [at, n] of [[2, file.length], [10, HEAD], [14, ABOUT], [18, across], [22, across]] as const) file.writeUInt32LE(n, at)
  file.writeUInt16LE(1, 26)
  file.writeUInt16LE(32, 28)
  return `data:image/bmp;base64,${file.toString('base64')}`
}
/** It crosses the lower edge of the frame, and nothing moves it on the screen. */
const PLACE = { left: 50, top: 300, width: 200, height: 200 }
const mark = `<img class="mark" alt="" src="${bitmap(40)}" style="position:absolute;${Object.entries(PLACE).map(([name, n]) => `${name}:${n}px`).join(';')}">`

/** What a viewer finds when it looks for words. It has the meaning of each letter from a table that goes with the font. */
function wordsOf(pdf: Pdf): string {
  const { under } = pdf
  const tableOf = (font: Value | undefined) => {
    const body = pdf.body(under(font, '/ToUnicode')), table = new Map<string, string>()
    for (const [, letter = '', means = ''] of body.matchAll(/^<(\w+)> <(\w+)>$/gm)) table.set(letter, String.fromCharCode(...(means.match(/.{4}/g) ?? []).map(n => parseInt(n, 16))))
    for (const [, from = '', to = '', means = ''] of body.matchAll(/^<(\w+)> <(\w+)> <(\w+)>$/gm)) {
      const first = parseInt(from, 16)
      for (let n = first; n <= parseInt(to, 16); n++) table.set(n.toString(16).toUpperCase().padStart(from.length, '0'), String.fromCharCode(parseInt(means, 16) + n - first))
    }
    return table
  }
  const read = (stream: Value | undefined, resources: Value | undefined): string => {
    let table = new Map<string, string>(), words = ''
    for (const [, font, letters, group = ''] of pdf.body(stream).matchAll(/(\/\S+) [\d.]+ Tf|<(\w+)> Tj|(\/\S+) Do/g)) {
      const drawn = under(resources, '/XObject', group)
      if (font) table = tableOf(under(resources, '/Font', font))
      else if (letters) words += (letters.match(new RegExp(`.{${[...table.keys()][0]?.length ?? 4}}`, 'g')) ?? []).map(letter => table.get(letter) ?? '?').join('')
      else if (under(drawn, '/Subtype') === '/Form') words += read(drawn, under(drawn, '/Resources'))
    }
    return words
  }
  return read(under(pdf.page, '/Contents'), under(pdf.page, '/Resources'))
}

/** How far the masks of a page reach, in px, for a viewer that reads that in the space of the page as Preview does. */
function reachesIn(pdf: Pdf): readonly (readonly [left: number, top: number, right: number, low: number])[] {
  const PX = 72 / 96, high = pdf.numbers(pdf.under(pdf.page, '/MediaBox'))[3] ?? 0
  const all = (resources: Value | undefined): (readonly [number, number, number, number])[] => {
    const inside = (name: string) => { const held = pdf.follow(pdf.under(resources, name)); return isDictionary(held) ? [...held.values()] : [] }
    const masks = inside('/ExtGState').flatMap(state => pdf.under(state, '/SMask', '/G') ?? [])
    return [...masks.map(mask => { const [left = 0, low = 0, right = 0, top = 0] = pdf.numbers(pdf.under(mask, '/BBox')); return [left / PX, (high - top) / PX, right / PX, (high - low) / PX] as const }), ...[...masks, ...inside('/XObject')].flatMap(group => all(pdf.under(group, '/Resources')))]
  }
  return all(pdf.under(pdf.page, '/Resources'))
}

async function made(browser: Browser, html: string, { dark = false, ...wish }: Wish & { readonly dark?: boolean } = {}) {
  const page = compose({ html, lang: 'en', css: '', parts: [], assets: new Map() }).leaving(''), { files, lost, say } = await print(browser, page, { ...FRAME, dark }, wish)
  const held = new Map(files.map(f => [f.name, f.data])), pdf = readPdf(held.get(`print/600x400${dark ? '-dark' : ''}.pdf`)!)
  return { held, lost, say, pdf, words: wordsOf(pdf), box: (name: string) => pdf.numbers(pdf.under(pdf.page, name)), marks: picturesOn(pdf).filter(p => p.across === 40).map(p => p.at) }
}

const out = `<i style="position:absolute;left:500px;top:20px;width:900px;height:40px;background:${INK}"></i>`, text = '<h1>Slow bread</h1><p>Baked at four</p>'
const PAGES: readonly (readonly [what: string, html: string])[] = [
  ['a page with something that stands out at its right side', `<style>body{margin:0}</style>${text}${out}`],
  ['a page whose body hides that', `<style>body{margin:0;overflow:hidden;height:400px}</style>${text}${out}`],
  ['a page whose root hides it, and that begins at its right side', `<style>html{overflow:hidden}body{direction:rtl}</style>${text}${out}`],
  ['a page that is longer than its frame', `<style>body{background:linear-gradient(#fff,#cde)}</style>${text}<div style="height:900px"></div>`],
  ['a page that ends above the lower edge, with something that is held there', `<style>body{background:linear-gradient(#fff,#cde)}</style>${text}<b style="position:fixed;bottom:0;right:0">Open</b>`],
  ['a longer one with something that is held at the lower edge', `${text}<div style="height:900px"></div><b style="position:fixed;bottom:0;right:0">Open</b>`],
  ['a page that is written from the top down', `<style>body{margin:0;writing-mode:vertical-rl}</style>${text}`],
  ['a page whose root is narrower than its frame, with a margin above it', `<style>html{width:500px;margin:20px auto;background:linear-gradient(#fff,#cde)}</style>${text}`],
]

test('a page for paper has every picture where the drawing has it, every word as a word, and one size', { skip: !program }, async () => {
  const browser = await startBrowser(program!), amiss: string[] = []
  try {
    for (const [what, html] of PAGES) {
      const { lost, words, box, marks } = await made(browser, html + mark), size = box('/MediaBox'), soft = lost.flatMap(l => (l.outcome === 'approximated' ? [l.what] : []))
      if (size.join(' ') !== '0 0 450 300') amiss.push(`${what} is ${size.join(' ')}`)
      // The lower half of the picture is beside the paper.
      const place = [PLACE.left, PLACE.top, PLACE.width, FRAME.height - PLACE.top], lies = marks.map(m => [m.x, m.y, m.width, m.height])
      if (lies.length !== 1 || !place.every((n, i) => Math.abs((lies[0]?.[i] ?? 0) - n) < 1)) amiss.push(`${what} has its picture at ${JSON.stringify(lies)}`)
      if (!['Slow bread', 'Baked at four'].every(word => words.includes(word))) amiss.push(`${what} has the words "${words}"`)
      if (soft.join() !== 'img.mark') amiss.push(`${what} tells of ${soft.join()}`)
    }
    // Its root is wider than the sheet, so it cannot be held in a box of that size without moving.
    const { lost } = await made(browser, `<style>html{width:700px}</style>${text}`)
    if (lost.map(l => l.what).join() !== 'html') amiss.push(`a page whose root is too wide tells of ${lost.map(l => l.what).join()}`)
  } finally { await browser.close() }
  assert.deepEqual(amiss, [])
})

test('what leaves for paper is the same twice, and its pictures are as large as they say', { skip: !program }, async () => {
  const browser = await startBrowser(program!), html = `<style>body{margin:0;background:radial-gradient(${INK} 1.5px,#fff0 2px) 0 0/12px 12px,#fffaf0}</style>${text}`
  try {
    const once = await made(browser, html), twice = await made(browser, html), sizes = [...once.held].filter(([name]) => name.endsWith('.png')).map(([name, data]) => { const { width, height } = readPng(data); return [name, width, height] })
    assert.deepEqual([...once.held].flatMap(([name, data]) => (twice.held.get(name)?.equals(data) ? [] : [name])), [])
    assert.deepEqual(sizes, [['images/600x400.png', 600, 400], ['images/600x400-4x.png', 2400, 1600]])
    assert.match(once.say.join('\n'), /600x400-4x\.png has 2400x1600 px, which is 145 dots to an inch on A3[^]*600x400\.pdf is one page of 159x106 mm/)
    // As it is, Chromium would have drawn these dots with 72 to an inch.
    assert.deepEqual(once.lost.map(l => [l.what, l.outcome]), [['the page', 'frozen']])
    assert.ok(picturesOn(once.pdf).length > 0 && picturesOn(once.pdf).every(p => p.dots > 300))
  } finally { await browser.close() }
})

test('all that paper shows in another way is told by its name, and nothing else is', { skip: !program }, async () => {
  const browser = await startBrowser(program!)
  try {
    const { lost, words } = await made(browser, `<p id="haze" style="filter:blur(1px)">Haze</p><i class="sun" style="display:block;width:40px;height:40px;background:#c33;filter:blur(4px)"></i>
      <div class="card" style="box-shadow:0 4px 12px #0006">Card</div><div class="pane" style="backdrop-filter:blur(4px)">Pane</div><b class="glow" style="mix-blend-mode:plus-lighter">Glow</b>
      <a href="next.html">Next</a> <a href="https://there.example/">There</a> <a href="#haze">Up</a>${mark}`)
    assert.deepEqual(new Map(lost.map(l => [l.what, l.outcome])), new Map([['next.html', 'dropped'], ['p#haze', 'frozen'], ['i.sun', 'frozen'], ['div.card', 'frozen'], ['div.pane', 'dropped'], ['b.glow', 'dropped'], ['img.mark', 'approximated']]))
    assert.deepEqual(['Haze', 'Card', 'Pane', 'Glow', 'Next', 'There', 'Up'].filter(word => !words.includes(word)), ['Haze'])
    const plain = await made(browser, `${text}<svg width="90" height="90"><circle cx="45" cy="45" r="40" fill="${INK}"/></svg><div style="height:60px;border-radius:9px;background:linear-gradient(90deg,#c33,#fc6);box-shadow:4px 4px 0 ${INK}"></div>`)
    assert.deepEqual([plain.lost, picturesOn(plain.pdf)], [[], []])
  } finally { await browser.close() }
})

test('a soft shadow reaches as far on paper as it does on a screen', { skip: !program }, async () => {
  const browser = await startBrowser(program!), BLUR = 24, edges = [100, 80, 300, 200]
  try {
    for (const more of ['', ';opacity:.9']) {
      const { pdf } = await made(browser, `<div style="position:absolute;left:100px;top:80px;width:200px;height:120px;background:#fff;box-shadow:0 0 ${BLUR}px #000a${more}">Card</div>`)
      const beyond = reachesIn(pdf).map(reach => reach.map((n, i) => Math.round(i < 2 ? edges[i]! - n : n - edges[i]!)))
      // The curve of a blur has half its length for its deviation, and nothing is seen beyond three of them: https://www.w3.org/TR/css-backgrounds-3/#shadow-blur.
      assert.ok(beyond.length > 0 && beyond.flat().every(n => n > 0 && n <= 1.5 * BLUR), `${more} ${JSON.stringify(beyond)}`)
    }
  } finally { await browser.close() }
})

test('a sheet for a dark screen is dark on paper too', { skip: !program }, async () => {
  const browser = await startBrowser(program!)
  try {
    const { pdf } = await made(browser, `<style>body{background:#fff;color:#111}@media (prefers-color-scheme: dark){body{background:#102030;color:#f0e0d0}}.own{color-scheme:light dark;color:light-dark(#a00,#0b0)}</style>${text}<p class="own">Own</p>`, { dark: true })
    const colours = new Set([...pdf.body(pdf.under(pdf.page, '/Contents')).matchAll(/([\d.]+) ([\d.]+) ([\d.]+) rg/g)].map(([, ...n]) => n.map(c => Math.round(Number(c) * 255).toString(16).padStart(2, '0')).join('')))
    assert.deepEqual(['102030', 'f0e0d0', '00bb00', '111111', 'aa0000'].filter(c => colours.has(c)), ['102030', 'f0e0d0', '00bb00'], [...colours].join(' '))
  } finally { await browser.close() }
})

test('a sheet gets more ground around it to cut off where its own goes that far, and hears why where it does not', { skip: !program }, async () => {
  const browser = await startBrowser(program!), ground = '<style>body{margin:0;padding:20px;background:#c33}</style>', inside = mark.replace('top:300px', 'top:150px')
  try {
    const { box, marks: [place], lost, words } = await made(browser, ground + text + inside, { bleed: 3 })
    assert.deepEqual([box('/MediaBox'), box('/TrimBox')], [[0, 0, 468, 318], [9, 9, 459, 309]])
    assert.deepEqual([place?.x, place?.y, place?.width, place?.height].map(n => Math.round(n ?? 0)), [62, 162, 200, 200])
    assert.ok(words.includes('Slow bread') && !lost.some(l => l.outcome === 'dropped'))
    const edged = await made(browser, ground + text + mark, { bleed: 3 })
    assert.deepEqual([edged.box('/MediaBox'), edged.box('/TrimBox')], [[0, 0, 450, 300], []])
    assert.deepEqual(edged.lost.flatMap(l => (l.outcome === 'dropped' ? [l.what] : [])), ['3 mm to cut off'])
  } finally { await browser.close() }
})

test('a release has only sheets of a fixed size for paper', { skip: !program }, async t => {
  const { hello, told, draft } = await start(t)
  await hello()
  const sheet = await draft(text), { page, frames } = await told({ ask: 'draw', draft: sheet, frames: ['390', '600x400'], brief: '' })
  const { files, lost } = await told({ ask: 'carry', draft: sheet, page, pictures: frames.map(({ frame, picture }) => ({ frame, picture })), name: 'slow-bread', version: '1.0.0', story: [] })
  assert.deepEqual(files.map(f => f.name).filter(name => /\/(images|print)\//.test(name)), ['images/600x400-4x.png', 'images/600x400.png', 'print/600x400.pdf'].map(name => `slow-bread/${name}`))
  assert.equal(lost.filter(l => l.in === 'print/').length, 1)
})

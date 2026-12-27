// What leaves for paper, held against the page that it was made from: where
// its pictures lie, what its words are, and what is told of it.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { meaningsIn } from '../../src/carry/emoji.ts'
import { isDictionary, type Pdf, readPdf, type Value } from '../../src/carry/pdf.ts'
import { picturesOn } from '../../src/carry/pictured.ts'
import { print, type Wish } from '../../src/carry/print.ts'
import { compose } from '../../src/compose.ts'
import { type Browser, BrowserGone, startBrowser } from '../../src/eyes/browser.ts'
import type { Region } from '../../src/eyes/look.ts'
import { type Pixels, readPng } from '../../src/eyes/png.ts'
import type { Draft } from '../../src/protocol.ts'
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
  const { under } = pdf, read = (stream: Value | undefined, resources: Value | undefined): string => {
    let table = meaningsIn(''), words = ''
    for (const [, font, letters, group = ''] of pdf.body(stream).matchAll(/(\/\S+) [\d.]+ Tf|<(\w+)> Tj|(\/\S+) Do/g)) {
      const drawn = under(resources, '/XObject', group)
      if (font) table = meaningsIn(pdf.body(under(resources, '/Font', font, '/ToUnicode')))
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

/** Where a picture is not white, and how much of each colour is missing there. */
function inkIn({ width, height, channels, data }: Pixels): Region & { readonly ink: readonly number[] } {
  const found = { left: width, top: height, right: 0, low: 0 }, ink = [0, 0, 0]
  for (let i = 0; i < width * height; i++) {
    const missing = ink.map((_, c) => 255 - data[i * channels + c]!), x = i % width, y = Math.floor(i / width)
    if (missing.every(n => n === 0)) continue
    for (const [c, n] of missing.entries()) ink[c]! += n
    Object.assign(found, { left: Math.min(found.left, x), top: Math.min(found.top, y), right: Math.max(found.right, x + 1), low: Math.max(found.low, y + 1) })
  }
  return { x: found.left, y: found.top, width: found.right - found.left, height: found.low - found.top, ink }
}
/** The first picture of a PDF that has something to be seen through, on white. */
function onWhite(pdf: Pdf): Pixels {
  const CHANNELS = 3, picture = Array.from({ length: pdf.next }, (_, object) => ({ object })).find(one => pdf.under(one, '/Subtype') === '/Image' && pdf.under(one, '/SMask') !== undefined), [width = 0, height = 0] = ['/Width', '/Height'].map(name => Number(pdf.follow(pdf.under(picture, name))))
  const [colours, seen] = [picture, pdf.under(picture, '/SMask')].map(one => Buffer.from(pdf.body(one), 'latin1'))
  return { width, height, channels: CHANNELS, data: Buffer.from(Array.from({ length: width * height * CHANNELS }, (_, i) => 255 - Math.round(((255 - colours![i]!) * seen![Math.floor(i / CHANNELS)]!) / 255))) }
}
/** Whether both have their edges in the same places, but for so many px. */
const near = (a: Region | undefined, b: Region, most: number) => a !== undefined && [a.x - b.x, a.y - b.y, a.x + a.width - b.x - b.width, a.y + a.height - b.y - b.height].every(n => Math.abs(n) <= most)

const leaving = (html: string) => compose({ html, lang: 'en', css: '', parts: [], assets: new Map() }).leaving('')
async function made(browser: Browser, html: string, { dark = false, ...wish }: Wish & { readonly dark?: boolean } = {}) {
  const parts = await Array.fromAsync(print(browser, leaving(html), { ...FRAME, dark }, wish)), lost = parts.flatMap(p => p.lost), say = parts.flatMap(p => p.say)
  const held = new Map(parts.flatMap(p => p.files).map(f => [f.name, f.data])), pdf = readPdf(held.get(`print/600x400${dark ? '-dark' : ''}.pdf`)!)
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

const LOAF = `url(${bitmap(40)})`
/** Each of them puts one picture of 100 px behind the page, and nothing else is on it. */
const GROUNDS: readonly (readonly [what: string, css: string])[] = [
  ['a root with a margin', `html{margin:30px 0 0 50px;background:${LOAF} 20px 10px/100px no-repeat}`],
  ['a root that is shorter than its sheet', `html{height:250px;background:${LOAF} 100% 100%/100px no-repeat}`],
  ['a root that measures it inside of its padding', `html{padding:24px;background:${LOAF} 10px 10px/100px no-repeat content-box}`],
  ['a page that is written from the top down', `body{writing-mode:vertical-rl;background:${LOAF} 10px 10px/100px no-repeat}`],
  ['a ground that is held to the window', `html{height:250px}body{background:${LOAF} 100% 100%/100px no-repeat fixed}`],
  ['a body that keeps its ground to itself', `body{container-type:size;margin:40px;height:200px;background:${LOAF} 100% 100%/100px no-repeat}`],
]

test('what lies behind a page lies on paper where the drawing has it', { skip: !program }, async () => {
  const browser = await startBrowser(program!), amiss: string[] = [], room = '<div style="width:200px;height:30px"></div>'
  try {
    for (const [what, css] of GROUNDS) {
      const { held, marks, lost } = await made(browser, `<style>${css}</style>${room}`), seen = inkIn(readPng(held.get('images/600x400.png')!))
      // Its own px are few, and that is all there is to tell.
      if (seen.width !== 100 || marks.length !== 1 || !near(marks[0], seen, 0.5) || lost.map(l => l.what).join() !== 'the page') amiss.push(`${what}: ${JSON.stringify([seen, marks, lost.map(l => l.what)])}`)
    }
    // What has no size of its own begins again after whole px, and a page can end between two of them.
    const { pdf, held } = await made(browser, '<style>html{height:250.4px;background:linear-gradient(#000,#fff)}</style>'), { width, channels, data } = readPng(held.get('images/600x400.png')!)
    const again = Array.from({ length: FRAME.height }, (_, y) => data[y * width * channels]!).findIndex((light, y, all) => light < (all[y - 1] ?? 0) - 100), [tile] = picturesOn(pdf)
    if (!tile || Math.abs((tile.down / tile.dots) * 96 - again) > 0.2) amiss.push(`a gradient begins again at ${again}, and on paper after ${tile && (tile.down / tile.dots) * 96}`)
    // 2em are 80 px for a body with such letters. Neither the box that this is moved to nor the picture of it has them, and a gradient that stays one has its edge somewhere else in Chrome.
    const edged = await made(browser, `<style>body{margin:0;height:400px;font-size:40px;background:linear-gradient(#fff 2em,${INK} 2em)}</style>`), { down = 1, across = 1 } = picturesOn(edged.pdf)[0] ?? {}
    const picture = Array.from({ length: edged.pdf.next }, (_, object) => ({ object })).find(one => edged.pdf.under(one, '/Subtype') === '/Image'), bytes = Buffer.from(picture ? edged.pdf.body(picture) : '', 'latin1')
    const edge = (Array.from({ length: down }, (_, y) => bytes[y * across * 3] ?? 255).findIndex(light => light < 128) / down) * FRAME.height, seen = inkIn(readPng(edged.held.get('images/600x400.png')!))
    if (seen.y !== 80 || Math.abs(edge - seen.y) > 0.5) amiss.push(`an edge at ${seen.y} is at ${edge} on paper`)
    // All of a poster would be 16 million px, and each column of them is the same.
    if (across !== 1) amiss.push(`what changes only downwards is a picture of ${across} columns`)
    // Firefox shows no more than the first dots of a row that is drawn out downwards and repeated.
    const [part] = picturesOn((await made(browser, '<style>body{margin:0;height:400px;background:linear-gradient(90deg,#000,#fff) 0 0/150px 100%}</style>')).pdf)
    if (!part || part.down === 1) amiss.push(`what begins again across the page is a picture of ${part?.down} rows`)
    // Whatever is drawn beside it says no more of its colours than this.
    if (edged.pdf.under(picture, '/ColorSpace') !== '/DeviceRGB') amiss.push('a picture of a ground has colours of its own')
    // The border of a root would be under such a ground, so that one stays, and it is told.
    const { lost } = await made(browser, `<style>html{border:9px solid ${INK};background:${LOAF} 10px 10px/100px no-repeat}</style>`)
    if (lost.map(l => l.what).join() !== 'html,the page') amiss.push(`a root with a border tells of ${JSON.stringify(lost)}`)
  } finally { await browser.close() }
  assert.deepEqual(amiss, [])
})

test('a soft shadow inside a box is as dark on paper and in the large picture as it is on a screen', { skip: !program }, async () => {
  const browser = await startBrowser(program!), box = { x: 104, y: 84, width: 200, height: 120 }, LARGE = 4
  try {
    // Skia has a frame of 128 dots at most cast it, which is 32 px in the large picture.
    for (const blur of [20, 40, 200]) {
      const { pdf, held, lost } = await made(browser, `<div style="position:absolute;left:100px;top:80px;width:200px;height:120px;border:4px solid #c33;border-radius:12px;background:#fff;box-shadow:inset 0 0 ${blur}px #000"></div>`)
      const { width, channels, data } = readPng(held.get('images/600x400.png')!), large = readPng(held.get(`images/600x400-${LARGE}x.png`)!), [shadow, ...more] = picturesOn(pdf), dark = onWhite(pdf)
      assert.ok(near(shadow?.at, box, 0.5) && !more.length, JSON.stringify([shadow, more]))
      // From the middle of its left edge inwards.
      const far = [0, 4, 9, 18, 30].map(x => {
        const seen = data[((box.y + box.height / 2) * width + box.x + x) * channels]!, there = dark.data[(Math.floor(dark.height / 2) * dark.width + Math.floor(((x + 0.5) / box.width) * dark.width)) * dark.channels]!
        return [x, seen, there, large.data[((box.y + box.height / 2) * LARGE * large.width + (box.x + x + 0.5) * LARGE) * large.channels]!] as const
      })
      assert.ok(far[0]![1] < 155 && far.every(([, seen, ...others]) => others.every(there => Math.abs(seen - there) <= 6)), JSON.stringify([blur, far]))
      assert.deepEqual(lost.map(l => [l.what, l.outcome]), [['div', 'frozen']])
    }
  } finally { await browser.close() }
})

test('what fades, and what is cut out by letters or by more than one mask, is written so that every viewer shows the same', { skip: !program }, async () => {
  const browser = await startBrowser(program!), RIM = 6, ROUND = 20, box = { x: 100, y: 200, width: 160, height: 100 }
  const ringOf = (way: string) => `<i id="ring" style="position:absolute;left:${box.x}px;top:${box.y}px;box-sizing:border-box;width:${box.width}px;height:${box.height}px;border-radius:${ROUND}px;background:${INK} border-box;${way}"></i>`
  // A border that a gradient can have, as it is written today and as older pages write it.
  const RINGS = [`padding:${RIM}px;mask:linear-gradient(#000 0 0) content-box exclude,linear-gradient(#000 0 0)`, `border:${RIM}px solid #0000;-webkit-mask:linear-gradient(#fff 0 0) padding-box,linear-gradient(#fff 0 0);-webkit-mask-composite:xor`]
  try {
    for (const way of RINGS) {
      const { pdf, words, lost } = await made(browser, `<style>body{margin:0;background:radial-gradient(#fc68,#fc60 70%),linear-gradient(#3691,#3690),#fff}</style><h1 style="background:linear-gradient(90deg,#c33,#36c);background-clip:text;color:#0000">Slow bread</h1>${ringOf(way)}`), all = picturesOn(pdf)
      // As it comes from Chromium, the words are there once more under a mask that is turned round, and each light is a program.
      assert.equal(words.split('Slow bread').length, 2, words)
      assert.deepEqual(all.filter(p => p.as === 'program'), [])
      const cut = all.find(p => p.as === 'mask'), seen = Buffer.from(pdf.body(pdf.under(cut?.picture, '/SMask')), 'latin1'), at = (x: number, y: number) => seen[Math.floor((y / box.height) * cut!.down) * cut!.across + Math.floor((x / box.width) * cut!.across)]
      assert.ok(cut && near(cut.at, box, 0.5), JSON.stringify(all))
      // Along the middle row: its rim, and nothing inside of that. Its corners are round inside, and outside the box itself makes them so.
      assert.deepEqual([0.5, RIM - 0.5, RIM + 0.5, box.width / 2, box.width - 0.5].map(x => at(x, box.height / 2)), [255, 255, 0, 0, 255], way)
      assert.deepEqual([0.5, RIM + 2, ROUND - RIM].map(n => at(n, n)), [255, 255, 0], way)
      assert.ok(lost.some(l => l.what === 'i#ring' && l.outcome === 'frozen'), JSON.stringify(lost))
    }
  } finally { await browser.close() }
})

test('an emoji lies on paper where the drawing has it, as fine as its font has it, and is a word there', { skip: !program }, async t => {
  const browser = await startBrowser(program!), amiss: string[] = []
  try {
    // One sign, two that are a flag, one with its colour, and several that are joined.
    for (const emoji of ['🦊', '🇰🇷', '👍🏽', '👩🏽‍🚀']) {
      const { held, pdf, words } = await made(browser, `<style>body{margin:0}</style><p style="margin:50px;font:60px/1 sans-serif">${emoji}</p>`), drawn = inkIn(readPng(held.get('images/600x400.png')!))
      if (drawn.ink.every(n => n === drawn.ink[0])) return t.skip('no font on this machine has emoji in colour')
      const [letter, ...more] = picturesOn(pdf).filter(p => p.as === 'letter')
      assert.ok(letter && !more.length, `${emoji} is drawn ${more.length + (letter ? 1 : 0)} times`)
      const there = inkIn(onWhite(pdf)), px = letter.at.width / letter.across, lies = { x: letter.at.x + there.x * px, y: letter.at.y + there.y * px, width: there.width * px, height: there.height * px }
      // As much of each colour says that it is the same one. Chromium takes pictures of 64 px, which are 102 dots here.
      const shares = there.ink.map((n, c) => (n * px * px) / drawn.ink[c]!)
      if (!near(lies, drawn, 2) || letter.dots < 150 || shares.some(share => Math.abs(share - 1) > 0.05)) amiss.push(`${emoji} ${JSON.stringify([drawn, lies, letter.dots, shares])}`)
      if (emoji === '🦊' && !words.includes(emoji)) amiss.push(`the words are "${words}"`)
    }
  } finally { await browser.close() }
  assert.deepEqual(amiss, [])
})

test('the pictures of a sheet leave when the browser cannot print it, or ends over that', { skip: !program }, async () => {
  const browser = await startBrowser(program!), pictures = ['images/600x400.png', 'images/600x400-4x.png'], came: string[] = []
  const failing = (problem: Error): Browser => ({ ...browser, open: async () => { const page = await browser.open(); return { ...page, call: (method, params) => (method === 'Page.printToPDF' ? Promise.reject(problem) : page.call(method, params)) } } })
  try {
    const parts = await Array.fromAsync(print(failing(new Error('Printing failed')), leaving(text), FRAME))
    assert.deepEqual([parts.flatMap(p => p.files.map(f => f.name)), parts.flatMap(p => p.say).length], [pictures, 1])
    assert.deepEqual(parts.flatMap(p => p.lost.map(l => [l.in, l.what, l.outcome])), [['print/600x400.pdf', 'the sheet', 'dropped']])
    await assert.rejects(async () => { for await (const { files } of print(failing(new BrowserGone('it took too much')), leaving(text), FRAME)) came.push(...files.map(f => f.name)) }, BrowserGone)
    assert.deepEqual(came, pictures)
  } finally { await browser.close() }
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
    const { lost, words } = await made(browser, `<p id="haze" style="filter:blur(1px)">Haze</p><i class="sun" style="display:block;width:40px;height:40px;background:#c33;filter:blur(4px)"></i><i class="mist" style="display:block;width:40px;height:40px;background:#c33;filter:blur(150px)"></i>
      <div class="turned" style="width:90px;height:40px;transform:perspective(200px) rotateY(30deg);background:linear-gradient(90deg,#c33,#36c)"></div><div class="wide" style="width:560px;height:9px;transform:perspective(900px) rotateX(20deg);background:#c33"></div>
      <div class="card" style="box-shadow:0 4px 12px #0006">Card</div><div class="far" style="box-shadow:0 0 90px #0006">Far</div><div class="pane" style="backdrop-filter:blur(4px)">Pane</div><b class="glow" style="mix-blend-mode:plus-lighter">Glow</b>
      <a href="next.html">Next</a> <a href="https://there.example/">There</a> <a href="#haze">Up</a>${mark}`)
    assert.deepEqual(new Map(lost.map(l => [l.what, l.outcome])), new Map([['next.html', 'dropped'], ['p#haze', 'frozen'], ['i.sun, i.mist', 'frozen'], ['i.mist', 'approximated'], ['div.turned', 'approximated'], ['div.wide', 'approximated'], ['div.card, div.far', 'frozen'], ['div.pane', 'dropped'], ['b.glow', 'dropped'], ['div.far', 'approximated'], ['img.mark', 'approximated']]))
    // Skia blurs a shadow over 256 dots at most, and a thing itself over 532, which are 170 px on paper.
    // And a layer in perspective it does not draw as large as the picture, but it prints it as it prints the rest.
    assert.deepEqual(['div.far', 'i.mist', 'div.wide'].map(what => lost.flatMap(l => (l.what === what ? [l.in] : []))), [['images/600x400-4x.png', 'print/600x400.pdf'], ['images/600x400-4x.png'], ['images/600x400-4x.png']])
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

test('a release has only sheets of a fixed size for paper, as large as was asked for, and hears what cannot be printed', { skip: !program }, async t => {
  const { hello, ask, told, draft, kept } = await start(t)
  await hello()
  const page: Draft = await draft(text), bare: Draft = { ...page, sheet: await kept.put(''), foundation: await told({ ask: 'read', text: 'foundation bread\ncolour\n  paper = #fff\n  ink = #111' }), order: ['paper', 'ink'] }
  const drawn = async (one: Draft, ...frames: string[]) => {
    const made = await told({ ask: 'draw', draft: one, frames, brief: '' }), pictures = made.frames.map(({ frame, picture }) => ({ frame, picture }))
    return (print?: { size?: string; bleed?: string }) => ask({ ask: 'carry', draft: one, page: made.page, pictures, name: 'slow-bread', version: '1.0.0', story: [], ...(print ? { print } : {}) })
  }
  const both = await drawn(page, '390', '600x400'), wide = await drawn(page, '390'), none = await drawn(bare, '600x400')
  const answered = async (asked: ReturnType<typeof both>) => { const answer = await asked; return 'no' in answer ? answer.no.why : answer.ok.files.flatMap(f => /\/((?:images|print)\/.*)/.exec(f.name)?.[1] ?? []) }
  assert.deepEqual(await answered(both()), ['images/600x400-4x.png', 'images/600x400.png', 'print/600x400.pdf'])
  assert.deepEqual(await answered(both({ size: 'A6@200', bleed: '3mm' })), ['images/600x400-2x.png', 'images/600x400.png', 'print/600x400.pdf'])
  // Neither a page that goes on below its screen nor what a foundation decides is a sheet of paper.
  assert.deepEqual([await answered(wide()), await answered(none())], [[], []])
  assert.deepEqual([await answered(wide({ size: 'A3' })), await answered(none({ size: 'A3' })), await answered(both({ size: 'B2' })), await answered(both({ bleed: '3' }))], Array(4).fill('unreadable'))
})

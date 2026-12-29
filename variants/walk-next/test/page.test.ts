import assert from 'node:assert/strict'
import { test } from 'node:test'
import { setTimeout as pause } from 'node:timers/promises'
import { fold } from '../src/board.ts'
import { facesIn } from '../src/carry/fonts.ts'
import { compose } from '../src/compose.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { allOf, draw, TALLEST } from '../src/eyes/look.ts'
import { readPage } from '../src/eyes/page.ts'
import { patches, tally } from '../src/eyes/palette.ts'
import type { Pixels } from '../src/eyes/png.ts'
import { LOST, MARK, MEANT } from '../src/expand.ts'
import { ground } from '../src/ground.ts'
import { toNumber } from '../src/share.ts'
import { openHand } from '../src/studio.ts'
import { decided } from './decided.ts'
import { letterless } from './letterless.ts'
import { browser, drawing, start } from './program.ts'

test('a page whose names hide those of its document is read like any other', { ...drawing, timeout: 300_000 }, async t => {
  const { hello, told, draft } = await start(t)
  await hello()
  const page = (body: string, walker: string, children: string, id: string, style: string) =>
    `<h1>느린빵</h1><img name="${walker}" alt="빵" width="40" height="40"><form name="${body}" style="padding:20px"><input name="${children}"><input name="${id}"><input name="${style}"><button>예약하기</button></form>`
  const [hiding, plain] = await Promise.all([page('body', 'createTreeWalker', 'children', 'id', 'style'), page('a', 'b', 'c', 'd', 'e')].map(async html => told({ ask: 'draw', draft: await draft(html), frames: ['390'], brief: '' })))
  assert.deepEqual(hiding!.bounds, plain!.bounds)
  assert.equal(hiding!.frames[0]!.picture, plain!.frames[0]!.picture)
})

test('every font that a page writes with is asked for, also where no text stands', { ...drawing, timeout: 300_000 }, async t => {
  const eyes = await startBrowser(browser!)
  t.after(() => eyes.close())
  const FONTS = ['First', 'Line', 'Point', 'Hint', 'Typed', 'Count', 'Choice']
  const page = await draw(eyes, `<!doctype html><style data-from="fonts"></style><style>
    p::first-letter{font-family:First} p::first-line{font-family:Line} li::marker{font-family:Point} input::placeholder{font-family:Hint}
    input{font-family:Typed} b::before{content:"제" counter(n);font-family:Count} select{font-family:Choice}</style>
    <p>느린빵</p><ol><li>목</li></ol><ol style="list-style:hangul"><li></li></ol>
    <input placeholder="이름"><input value="윤"><b></b><select><option>금</option></select>`)
  const used = await page.wants({ width: 390, height: 844, fixed: false, dark: false })
  await page.close()
  const asked = new Set(used.flatMap(u => u.stack))
  assert.deepEqual(FONTS.filter(f => !asked.has(f)), [])
  assert.ok(used.some(u => u.stack.includes('Point') && u.letters.includes('가')))
})

test('a page that is too long for twice its size is shown as large as a picture can be', { ...drawing, timeout: 300_000 }, async t => {
  const { hello, told, draft } = await start(t)
  await hello()
  // The second one is longer than a picture can be at all.
  for (const long of [12_000, 20_000]) {
    const look = { ask: 'look', draft: await draft(`<style>body,p{margin:0}</style><p style="height:${long}px"><b>느린빵</b></p>`), frame: '390', scale: 2 } as const
    const { say } = await told(look)
    assert.match(say[0]!, new RegExp(`^the whole page at 390, 390x${long}px, `))
    // It says how to get twice the size, and what is small enough has it.
    assert.match(say.slice(1).join(), /\bat\b/)
    assert.deepEqual((await told({ ...look, at: 'e2' })).say.map(line => /200%/.test(line)), [true])
  }
})

test('an element is named by a selector as well as by its mark, and the answer has the marks of all that it finds', { ...drawing, timeout: 300_000 }, async t => {
  const { hello, ask, told, draft } = await start(t)
  await hello()
  const page = '<style>.far { display: none } .day { display: block }</style><b class="far">Rye</b><b class="day">Oats</b><svg width="50" height="50"><path d="M0 0h50v50z"/></svg><b class="day">Wheat</b>'
  const look = { ask: 'look', draft: await draft(page), frame: '390', scale: 1 } as const, marksIn = (say: readonly string[]) => [...new Set(say.join(' ').match(/\be\d+\b/g))]
  assert.deepEqual(marksIn((await told({ ...look, at: '.day' })).say), ['e2', 'e4'])
  // The shape of a drawing has no mark of its own.
  assert.deepEqual(marksIn((await told({ ...look, at: 'path' })).say), ['e3'])
  assert.ok(marksIn((await told({ ...look, at: 'svg + .day', stress: 'large' })).say).includes('e4'))
  const refused: (string | false)[] = []
  for (const at of ['.far', '.none', '..']) { const none = await ask({ ...look, at }); refused.push('no' in none && none.no.why) }
  assert.deepEqual(refused, ['no_place', 'no_place', 'no_place'])
})

const PHONE = { width: 390, height: 844, fixed: false, dark: false }, DESK = { ...PHONE, width: 1440, height: 900 }
const LOAF = '#b5532a'

test('what nobody changed is painted the same to the last point', { ...drawing, timeout: 300_000 }, async t => {
  const eyes = await startBrowser(browser!)
  t.after(() => eyes.close())
  // The steps of a gradient and the edges of large letters are the first to come out otherwise.
  const html = `<!doctype html><style>body{margin:0;background:#12151f;color:#ff8a4c;font:800 200px sans-serif}
    i{display:block;width:480px;height:480px;border-radius:50%;background:radial-gradient(circle at 35% 35%,#ffd9a0,#ff8a4c 60%,#b93a1d)}</style><p>Night swim</p><i></i>`
  const painted = async () => { const page = await draw(eyes, html); try { await page.see(DESK); return Buffer.from((await page.pixels()).data) } finally { await page.close() } }
  const first = await painted()
  assert.ok(first.equals(await painted()))
})

test('a font that the foundation leaves as large as it is by itself is not levelled, and every other one is', { ...drawing, timeout: 120_000 }, async t => {
  const eyes = await startBrowser(browser!), level = { hangul: 0.9, capital: 0.7, middle: 0.38 }
  t.after(() => eyes.close())
  const hand = openHand(eyes, { wear: async ({ stack: [family = ''] }) => ({ cuts: [{ family, weight: '400', italic: false, stretch: undefined, level, data: letterless() }], unfetched: [], lacking: [], unheld: [] }) })
  const foundation = decided('foundation sign\ntype\n  title.face = own("Inter", sans-serif)\n  text.face = "Gowun Batang", serif')
  const { page } = await hand.make({ html: '<style>h1 { font-family: var(--title-face) }</style><h1>느린빵</h1><p>목요일</p>', lang: 'ko', foundation, parts: [], assets: new Map(), frames: [PHONE] })
  assert.deepEqual(new Map(facesIn(page).map(f => [f.family, f.isLevelled])), new Map([['Inter', false], ['Gowun Batang', true]]))
})

test('letters keep the shape that their font gives them, and are not moved to the rows of a screen', { ...drawing, timeout: 120_000 }, async t => {
  const eyes = await startBrowser(browser!), SIZES = Array.from({ length: 14 }, (_, i) => 30 + i * 0.7), LINE = 60, PAPER = 250
  t.after(() => eyes.close())
  const page = await draw(eyes, `<!doctype html><style>body{margin:0;background:#fff;color:#000} b{display:block;font:700 1px/${LINE}px sans-serif}</style>${SIZES.map(size => `<b style="font-size:${size}px">I</b>`).join('')}`)
  await page.see(PHONE)
  const { data, channels, width } = await page.pixels()
  await page.close()
  // The first row that each letter reaches. Its top ends within that row for most of the sizes, and the row is only partly dark then.
  const darkest = (y: number) => Array.from({ length: width }, (_, x) => data[(y * width + x) * channels]!).reduce((a, b) => Math.min(a, b))
  const tops = SIZES.map((_, i) => Array.from({ length: LINE }, (_, row) => darkest(i * LINE + row)).find(light => light < PAPER) ?? PAPER)
  assert.ok(tops.some(light => light > 60 && light < 200), `the tops of the letters are ${tops.join(', ')}`)
})

test('words are seen however far below the screen they stand', { ...drawing, timeout: 300_000 }, async t => {
  const eyes = await startBrowser(browser!), LINES = 7, TIMES = 8
  t.after(() => eyes.close())
  // Each line is painted by itself, and the last ones are out of sight until a picture is taken. Now and then such a line came out without its letters.
  const html = `<!doctype html><style>@keyframes come{from{opacity:0;translate:0 80px}} body{margin:0;background:#fff} p{margin:0 0 500px;padding:28px;background:${LOAF};color:#fff;animation:come linear both;animation-timeline:view();animation-range:entry 0% entry 100%}</style>${'<p>Rye at seven</p>'.repeat(LINES)}`
  for (let i = 0; i < TIMES; i++) {
    const page = await draw(eyes, html), { lines } = await page.see(PHONE)
    await page.close()
    assert.deepEqual([lines.length, lines.flatMap((l, k) => (l.shown && !l.absent ? [] : [k]))], [LINES, []], `the lines without letters in drawing ${i}`)
  }
})

test('photographs that a page lets come later are in its first picture', { ...drawing, timeout: 180_000 }, async t => {
  const eyes = await startBrowser(browser!), TIMES = 4, PHOTOGRAPHS = 64
  t.after(() => eyes.close())
  const wall = await eyes.open()
  await wall.run((colour: string) => { document.documentElement.style.background = colour }, LOAF)
  const { data } = await wall.call('Page.captureScreenshot', { format: 'png', captureBeyondViewport: true, clip: { x: 0, y: 0, width: 1800, height: 1200, scale: 1 } })
  await wall.close()
  // Chromium lets only those of more than a megabyte come later. By another address each of them is one of its own, and has to be read for itself.
  // Eight rows fill the window. The colours are read from a picture half as large, and half of each width and height is a whole number of points.
  const all = Array.from({ length: PHOTOGRAPHS }, (_, i) => `<img decoding="async" src="data:image/png;number=${i};base64,${String(data)}" alt="">`)
  const html = `<!doctype html><style>body{margin:0;background:#fff;display:grid;grid-template-columns:repeat(8,1fr)} img{display:block;width:100%;height:114px}</style>${all.join('')}`
  for (let i = 0; i < TIMES; i++) {
    const page = await draw(eyes, html), { palette } = await page.see(DESK)
    await page.close()
    assert.deepEqual(palette.map(p => p.hex), [LOAF], `the colours of drawing ${i}`)
  }
})

test('a page is drawn as soon as it is open, also one with nothing on it', { ...drawing, timeout: 240_000 }, async () => {
  // One of six browsers never drew such a first page. Its window waited without end for a piece that the page had passed over.
  const BROWSERS = 12, PAGES = 3, LONGEST = 10_000
  for (let i = 1; i <= BROWSERS; i++) {
    const eyes = await startBrowser(browser!)
    try {
      for (let n = 1; n <= PAGES; n++) {
        const page = await eyes.open()
        assert.equal(await Promise.race([page.call('Page.captureScreenshot').then(() => 'drawn'), pause(LONGEST, 'never drawn', { ref: false })]), 'drawn', `page ${n} of browser ${i}`)
        await page.close()
      }
    } finally { await eyes.close() }
  }
})

test('a page that ends within a point of a smaller picture has no colour there but its own', { ...drawing, timeout: 120_000 }, async t => {
  const eyes = await startBrowser(browser!), EIGHTH = 1 / 8
  t.after(() => eyes.close())
  // Half as large it has 450 rows and a half. Its first screen is as large as the window, and has 48 columns and three quarters by 105 rows and a half.
  const page = await draw(eyes, `<!doctype html><style>body{margin:0;height:901px;background:${LOAF}}</style>`), { whole } = await page.see(PHONE)
  const pictures = [await page.pixels(whole, 1 / 2), await page.pixels(whole, EIGHTH), await page.pixels({ ...whole, height: PHONE.height }, EIGHTH)]
  await page.close()
  // What is mixed in can be a single step of one channel, which a palette takes for the same colour.
  const coloursIn = ({ data, channels }: Pixels) => [...new Set(Array.from({ length: data.length / channels }, (_, i) => `#${Buffer.from(data.subarray(i * channels, i * channels + 3)).toString('hex')}`))]
  assert.deepEqual(pictures.map(coloursIn), [[LOAF], [LOAF], [LOAF]])
})

test('a page that is shown smaller has no light at its sides that the page itself does not have', { ...drawing, timeout: 300_000 }, async t => {
  const eyes = await startBrowser(browser!), LONG = 2555, TALL = 1568
  t.after(() => eyes.close())
  const page = await draw(eyes, `<!doctype html><style>body{margin:0;height:${LONG}px;background:#000}</style>`)
  try {
    const { whole: { width, height } } = await page.see({ width: 1280, height: 800, fixed: false, dark: false })
    // Drawn as high as this it is 785.5 points wide.
    for (const [by, picture] of [['drawn', await page.picture(undefined, TALL / LONG)], ['folded', (await fold(eyes, { picture: await page.picture(), width, height })).picture]] as const) {
      const sheet = await draw(eyes, `<!doctype html><style>body,img{display:block;margin:0}</style><img src="data:image/webp;base64,${picture.toString('base64')}">`)
      try {
        await sheet.see({ width: 1280, height: 800, fixed: false, dark: false })
        const { data, channels } = await sheet.pixels(await sheet.run(() => ({ x: 0, y: 0, width: document.images[0]!.naturalWidth, height: document.images[0]!.naturalHeight })))
        assert.ok(data.every((light, i) => i % channels === 3 || light < 30), `${by}, it has points that are not black`)
      } finally { await sheet.close() }
    }
  } finally { await page.close() }
})

test('a page with a photograph of several megabytes is read like any other', { ...drawing, timeout: 120_000 }, async t => {
  const eyes = await startBrowser(browser!), loaf = { name: 'loaf.jpg', type: 'image/jpeg', data: Buffer.alloc(8_000_000, 1) }
  t.after(() => eyes.close())
  const page = await draw(eyes, compose({ html: '<img src="asset:loaf.jpg" alt="빵" width="40" height="40">', lang: 'ko', css: '', parts: [], assets: new Map([[loaf.name, loaf]]) }).drawn)
  const { worn } = await page.see(PHONE)
  await page.close()
  assert.ok(worn.looks['e1']!.attributes['src']!.length < 100)
})

test('a page that is longer than a picture can be is seen to its end, and so is a drawing on it', { ...drawing, timeout: 300_000 }, async t => {
  const eyes = await startBrowser(browser!), LONG = 20_000, END = 1000, LINE = LONG - END
  t.after(() => eyes.close())
  const page = await draw(eyes, `<!doctype html><style>body{margin:0;background:#fff} svg,i{display:block} svg{margin-left:40px} i{height:${END}px;background:${LOAF}}</style>
    <svg width="100" height="${LINE}"><path d="M20 0V${LINE}" stroke="#ddd" stroke-width="4"/></svg><i></i>`)
  const seen = await page.see(PHONE), all = allOf(seen), shown = patches(tally(await page.pixels(all, TALLEST / all.height)))
  await page.close()
  assert.equal(all.height, LONG)
  assert.ok(Math.abs((shown.find(p => p.hex === LOAF)?.share ?? 0) - END / LONG) < 0.01)
  // The line is so pale that it is looked at from close by, as far as a picture has room. This is its contrast.
  const [pale = 0] = seen.measured.filter(m => m.check === 'figure').map(m => toNumber(m.value))
  assert.ok(Math.abs(pale - 1.36) < 0.1, String(pale))
})

test('a page that begins at its right side is pictured like one that begins at its left', { ...drawing, timeout: 300_000 }, async t => {
  const eyes = await startBrowser(browser!)
  t.after(() => eyes.close())
  // One box is wider than a phone. The other tells how far a picture was moved.
  const WIDE = 600, SLIM = 200, HIGH = 200, END = 2 * DESK.height
  const pictures = async (begins: string) => {
    const page = await draw(eyes, `<!doctype html><html ${begins}><style>body{margin:0} b{position:absolute;right:0;height:${HIGH}px;background:${LOAF}}</style>
      <b style="top:0;width:${WIDE}px"></b><b style="top:${END - HIGH}px;width:${SLIM}px"></b>`), all = new Map<string, string>()
    for (const frame of [PHONE, DESK]) {
      const { width, height } = frame, { palette } = await page.see(frame), covered = palette.find(p => p.hex === LOAF)?.share ?? 0
      assert.ok(Math.abs(covered - HIGH * (Math.min(WIDE, width) + SLIM) / (END * width)) < 0.01, `with "${begins}" the boxes cover ${covered} at ${width}`)
      all.set(`all of it at ${width}`, (await page.picture()).toString('base64'))
      // Chromium takes a picture that is as large as the screen in another way than all others.
      all.set(`the second screen at ${width}`, (await page.picture({ x: 0, y: height, width, height })).toString('base64'))
    }
    await page.close()
    return all
  }
  const usual = await pictures('')
  for (const begins of ['dir="rtl"', 'style="writing-mode:vertical-rl"']) {
    const other = await pictures(begins)
    assert.deepEqual([...usual].filter(([name, picture]) => other.get(name) !== picture).map(([name]) => name), [], begins)
  }
})

test('an element is pictured as far as somebody can scroll to it', { ...drawing, timeout: 300_000 }, async t => {
  const eyes = await startBrowser(browser!)
  t.after(() => eyes.close())
  const look = async (begins: string, left: number, width: number) => {
    const page = await draw(eyes, `<!doctype html><html ${begins}><style>body{margin:0} b{position:absolute;top:300px;left:${left}px;width:${width}px;height:100px;background:${LOAF}}</style><b></b>`)
    await page.see(PHONE)
    const region = await page.find('b'), picture = region?.width && await page.picture(region)
    await page.close()
    return { width: region?.width, picture: picture && picture.toString('base64') }
  }
  assert.deepEqual(await look('', -40, 140), await look('', 0, 100))
  assert.equal((await look('', -200, 140)).width, 0)
  // A page that begins at its right side goes on to the left of the screen.
  assert.deepEqual(await look('dir="rtl"', -40, 140), await look('', 0, 140))
})

/** A page on the ground that every draft stands on. */
const onTheGround = async (html: string) => {
  const eyes = await startBrowser(browser!)
  try {
    const page = await eyes.open(), { frameTree } = await page.call('Page.getFrameTree') as { frameTree: { frame: { id: string } } }
    await page.call('Page.setDocumentContent', { frameId: frameTree.frame.id, html: `<!doctype html><html lang="ko"><style>${ground(new Map())}</style>${html}` })
    return await page.run(readPage, MARK, LOST, MEANT)
  } finally { await eyes.close() }
}

test('the ground cuts a word that would run out of its box, and none to make a box narrower', { ...drawing, timeout: 120_000 }, async () => {
  const { lines } = await onTheGround('<p style="width:min-content">땅콩 알레르기</p><p style="width:60px">incomprehensibilities</p>'), [nuts, allergy, ...long] = lines
  assert.deepEqual([nuts?.text.trim(), allergy?.text.trim()], ['땅콩', '알레르기'])
  assert.equal(long.map(line => line.text.trim()).join(''), 'incomprehensibilities')
  assert.ok(long.every(line => line.w <= 60))
})

test('short words stay whole beside a long text', { ...drawing, timeout: 120_000 }, async () => {
  const beside = (short: string) => `<div style="display:flex;justify-content:space-between;gap:12px;width:338px"><p>아침에 반죽한 통밀 발효빵이 나오는 시간은 요일마다 조금씩 달라요</p>${short}</div>`
  const { lines } = await onTheGround(`${beside('<time>17:50</time>')}${beside('<b>12,000원</b>')}${beside('<button style="padding:14px">예약하기</button>')}`), texts = lines.map(l => l.text.trim())
  assert.deepEqual(['17:50', '12,000원', '예약하기'].filter(word => !texts.includes(word)), [])
})

test('what a long address holds open is told, and only with what lets the page fit', { ...drawing, timeout: 120_000 }, async () => {
  const orders = (style: string) => onTheGround(`<main style="display:grid;width:320px"><section ${MARK}="e1" style="${style}"><div style="display:grid;grid-template-columns:1fr auto">
    <p ${MARK}="e2" style="${style}">example.org/${'a'.repeat(2000)}</p><p ${MARK}="e3">열림</p></div></section></main>`)
  const told = await orders('color:red')
  assert.deepEqual(told.tooWide, ['e2'])
  assert.deepEqual(told.heldOpen, ['e1', 'e2'])
  const eased = await orders('min-width:0'), open = eased.lines.find(l => l.text === '열림')!
  assert.equal(eased.spill, 0)
  assert.ok(open.x + open.w <= 320)
  assert.deepEqual((await orders('white-space:nowrap')).heldOpen, [])
})

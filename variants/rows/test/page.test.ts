// What is read of a page as a browser draws it.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import { readPage } from '../src/eyes/page.ts'
import { findBrowser } from '../src/find-browser.ts'
import { ground } from '../src/ground.ts'

const program = await findBrowser(undefined)

test('words in a box that is turned about an axis or stretched in depth are read like others', { skip: program ? false : 'there is no Chromium on this machine', timeout: 120_000 }, async t => {
  const boxes = { 'transform:none': '곧은 글', 'rotate:y 20deg': '옆으로 돌린 글', 'rotate:1 1 0 45deg': '비스듬히 돌린 글', 'rotate:-4deg': '기운 글', 'scale:1 1 2': '깊이로 늘인 글' }
  const browser = await startBrowser(program!)
  t.after(() => browser.close())
  const page = await browser.open(), { frameTree } = await page.call('Page.getFrameTree') as { frameTree: { frame: { id: string } } }
  await page.call('Page.setDocumentContent', { frameId: frameTree.frame.id, html: `<!doctype html>${Object.entries(boxes).map(([style, text]) => `<p style="${style}">${text}</p>`).join('')}` })
  const { lines } = await page.run(readPage)
  assert.deepEqual(lines.map(line => line.text), Object.values(boxes))
})

test('every font that a page writes with is asked for, also where no text stands', { skip: program ? false : 'there is no Chromium on this machine', timeout: 300_000 }, async t => {
  const eyes = await startBrowser(program!)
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

test('short words stay whole beside a long text, and what a long word holds open is told together with where', { skip: program ? false : 'there is no Chromium on this machine', timeout: 120_000 }, async t => {
  const browser = await startBrowser(program!)
  t.after(() => browser.close())
  const page = await browser.open()
  const { frameTree } = await page.call('Page.getFrameTree') as { frameTree: { frame: { id: string } } }
  const read = async (body: string) => {
    await page.call('Page.setDocumentContent', { frameId: frameTree.frame.id, html: `<!doctype html><html lang="ko"><style>${ground(new Map())}</style>${body}` })
    return await page.run(readPage)
  }
  const beside = (short: string) => `<div style="display:flex;justify-content:space-between;gap:12px;width:338px"><p>아침에 반죽한 통밀 발효빵이 나오는 시간은 요일마다 조금씩 달라요</p>${short}</div>`
  const { lines } = await read(`${beside('<time>17:50</time>')}${beside('<b>12,000원</b>')}${beside('<button style="padding:14px">예약하기</button>')}
    <p style="width:min-content">땅콩 알레르기</p><p style="width:60px" data-n="e9">incomprehensibilities</p>`)
  const texts = lines.map(line => line.text.trim()), long = lines.filter(line => line.at === 'e9')
  assert.deepEqual(['17:50', '12,000원', '예약하기', '땅콩', '알레르기'].filter(word => !texts.includes(word)), [])
  assert.equal(long.map(line => line.text.trim()).join(''), 'incomprehensibilities')
  assert.ok(long.every(line => line.w <= 60))

  const orders = (style: string) => read(`<main style="display:grid;width:320px"><section data-n="e1" style="${style}"><div style="display:grid;grid-template-columns:1fr auto">
    <p data-n="e2" style="${style}">example.org/${'a'.repeat(2000)}</p><p data-n="e3">열림</p></div></section></main>`)
  const told = await orders('color:red')
  assert.ok(told.spill > 0)
  assert.deepEqual(told.heldOpen, ['e1', 'e2'])
  // It was tried on this very page, and nothing of that is left.
  assert.deepEqual(await page.run(() => [...document.querySelectorAll('[data-n]')].map(e => e.getAttribute('style'))), ['color:red', 'color:red', null])
  const eased = await orders('min-width:0'), open = eased.lines.find(line => line.text === '열림')!
  assert.equal(eased.spill, 0)
  assert.ok(open.x + open.w <= 320)
  assert.deepEqual((await orders('white-space:nowrap')).heldOpen, [])
})

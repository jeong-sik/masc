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

test('the ground preserves words in text-sized boxes and lets narrow grids shrink', { skip: program ? false : 'there is no Chromium on this machine', timeout: 120_000 }, async t => {
  const browser = await startBrowser(program!)
  t.after(() => browser.close())
  const page = await browser.open(), { frameTree } = await page.call('Page.getFrameTree') as { frameTree: { frame: { id: string } } }
  const frameId = frameTree.frame.id
  const groundCss = ground(new Map())
  await page.call('Page.setDocumentContent', { frameId, html: `<!doctype html><html lang="ko">
    <style>${groundCss}</style>
    <p data-wrap="words" style="width: min-content">땅콩 알레르기</p>
    <p data-wrap="words" style="width: 60px">incomprehensibilities</p>` })
  const { lines } = await page.run(readPage), [nuts, allergy, ...fixed] = lines
  assert.deepEqual([nuts?.text.trim(), allergy?.text.trim()], ['땅콩', '알레르기'])
  assert.equal(fixed.map(line => line.text.trim()).join(''), 'incomprehensibilities')
  assert.ok(fixed.every(line => line.w <= 60))

  await page.call('Page.setDocumentContent', { frameId, html: `<!doctype html><html lang="ko">
    <style>
      ${groundCss}
      #grid { display: grid; grid-template-columns: 1fr auto; width: 320px; }
    </style>
    <div id="grid"><p>${'longaddress'.repeat(30)}</p><button>열기</button></div>` })
  const grid = await page.run(() => {
    const container = document.querySelector('#grid')!
    const action = container.querySelector('button')!
    return {
      width: container.clientWidth,
      content: container.scrollWidth,
      actionEnd: action.getBoundingClientRect().right - container.getBoundingClientRect().right,
    }
  })
  assert.equal(grid.width, 320)
  assert.equal(grid.content, grid.width, 'long text must wrap inside the grid')
  assert.ok(grid.actionEnd <= 0, 'the second column must stay inside the grid')
})

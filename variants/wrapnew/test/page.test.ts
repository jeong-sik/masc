import assert from 'node:assert/strict'
import { test } from 'node:test'
import { startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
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
    <p>느린빵</p><ol><li>목</li></ol><input placeholder="이름"><input value="윤"><b></b><select><option>금</option></select>`)
  const asked = new Set((await page.wants({ width: 390, height: 844, fixed: false, dark: false })).flatMap(u => u.stack))
  await page.close()
  assert.deepEqual(FONTS.filter(f => !asked.has(f)), [])
})

test('a page that is too long for twice its size is shown as large as a picture can be', { ...drawing, timeout: 300_000 }, async t => {
  const { hello, told, draft } = await start(t)
  await hello()
  const { say } = await told({ ask: 'look', draft: await draft('<style>body,p{margin:0}</style><p style="height:12000px">느린빵</p>'), frame: '390', scale: 2 })
  assert.match(say[0]!, /^the whole page at 390, 390x12000px, /)
})

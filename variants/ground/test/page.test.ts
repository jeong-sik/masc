// What is read of a page as a browser draws it.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { startBrowser } from '../src/eyes/browser.ts'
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

test('the ground cuts a word that would run out of its box, and none to make a box narrower', { skip: program ? false : 'there is no Chromium on this machine', timeout: 120_000 }, async t => {
  const browser = await startBrowser(program!)
  t.after(() => browser.close())
  const page = await browser.open(), { frameTree } = await page.call('Page.getFrameTree') as { frameTree: { frame: { id: string } } }
  await page.call('Page.setDocumentContent', { frameId: frameTree.frame.id, html: `<!doctype html><html lang="ko"><style>${ground(new Map())}</style><p style="width: min-content">땅콩 알레르기</p><p style="width: 60px">incomprehensibilities</p>` })
  const { lines } = await page.run(readPage), [nuts, allergy, ...long] = lines
  assert.deepEqual([nuts?.text.trim(), allergy?.text.trim()], ['땅콩', '알레르기'])
  assert.equal(long.map(line => line.text.trim()).join(''), 'incomprehensibilities')
  assert.ok(long.every(line => line.w <= 60))
})

// The same drawing, said in paths alone.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import { plainSvg } from '../src/native/plain-svg.ts'
import { frameOf } from '../src/serve/draft.ts'
import { browser, drawing } from './program.ts'

test('a drawing with dashes looks the same in paths alone, in a room of another shape as well', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!), room = { x: 0, y: 0, width: 120, height: 80 }
  t.after(() => eyes.close())
  const seen = async (svg: string) => { const page = await draw(eyes, `<!doctype html><style>body { margin: 0 } svg { display: block; width: ${room.width}px; height: ${room.height}px }</style>${svg}`); await page.wants(frameOf('390')); return page.pixels(room) }
  for (const svg of [
    '<svg viewBox="0 0 40 40" fill="none"><linearGradient id="clay"><stop stop-color="#b06c34"/><stop offset="1" stop-color="#2b1a10" stop-opacity=".4"/></linearGradient><circle cx="20" cy="20" r="14" stroke="url(#clay)" stroke-width="6" stroke-dasharray="60 30" stroke-dashoffset="-10" transform="rotate(-90 20 20)"/></svg>',
    '<svg viewBox="5 5 30 30" preserveAspectRatio="xMinYMax slice"><clipPath id="oven"><rect x="8" y="8" width="20" height="20"/></clipPath><g clip-path="url(#oven)" transform="translate(2 1) scale(1.1)"><rect x="4" y="4" width="30" height="30" rx="6" fill="#ddccaa" stroke="#5c7a3d" stroke-width="4" stroke-dasharray="6 3"/></g></svg>',
  ]) {
    const plain = plainSvg(svg) ?? '', [was, is] = [await seen(svg), await seen(plain)], others = Array.from({ length: was.width * was.height }, (_, i) => Math.abs(was.data[i * was.channels]! - is.data[i * is.channels]!)).filter(far => far > 40)
    assert.doesNotMatch(plain, /dasharray/)
    assert.ok(others.length < 0.01 * was.width * was.height, `${others.length} points of ${was.width * was.height} are others in ${plain}`)
  }
})

test('a drawing that paths alone would change is not said in them', () => {
  const loaf = '<path d="M0 0H4V4z" stroke="#000" stroke-dasharray="1"/>'
  for (const inside of [`<g opacity=".5">${loaf}<path d="M0 0H2V4z"/></g>`, `<mask id="oven"><path d="M0 0H4V4z" fill="#fff"/></mask><g mask="url(#oven)">${loaf}</g>`, `<radialGradient id="glow" fx="10%"><stop/><stop offset="1" stop-color="#fff"/></radialGradient>${loaf.replace(' ', ' fill="url(#glow)" ')}`]) assert.equal(plainSvg(`<svg viewBox="0 0 4 4">${inside}</svg>`), undefined, inside)
  assert.notEqual(plainSvg(`<svg viewBox="0 0 4 4">${loaf}</svg>`), undefined)
})

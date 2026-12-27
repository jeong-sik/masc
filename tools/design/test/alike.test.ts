// What two pages have in common, from how they are written to the answer.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import type { Answers } from '../src/protocol.ts'
import { atMost } from '../src/share.ts'
import { drawing, start } from './program.ts'

const wears = (paper: string, ink: string, accent: string, face: string, radius: string) => `foundation market
colour
  paper = ${paper}
  ink = ${ink}
  accent = ${accent}
type
  title.face = ${face}
shape
  radius = ${radius}`
const DAY = wears('#fdfaf3', '#2a1c12', '#b3401a', '"Georgia", serif', '16px'), NIGHT = wears('#101820', '#e8eef2', '#3fb68b', '"Verdana", sans-serif', '0px')

const DRESS = `body{margin:0;background:var(--paper);color:var(--ink);font:16px/1.5 var(--title-face)}
  h1{margin:0;font-size:56px;line-height:64px} p{margin:16px 0 0} a{display:block;width:160px;height:48px;margin-top:24px;border-radius:var(--radius);background:var(--accent)}
  section{box-sizing:border-box;width:352px;height:280px;border:1px solid var(--ink);border-radius:var(--radius)}`
const ROWS = 'main{padding:64px 80px} div{display:flex;gap:24px;margin-top:64px}'
const COLUMN = 'main{padding:64px 64px 64px 864px} section{margin-top:24px}'
const page = (laid: string, title: string, ...days: readonly string[]) =>
  `<style>${DRESS} ${laid}</style><main><h1>${title}</h1><p>From seven until the oven is empty.</p><a href="/order">Order</a><div>${days.map(d => `<section><p>${d}</p></section>`).join('')}</div></main>`
const BREAD = ['Bread on market days', 'Rye on Tuesday', 'Barley on Thursday', 'Wheat on Saturday'] as const

const has = ({ aspects, build }: Answers['alike']) => ({ same: aspects.filter(a => atMost(a.from, a.share)).map(a => a.aspect), other: aspects.filter(a => !atMost(a.from, a.share)).map(a => a.aspect), stands: build && atMost(build.near, build.share) })

test('a page in another dress is told from the same things laid out otherwise, and from other things in their places', { ...drawing, timeout: 300_000 }, async t => {
  const { hello, told, draft } = await start(t)
  await hello()
  const factsOf = async (html: string, text?: string) => {
    const foundation = text === undefined ? undefined : await told({ ask: 'read', text })
    const made = { ...(await draft(html)), ...(foundation ? { foundation, order: foundation.lines.map(l => l.key) } : {}) }
    return (await told({ ask: 'draw', draft: made, frames: ['1280'], brief: '' })).frames[0]!.facts
  }
  const alike = async (one: string, other: string) => has(await told({ ask: 'alike', one, other }))
  const bread = await factsOf(page(ROWS, ...BREAD), DAY)

  assert.deepEqual(await alike(bread, await factsOf(page(ROWS, ...BREAD), NIGHT)), { same: ['scale', 'content'], other: ['colour', 'type', 'shape'], stands: true })
  assert.deepEqual(await alike(bread, await factsOf(page(COLUMN, ...BREAD), DAY)), { same: ['colour', 'type', 'scale', 'shape', 'content'], other: [], stands: false })
  const tools = await factsOf(page(ROWS, 'Tools that we lend out', 'Drills by the hour', 'Ladders for a weekend', 'Saws after a lesson'), DAY)
  assert.deepEqual(await alike(bread, tools), { same: ['colour', 'type', 'scale', 'shape'], other: ['content'], stands: true })

  // Below one title the text is in another face: in one that can look the same, and in one that cannot.
  const set = (faces: string) => factsOf(page(`${ROWS} p{font-family:${faces}}`, ...BREAD), DAY)
  const [sans, another] = [await set('Verdana, sans-serif'), await set('Arial, sans-serif')]
  assert.deepEqual(await alike(sans, another), { same: ['colour', 'scale', 'shape', 'content'], other: [], stands: true })
  assert.deepEqual((await alike(sans, bread)).other, ['type'])

  // Where each is one picture, nothing in them has a place that could be compared.
  const poster = (word: string) => `<svg width="800" height="600" viewBox="0 0 800 600"><rect width="800" height="600" fill="#b3401a"/><text x="80" y="300" font-size="96">${word}</text></svg>`
  assert.equal((await alike(await factsOf(poster('Rye')), await factsOf(poster('Saws')))).stands, undefined)
})

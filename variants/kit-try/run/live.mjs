// node run/live.mjs OUT: the set as one sealed file without a script, pressed and typed into by a mouse and keys as a person does.
import { mkdir, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { compose } from '../src/compose.ts'
import { readFrame } from '../src/frames.ts'
import { part, say, setIn, short } from './common.mjs'
import { browser, open } from './press.mjs'

const out = process.argv[2]
await mkdir(out, { recursive: true })
const set = await setIn('look-a', true)
const html = compose({
  html: `<style>body { margin: 0 } main { display: grid; justify-items: start; gap: 24px; padding: 40px }</style><main>${set.page}<text-field label="메일" name="mail" type="email" why="@ 가 빠졌어요"></text-field></main>`,
  lang: 'ko', css: set.css, parts: set.parts, assets: new Map(),
}).leaving('')
await writeFile(join(out, 'kit.html'), html)
const eyes = await browser(), WIDE = readFrame('1440'), pages = new Map([['kit', html]])
say(`${eyes.product}, ${html.length} letters`)
const opened = async work => { const now = await open(eyes, pages, 'kit', WIDE); try { return await work(now) } finally { await now.close().catch(() => undefined) } }
const keep = async (name, now) => writeFile(join(out, `${name}.png`), await now.shot(false))
const how = ({ spot, pressed }) => `${pressed ? 'pressed' : 'NOT pressed'}${spot.own === false ? `, under ${spot.top}` : ''}${spot.none ? `, ${spot.none}` : ''}`

await part('the select: its list opens by a press, and a line of it is taken', () => opened(async now => {
  const stands = () => now.page.run(() => { const e = document.querySelector('.pick select'); return { open: e.matches(':open'), value: e.value, lines: [...e.options].map(o => { const r = o.getBoundingClientRect(); return [r.left, r.top, r.width, r.height].map(Math.round) }) } })
  say(`  before: ${short(await stands())}`)
  say(`  ${how(await now.press('.pick select'))}: ${short(await stands())}`)
  await keep('select-open', now)
  say(`  ${how(await now.press('.pick option:nth-of-type(2)', { anyway: true }))} on its second line: ${short(await stands())}`)
  await now.press('.pick select'); await now.key('ArrowDown'); await now.key('Enter', 'Enter', '\r')
  say(`  opened again, one line down and Enter: ${short(await stands())}`)
}))
await part('fields', () => opened(async now => {
  const value = selector => now.page.run(selector => document.querySelector(selector).value, selector), why = () => now.page.run(() => { const e = document.querySelector('.field input[type="email"]'); return { wrong: e.matches(':user-invalid'), why: getComputedStyle(e.parentElement.querySelector('.why')).display, border: getComputedStyle(e).borderTopColor } })
  await now.fill('.field input', '김미나'); say(`  typed: ${await value('.field input')}`)
  say(`  the mail, before: ${short(await why())}`)
  await now.fill('.field input[type="email"]', 'mina'); say(`  while it is typed: ${short(await why())}`)
  await now.press('.field input'); say(`  once it was left: ${short(await why())}`)
  await keep('wrong', now)
}))
await part('boxes', () => opened(async now => {
  const all = () => now.page.run(() => [...document.querySelectorAll('.check input')].filter(e => e.checkVisibility()).map(e => e.checked))
  say(`  before: ${short(await all())}`)
  for (const selector of ['.check:has([type="checkbox"]) input', 'main > .check:has([type="radio"])', 'main > .check.switch']) say(`  ${selector}, ${how(await now.press(selector, { anyway: true }))}: ${short(await all())}`)
}))
await part('what opens', () => opened(async now => {
  const all = async () => (await now.state()).open
  say(`  the popover, ${how(await now.press('.many > button'))}: ${short(await all())}`)
  await keep('popover-open', now)
  say(`  a box in it, ${how(await now.press('.many [popover]:popover-open .check', { anyway: true }))}: ${short(await all())}, chosen ${await now.page.run(() => document.querySelector('.many [popover] input').checked)}`)
  say(`  beside it, ${how(await now.press('.tag', { anyway: true }))}: ${short(await all())}`)
  say(`  the fold, ${how(await now.press('.fold summary'))}: ${short(await all())}`)
  say(`  the dialog, ${how(await now.press('.ask-go'))}: ${short(await all())}`)
  await keep('dialog-open', now)
  say(`  its button, ${how(await now.press('.ask button'))}: ${short(await all())}`)
}))
await part('under the pointer', () => opened(async now => {
  const look = () => now.page.run(() => { const e = document.querySelector('.act.main'); return [e.matches(':hover'), getComputedStyle(e).backgroundColor] }), before = await look()
  await now.press('.act.main')
  say(`  a button: ${short(before)}, and then ${short(await look())}`)
}))
await eyes.close()

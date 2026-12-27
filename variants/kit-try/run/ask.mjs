// node run/ask.mjs OUT: what only a browser can say about many states at once in one page: which rules a forced state reaches, where things
// that open in the top layer stand when there are several of them, and whether the list of a select can be on a picture.
import { mkdir, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { draw } from '../src/eyes/look.ts'
import { readFrame } from '../src/frames.ts'
import { asPressed, browser, forcing, part, pointOf, say, short } from './common.mjs'

const out = process.argv[2]
await mkdir(out, { recursive: true })
const eyes = await browser(), WIDE = readFrame('1440'), PHONE = readFrame('390')
say(eyes.product)
const page = (css, body) => `<!doctype html>\n<html lang="ko"><head><meta charset="utf-8"><style data-from="fonts"></style><style>* { margin: 0; box-sizing: border-box } body { font: 16px/1.5 sans-serif } ${css}</style></head><body>${body}</body></html>`
async function on(html, frame, work) {
  const drawing = await draw(eyes, html)
  try { await drawing.wants(frame); return await work(drawing) } finally { await drawing.close() }
}
const save = async (name, drawing, region) => writeFile(join(out, `${name}.webp`), await drawing.picture(region, 1))

// -- Which rules a forced state reaches. Each box turns green when its rule holds. --
const GREEN = 'rgb(0, 128, 0)', CASES = [
  // [what, rule, markup, [[selector, classes]...], what a script of ours does first]
  ['hover on itself', 'ID b:hover { background: green }', '<b class="t">x</b>', [['ID b', ['hover']]]],
  ['a child of what is under the pointer', 'ID:hover b { background: green }', '<b class="t">x</b>', [['ID', ['hover']], ['ID b', ['hover']]]],
  ['focus within', 'ID .t:focus-within { background: green }', '<label class="t"><input></label>', [['ID input', ['focus', 'focus-visible']]]],
  ['has a ring', 'ID .t:has(:focus-visible) { background: green }', '<label class="t"><input></label>', [['ID input', ['focus', 'focus-visible']]]],
  ['has the focus', 'ID .t:has(input:focus) { background: green }', '<label class="t"><input></label>', [['ID input', ['focus', 'focus-visible']]]],
  ['has something under the pointer', 'ID .t:has(:hover) { background: green }', '<label class="t"><input></label>', [['ID input', ['hover']]]],
  ['has something pressed', 'ID .t:has(:active) { background: green }', '<div class="t"><button>x</button></div>', [['ID button', ['hover', 'active']]]],
  ['has a wrong value that somebody left', 'ID .t:has(:user-invalid) { background: green }', '<label class="t"><input></label>', [['ID input', ['user-invalid']]]],
  ['has a wrong value', 'ID .t:has(:invalid) { background: green }', '<label class="t"><input></label>', [], () => { for (const e of document.querySelectorAll('.wrong-by-word input')) e.setCustomValidity('wrong') }],
  ['next to a field with the focus', 'ID input:focus + .t { background: green }', '<input><b class="t">x</b>', [['ID input', ['focus', 'focus-visible']]]],
  ['next to a wrong field', 'ID input:user-invalid ~ .t { background: green }', '<input><b class="t">x</b>', [['ID input', ['user-invalid']]]],
  ['what is drawn before it', 'ID .t:hover::before { content: ""; } ID .t:hover { background: green }', '<b class="t">x</b>', [['ID .t', ['hover']]]],
  ['not under the pointer', 'ID .t:not(:hover) { background: red } ID .t:hover { background: green }', '<b class="t">x</b>', [['ID .t', ['hover']]]],
]
await part('which rules a forced state reaches', async () => {
  const id = i => `#c${i}`, html = page(CASES.map(([, rule], i) => rule.replaceAll('ID', id(i))).join('\n'), CASES.map(([what, , markup], i) => `<div id="c${i}"${what === 'has a wrong value' ? ' class="wrong-by-word"' : ''} style="padding: 4px">${markup}</div>`).join(''))
  const read = () => [...document.querySelectorAll('.t')].map(e => getComputedStyle(e).backgroundColor)
  for (const [size, frame] of [['1440', WIDE], ['390', PHONE]]) await on(html, frame, async drawing => {
    const force = await forcing(drawing)
    for (const [i, [, , , wanted, first]] of CASES.entries()) { if (first) await drawing.run(first); for (const [selector, classes] of wanted) await force(selector.replaceAll('ID', id(i)), ...classes) }
    const at = { 'at once': await drawing.run(read) }
    await drawing.see(frame)
    at['after it was measured'] = await drawing.run(read)
    await drawing.picture()
    at['after a picture'] = await drawing.run(read)
    for (const [i, [what]] of CASES.entries()) say(`  ${size}, ${what}: ${Object.entries(at).map(([when, all]) => `${when} ${all[i] === GREEN ? 'yes' : `NO (${all[i]})`}`).join(', ')}`)
  })
})
await part('how many can be forced at once, and how long that takes', () => {
  const MANY = 200
  return on(page('button { background: white } button:hover { background: green }', Array.from({ length: MANY }, (_, i) => `<button id="b${i}">x</button>`).join('')), WIDE, async drawing => {
    const force = await forcing(drawing), began = performance.now(), forced = await force('button', 'hover'), took = performance.now() - began
    say(`  ${forced} of ${MANY} in ${Math.round(took)} ms; green are ${await drawing.run(() => [...document.querySelectorAll('button')].filter(e => getComputedStyle(e).backgroundColor === 'rgb(0, 128, 0)').length)}`)
  })
})

// -- What opens in the top layer. --
const POPS = { 'not placed at all': '', 'at the edge of its button': 'inset: auto; margin: 0; position-area: block-end span-inline-end;', 'by anchor()': 'inset: auto; margin: 0; top: anchor(bottom); left: anchor(left);',
  'at the edge, and turned over where there is no room': 'inset: auto; margin: 0; position-area: block-end span-inline-end; position-try-fallbacks: flip-block;', 'absolute, by anchor()': 'position: absolute; inset: auto; margin: 0; top: anchor(bottom); left: anchor(left);' }
await part('several popovers at once, on the first screen and far below it', async () => {
  const names = Object.keys(POPS), tops = [100, 700, 1500, 2900], all = tops.flatMap((top, t) => names.map((name, n) => ({ top, left: 40 + n * 270, name, id: `p${t}-${n}`, colour: [40 + n * 40, 60 + t * 40, 200] })))
  const css = `body { position: relative; height: 3400px } button { position: absolute; width: 120px; height: 32px } [popover] { width: 200px; height: 90px; border: 0; padding: 8px } ${all.map(({ id, name, colour }) => `#${id} { ${POPS[name]} background: rgb(${colour.join(' ')}) }`).join('\n')}`
  const html = page(css, all.map(({ id, top, left }) => `<button style="top: ${top}px; left: ${left}px" popovertarget="${id}">open</button><div popover="manual" id="${id}">${id}</div>`).join(''))
  const show = () => { for (const e of document.querySelectorAll('[popover]')) e.showPopover({ source: document.querySelector(`[popovertarget="${e.id}"]`) }); return [...document.querySelectorAll('[popover]')].filter(e => e.matches(':popover-open')).length }
  const where = () => [...document.querySelectorAll('[popover]')].map(e => { const r = e.getBoundingClientRect(); return { id: e.id, x: r.left + scrollX, y: r.top + scrollY } })
  for (const [window, height] of [['a window of 900px', 0], ['a window as high as the page', 3400]]) await on(html, WIDE, async drawing => {
    if (height) await drawing.call('Emulation.setDeviceMetricsOverride', { width: WIDE.width, height, deviceScaleFactor: 1, mobile: false })
    say(`  ${window}: ${await drawing.run(show)} of ${all.length} are open`)
    const at = new Map((await drawing.run(where)).map(p => [p.id, p])), whole = await drawing.pixels({ x: 0, y: 0, width: WIDE.width, height: 3400 }, 1), later = new Map((await drawing.run(where)).map(p => [p.id, p]))
    for (const name of names) say(`    ${name}: ${all.filter(p => p.name === name).map(({ id, top, left, colour }) => {
      const { x, y } = at.get(id), there = y + 80 < 3400 && y >= 0 ? pointOf(whole, x + 190, y + 80) : []
      return `button at ${top}: ${Math.round(x - left)},${Math.round(y - top)} from it, ${short(there) === short(colour) ? 'on the picture there' : `NOT on the picture there (${there})`}${later.get(id).y === y ? '' : `, and at ${Math.round(later.get(id).y - top)} afterwards`}`
    }).join('; ')}`)
    await save(`popovers-${height || 900}`, drawing, { x: 0, y: 0, width: WIDE.width, height: 3400 })
  })
})
await part('dialogs without a veil, each in a cell', async () => {
  const kinds = { 'plain': '', 'a sheet from below': 'position: fixed; inset: auto 0 0 0; margin: 0; width: 100%; max-width: none;', 'in the middle of the window': 'position: fixed; inset: 0; margin: auto;' }
  for (const around of ['position: relative', 'position: relative; contain: layout', 'position: relative; transform: translate(0)']) {
    const css = `.cell { ${around}; width: 400px; min-height: 300px; margin: 40px; border: 1px solid } dialog { height: 100px; padding: 10px; border: 0; background: rgb(20 90 200) } dialog::backdrop { background: red } ${Object.values(kinds).map((rule, i) => `#d${i} { ${rule} }`).join('\n')}`
    await on(page(css, Object.keys(kinds).map((_, i) => `<div class="cell"><button>open</button><dialog id="d${i}">words</dialog></div>`).join('')), WIDE, async drawing => {
      const at = await drawing.run(() => { for (const e of document.querySelectorAll('dialog')) e.setAttribute('open', ''); return [...document.querySelectorAll('dialog')].map(e => { const r = e.getBoundingClientRect(), c = e.parentElement.getBoundingClientRect(); return [r.left - c.left, r.top - c.top, r.width, r.height].map(Math.round) }) })
      say(`  ${around}: ${Object.keys(kinds).map((kind, i) => `${kind} ${short(at[i])}`).join('; ')}`)
    })
  }
})

// -- The list of a select. --
const LIST = 'rgb(20, 90, 200)', PICK = `select, ::picker(select) { appearance: base-select } select { position: absolute; width: 200px; height: 40px } ::picker(select) { background: ${LIST}; border: 0; padding: 6px } option { height: 30px } option::checkmark { display: none } select:open { background: rgb(250, 230, 120) }`
const selects = tops => tops.map((top, i) => `<select id="s${i}" style="top: ${top}px; left: 60px"><option>오전 9시<option>오후 1시<option>오후 6시</select>`).join('')
const lists = () => [...document.querySelectorAll('select')].map(e => { const o = e.options[1].getBoundingClientRect(), s = e.getBoundingClientRect(); return { open: e.matches(':open'), options: [o.left - s.left, o.top - s.top, o.width, o.height].map(Math.round), y: s.top + scrollY, focus: document.activeElement === e, ring: e.matches(':focus-visible'), value: e.value } })
await part('the list of a select that the page draws', async () => {
  say(`  known to the browser: ${await on(page('', ''), WIDE, drawing => drawing.run(() => [CSS.supports('appearance', 'base-select'), CSS.supports('selector(::picker(select))'), CSS.supports('selector(select:open)')]))}`)
  await on(page(`body { height: 2600px } ${PICK}`, selects([100, 700, 2000])), WIDE, async drawing => {
    say(`  shut: ${short(await drawing.run(lists))}`)
    for (const [i, top] of [100, 700, 2000].entries()) {
      say(`  asked without a press, ${i}: ${await drawing.run(i => { try { document.querySelector(`#s${i}`).showPicker(); return 'done' } catch (problem) { return `REFUSED: ${problem.message}` } }, i)}`)
      say(`  asked as if pressed, ${i}: ${await asPressed(drawing, `document.querySelector('#s${i}').showPicker()`)}`)
      const now = await drawing.run(lists), one = now[i], whole = await drawing.pixels({ x: 0, y: 0, width: WIDE.width, height: 2600 }, 1)
      say(`    ${short(now)}`)
      say(`    open now: ${now.map((s, n) => (s.open ? n : '')).join('')}; on the picture, where its second line is: ${short(pointOf(whole, 60 + one.options[0] + one.options[2] - 3, one.y + one.options[1] + 3))}, above the window ${top}`)
      await save(`select-${i}`, drawing, { x: 0, y: 0, width: 700, height: 2600 })
      say(`    after the picture: ${short((await drawing.run(lists)).map(s => s.open))}`)
    }
    await drawing.see(WIDE)
    say(`  after it was measured: ${short((await drawing.run(lists)).map(s => s.open))}`)
  })
})
await part('the lists of several selects at once', async () => {
  const ways = {
    'the list is a block': '::picker(select) { display: block !important }',
    'and stands in the text': '::picker(select) { display: block !important; position: static !important }',
    'and stands under its field': '::picker(select) { display: block !important; position: absolute !important; inset: 100% auto auto 0 !important }',
  }
  for (const [what, rule] of Object.entries(ways)) await on(page(`body { height: 1200px } ${PICK} ${rule}`, selects([100, 500, 900])), WIDE, async drawing => {
    const now = await drawing.run(lists), whole = await drawing.pixels({ x: 0, y: 0, width: WIDE.width, height: 1200 }, 1)
    say(`  ${what}: ${now.map(s => `${s.open ? 'open' : 'shut'}, second line at ${short(s.options)}, picture ${short(pointOf(whole, Math.max(0, 60 + s.options[0] + s.options[2] - 3), Math.min(1199, Math.max(0, s.y + s.options[1] + 3))))}`).join('; ')}`)
    await save(`selects-${what.replaceAll(' ', '-')}`, drawing, { x: 0, y: 0, width: 700, height: 1200 })
  })
  await on(page(`body { height: 1200px } ${PICK}`, selects([100, 500, 900])), WIDE, async drawing => {
    const force = await forcing(drawing)
    for (const state of ['open', 'popover-open']) say(`  forced to be ${state}: ${await force('select', state).catch(problem => `REFUSED: ${problem.message}`)}, and then ${short((await drawing.run(lists)).map(s => [s.open, s.options]))}`)
  })
  await on(page('body { height: 1200px } iframe { display: block; width: 320px; height: 260px; border: 0 }', [0, 1].map(i => `<iframe srcdoc="${page(PICK, selects([20])).replaceAll('"', '&quot;')}"></iframe>`).join('')), WIDE, async drawing => {
    const open = i => `document.querySelectorAll('iframe')[${i}].contentDocument.querySelector('select')`
    for (const i of [0, 1]) say(`  each in a frame of its own, ${i}: ${await asPressed(drawing, `(() => { ${open(i)}.showPicker(); return 'done' })()`)}`)
    say(`    open: ${short(await drawing.run(() => [...document.querySelectorAll('iframe')].map(f => f.contentDocument.querySelector('select').matches(':open'))))}`)
    await save('selects-in-frames', drawing, { x: 0, y: 0, width: 700, height: 600 })
  })
})
await eyes.close()

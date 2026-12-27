// node run/sheet.mjs OUT: the sheet of the set as the design has it: each use of a part in a row, at rest and in each state that it can be in,
// all of them really so, in one page. Says whether the states last until the picture is there, whether two cells that show the same are the same
// to the point, which parts show nothing of a state, what the engine finds wrong on the sheet, and how long all of it takes.
import { mkdir, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { compose } from '../src/compose.ts'
import { HELD, readAble, waitedOn } from '../src/eyes/able.ts'
import { holding } from '../src/eyes/hold.ts'
import { draw } from '../src/eyes/look.ts'
import { noticed } from '../src/eyes/noticed.ts'
import { readWorn } from '../src/eyes/worn.ts'
import { MARK, OF, OURS } from '../src/expand.ts'
import { nameOf, readFrame } from '../src/frames.ts'
import { house } from '../src/house.ts'
import { attributeOf, isElement, isPlain, nodesOf, pageOf } from '../src/tree.ts'
import { verdictOf } from '../src/verdict.ts'
import { asPressed, browser, part, say, setIn, short } from './common.mjs'

const out = process.argv[2]
await mkdir(out, { recursive: true })
const eyes = await browser()
say(eyes.product)

const STATES = ['hover', 'focus', 'pressed', 'open', 'checked', 'disabled', 'wrong']
/** `again` is a second cell at rest, to hold against the first one. */
const CELLS = [['rest', '평소'], ['again', '평소, 한 번 더'], ['hover', '마우스 올림'], ['focus', '포커스'], ['pressed', '누름'], ['open', '펼침'], ['checked', '고름'], ['disabled', '못 씀'], ['wrong', '틀림']]
const COLUMN = 212, GAP = 16, STEP = 24
const across = width => { const pad = width < 700 ? 16 : 44, columns = Math.max(1, Math.floor((width - 2 * pad + GAP) / (COLUMN + GAP))); return { pad, columns, column: columns > 1 ? COLUMN : width - 2 * pad } }

const css = `
body { margin: 0 }
[data-sheet] { padding: 44px var(--sheet-pad) !important; display: grid !important; gap: 48px !important }
[data-part] { display: grid !important; gap: 12px !important }
[data-row] { display: grid !important; grid-template-columns: repeat(var(--sheet-columns), var(--sheet-column)); gap: 12px ${GAP}px !important; align-items: start }
[data-cell] { display: block !important; position: relative; min-width: 0 }
[data-label] { all: initial !important; display: block !important; height: 20px !important; color: currentColor !important; font: 12px/20px system-ui, sans-serif !important; opacity: .65 !important; white-space: nowrap !important }
[data-part] > [data-label] { height: 28px !important; font: 600 17px/28px system-ui, sans-serif !important; opacity: 1 !important }
html:not([data-told]) [data-label] { visibility: hidden !important }`

/** Every use of a part that stands in no other, as it is written. */
function usesIn(page, names) {
  const tree = pageOf(page), uses = [], inside = new Set()
  for (const node of nodesOf(tree)) {
    if (!isElement(node) || !isPlain(node) || !names.has(node.tagName) || inside.has(node)) continue
    for (const under of nodesOf(node)) inside.add(under)
    const { startOffset, endOffset } = node.sourceCodeLocation
    uses.push({ name: node.tagName, text: page.slice(startOffset, endOffset), label: attributeOf(node, 'label') ?? '' })
  }
  return uses
}
function sheetOf(uses) {
  const kinds = Map.groupBy(uses, u => u.name)
  const row = ({ name, text }, i) => `<div data-row="${name}:${i + 1}">${CELLS.map(([cell, label]) => `<div data-cell="${cell}"><p data-label>${label}</p><div data-holds>${text}</div></div>`).join('')}</div>`
  return `<style>${css}</style><div data-sheet>${[...kinds].sort(([a], [b]) => (a < b ? -1 : 1)).map(([name, all]) => `<div data-part="${name}"><p data-label>${name}</p>${all.map(row).join('')}</div>`).join('')}</div>`
}

// -- These run in the page. --

/** One use stands in many cells, so what goes by an id or by the name of a group is given a name of its own in each. */
function apart() {
  const BY_ID = ['for', 'list', 'form', 'headers', 'popovertarget', 'commandfor', 'aria-controls', 'aria-labelledby', 'aria-describedby', 'aria-owns', 'aria-activedescendant', 'aria-details', 'aria-errormessage']
  let n = 0
  for (const cell of document.querySelectorAll('[data-holds]')) {
    n++
    const all = [...cell.querySelectorAll('*')], own = new Set(all.map(e => e.getAttribute('id')).filter(Boolean)), now = id => (own.has(id) ? `${id}-${n}` : id)
    for (const e of all) {
      for (const name of BY_ID) { const is = e.getAttribute(name); if (is) e.setAttribute(name, is.split(/\s+/).map(now).join(' ')) }
      const goes = e.getAttribute('href')
      if (goes?.startsWith('#') && goes.length > 1) e.setAttribute('href', `#${now(goes.slice(1))}`)
      if (e.matches('input[type="radio"][name], details[name]')) e.setAttribute('name', `${e.getAttribute('name')}-${n}`)
      if (e.getAttribute('id')) e.setAttribute('id', now(e.getAttribute('id')))
      // Several of the other kind are never open at once.
      if (e.hasAttribute('popover')) e.setAttribute('popover', 'manual')
    }
    for (const e of all) if (e instanceof HTMLInputElement) e.checked = e.defaultChecked
  }
  return n
}
/** The row and the cell of each element that was found last. */
function seats(HELD) { return globalThis[HELD].map(e => ({ row: e.closest('[data-row]')?.getAttribute('data-row') ?? null, cell: e.closest('[data-cell]')?.getAttribute('data-cell') ?? null, veiled: document.getElementById(e.getAttribute('commandfor') ?? '') instanceof HTMLDialogElement })) }
/** A dialog that is shown with its veil would cover the sheet, and only one could be so. */
function showDialogs() { const all = [...document.querySelectorAll('[data-cell="open"] dialog')]; for (const e of all) e.setAttribute('open', ''); return all.length }
function leaveOnly(rows) {
  let gone = 0
  for (const cell of document.querySelectorAll('[data-cell]')) {
    const state = cell.getAttribute('data-cell'), row = cell.closest('[data-row]').getAttribute('data-row')
    if (state !== 'rest' && state !== 'again' && !rows[state]?.includes(row)) { cell.remove(); gone++ }
  }
  return gone
}
/**
 * Gives each row cells of the fewest columns at which its part neither runs over at rest nor gets half as tall again as it is in the whole row.
 * How wide it would like to be tells less: a field without a width of its own asks for twenty letters.
 */
function lay({ pad, columns, column }, GAP) {
  const TALLER = 1.5, root = document.documentElement.style, wide = span => span * column + (span - 1) * GAP
  root.setProperty('--sheet-pad', `${pad}px`); root.setProperty('--sheet-columns', String(columns)); root.setProperty('--sheet-column', `${column}px`)
  return [...document.querySelectorAll('[data-row]')].map(row => {
    const cells = [...row.querySelectorAll('[data-cell]')], first = cells[0], holds = first.querySelector('[data-holds]')
    for (const one of row.querySelectorAll('[data-holds]')) { one.style.minHeight = ''; one.style.paddingLeft = '' }
    const at = span => {
      first.style.gridColumn = `span ${span}`; holds.style.width = `${wide(span)}px`
      const own = holds.getBoundingClientRect(), right = Math.max(own.left, ...[...holds.querySelectorAll('*')].filter(e => e.checkVisibility()).map(e => e.getBoundingClientRect().right))
      return { over: Math.round(right - own.right), high: Math.round(own.height) }
    }
    const all = Array.from({ length: columns }, (_, i) => at(i + 1)), most = all[columns - 1].high * TALLER, fits = all.findIndex(({ over, high }) => over <= 0 && high <= most), span = fits < 0 ? columns : fits + 1
    for (const cell of cells) { cell.style.gridColumn = `span ${span}`; cell.querySelector('[data-holds]').style.width = `${wide(span)}px` }
    return { row: row.getAttribute('data-row'), span, tried: all.map(({ over, high }) => `${high}${over > 0 ? `+${over}` : ''}`).join(' ') }
  })
}
/** Makes room in its cell for what has opened there, wherever that stands, and brings all heights to whole steps. */
function room({ columns, column }, GAP, STEP) {
  const found = []
  for (const cell of document.querySelectorAll('[data-cell]')) {
    const holds = cell.querySelector('[data-holds]'), own = holds.getBoundingClientRect()
    const boxes = [...holds.querySelectorAll('*')].filter(e => e.checkVisibility()).map(e => e.getBoundingClientRect()).filter(r => r.width && r.height)
    const left = Math.min(own.left, ...boxes.map(r => r.left)), right = Math.max(...boxes.map(r => r.right)), bottom = Math.max(own.top, ...boxes.map(r => r.bottom)), top = Math.min(own.top, ...boxes.map(r => r.top))
    if (cell.getAttribute('data-cell') === 'open') {
      const span = Math.min(columns, Math.max(1, Math.ceil((right - left + GAP) / (column + GAP)))), before = Number(/\d+/.exec(cell.style.gridColumn)?.[0] ?? 1)
      if (span > before) cell.style.gridColumn = `span ${span}`
      if (left < own.left) holds.style.paddingLeft = `${Math.ceil(own.left - left)}px`
      found.push({ row: cell.closest('[data-row]').getAttribute('data-row'), left: Math.round(left - own.left), top: Math.round(top - own.top), right: Math.round(right - own.left), bottom: Math.round(bottom - own.top) })
    }
    holds.style.minHeight = `${Math.ceil((bottom - own.top) / STEP) * STEP}px`
  }
  return found
}
function told(on) { if (on) document.documentElement.setAttribute('data-told', ''); else document.documentElement.removeAttribute('data-told') }
function places() {
  return [...document.querySelectorAll('[data-cell]')].map(cell => {
    const r = cell.querySelector('[data-holds]').getBoundingClientRect()
    return { row: cell.closest('[data-row]').getAttribute('data-row'), cell: cell.getAttribute('data-cell'), x: r.left + scrollX, y: r.top + scrollY, w: r.width, h: r.height }
  })
}
/** What tells of a state in what an element wears. */
function wears() {
  const held = {}
  for (const cell of document.querySelectorAll('[data-cell]')) {
    const e = cell.querySelector('input, select, button, summary') ?? cell.querySelector('[data-holds] *'), s = getComputedStyle(e)
    held[`${cell.closest('[data-row]').getAttribute('data-row')} ${cell.getAttribute('data-cell')}`] = [s.borderTopColor, s.outlineStyle, s.outlineWidth, s.backgroundColor, s.translate, s.color].join(' ')
  }
  return held
}

const cut = ({ width, channels, data }, { x, y }, w, h) => {
  const some = new Uint8Array(w * h * channels)
  for (let row = 0; row < h; row++) some.set(data.subarray(((y + row) * width + x) * channels, ((y + row) * width + x + w) * channels), row * w * channels)
  return { width: w, height: h, channels, data: some }
}
const alike = (a, b) => { let other = 0; for (let i = 0; i < a.data.length; i += a.channels) if (a.data[i] !== b.data[i] || a.data[i + 1] !== b.data[i + 1] || a.data[i + 2] !== b.data[i + 2]) other++; return other }

async function sheet(name, look, frameName, odd) {
  const frame = readFrame(frameName), set = await setIn(look, odd), uses = usesIn(set.page, new Set(set.parts.map(p => p.name))), times = {}
  let last = performance.now()
  const time = what => { const now = performance.now(); times[what] = Math.round(now - last); last = now }
  const composed = compose({ html: sheetOf(uses), lang: 'ko', css: set.css, parts: set.parts, assets: new Map() })
  time('compose')
  const { parts: { unknown, untaken, unplaced, unclosed }, misplaced } = composed
  say(`  ${uses.length} uses; unknown ${short(unknown)}, untaken ${short(untaken.slice(0, 4))}, unplaced ${short(unplaced.slice(0, 4))}, unclosed ${short(unclosed.slice(0, 4))}, misplaced ${short(misplaced.slice(0, 4))}`)
  const drawing = await draw(eyes, composed.drawn)
  try {
    await drawing.wants(frame)
    time('load')
    say(`  ${await drawing.run(apart)} cells before any is left out`)
    const { rules } = await drawing.run(readWorn, MARK, OF, OURS), size = across(frame.width)
    // The cells and rows are told apart by what the styles ask for, so that a radio of one is not taken for that of another.
    const styles = `${rules.map(r => r.selector).join(' ')} [data-cell [data-row`
    const able = async state => { const found = await drawing.run(readAble, state, null, waitedOn(rules, state), styles, 1e9, true, MARK, HELD); return { found, seats: await drawing.run(seats, HELD) } }
    const rows = {}
    for (const state of STATES) rows[state] = [...new Set((await able(state)).seats.filter(s => s.cell === state).map(s => s.row))]
    // The list of a select that is drawn by the page, which the engine does not look for yet.
    const picks = await drawing.run(() => [...document.querySelectorAll('[data-cell="open"] select')].filter(e => getComputedStyle(e).appearance === 'base-select').map(e => e.closest('[data-row]').getAttribute('data-row')))
    rows.open.push(...picks)
    say(`  ${await drawing.run(leaveOnly, rows)} cells left out`)
    for (const state of STATES) say(`  ${state}: ${rows[state].join(', ') || 'nothing can be so'}`)
    const spans = await drawing.run(lay, size, GAP)
    say(`  columns, and how high each is in 1, 2, 3 ... of them, with what runs over:\n    ${spans.map(s => `${s.row}: ${s.span} (${s.tried})`).join('\n    ')}`)
    time('find')

    const hold = await holding(drawing), before = await drawing.run(wears), moves = {}
    for (const state of STATES) {
      const { seats: all } = await able(state), taken = new Set(), which = []
      for (const [i, { row, cell, veiled }] of all.entries()) {
        if (cell !== state || (state === 'open' && veiled) || (['hover', 'focus', 'pressed', 'open'].includes(state) && taken.has(row))) continue
        taken.add(row); which.push(i)
      }
      if (which.length) moves[state] = await hold.put(state, which)
    }
    say(`  what begins to move: ${short(moves)}`)
    say(`  ${await drawing.run(showDialogs)} dialogs are open without a veil`)
    const pick = `document.querySelector('[data-cell="open"] select')`
    if (picks.length) say(`  the list of a select: ${short(await asPressed(drawing, `(() => { const e = ${pick}; e.showPicker(); return String(e.matches(':open')) })()`))}`)
    await drawing.settle()
    time('put into states')
    say(`  what opened, from its cell: ${short(await drawing.run(room, size, GAP, STEP))}`)
    say(`  and once there is room for it: ${short(await drawing.run(room, size, GAP, STEP))}`)
    time('make room')
    const worn = await drawing.run(wears), same = (a, b) => Object.keys(a).filter(k => a[k] !== b[k])
    say(`  ${same(before, worn).length} cells wear something else in their state: ${same(before, worn).join(', ')}`)
    const seen = await drawing.see(frame)
    time('see')
    say(`  after it was measured, otherwise: ${short(same(worn, await drawing.run(wears)))}`)
    if (picks.length) say(`  the select is still open: ${await drawing.run(() => document.querySelector('[data-cell="open"] select').matches(':open'))}`)
    const at = await drawing.run(places), whole = await drawing.pixels(undefined, 1)
    time('read its points')
    await drawing.run(told, true)
    const picture = await drawing.picture(undefined, frame.width > 480 ? Math.min(2, 16000 / seen.whole.height) : 2)
    time('picture')
    await writeFile(join(out, `${name}.webp`), picture)
    say(`  after the pictures, otherwise: ${short(same(worn, await drawing.run(wears)))}`)
    say(`  ${seen.whole.width}x${seen.whole.height}px, ${picture.length} bytes, words read: ${seen.facts.lines.length}, of ours among them: ${seen.facts.lines.filter(l => CELLS.some(([, label]) => l.text === label)).length}`)

    // Each cell against the one at rest in its row, with what lies next to it.
    const EDGE = 7, off = at.filter(p => p.x % 1 || p.y % 1)
    say(`  cells that do not begin at a whole px: ${short(off.slice(0, 5).map(p => [p.row, p.cell, p.x, p.y]))}${off.length > 5 ? ` and ${off.length - 5} more` : ''}`)
    const told2 = []
    for (const [row, cells] of Map.groupBy(at, p => p.row)) {
      const rest = cells.find(c => c.cell === 'rest'), w = Math.round(rest.w) + 2 * EDGE, h = Math.round(rest.h) + 2 * EDGE, from = c => ({ x: Math.round(c.x) - EDGE, y: Math.round(c.y) - EDGE }), still = cut(whole, from(rest), w, h)
      const line = cells.filter(c => c !== rest).map(c => { const now = cut(whole, from(c), w, h), { points, contrast } = noticed(still, now, w / 2); return `${c.cell} ${c.cell === 'again' ? `${alike(still, now)} points, ` : ''}${points}/${contrast.toFixed(1)}` })
      told2.push(`${row}: ${line.join('; ')}`)
    }
    say(`  points that look otherwise than at rest, and by how much at its strongest:\n    ${told2.join('\n    ')}`)
    const broken = house([seen]).flatMap(bound => { const verdict = verdictOf(bound, bound.readings.filter(r => r.meant === undefined)); return verdict.kind === 'broken' ? verdict.by.map(r => r.say) : [] })
    say(`  found wrong on the sheet, ${broken.length}:\n    ${broken.join('\n    ')}`)
    const nothing = [...new Set(uses.map(u => u.name))].filter(part => !['focus', 'checked', 'disabled', 'wrong', 'open'].some(state => rows[state].some(row => row.startsWith(`${part}:`))))
    say(`  hold nothing that is pressed or typed into: ${nothing.join(', ') || 'none'}`)
    say(`  ms: ${short(times)}, all ${Object.values(times).reduce((a, b) => a + b, 0)}`)
    // Asked for the fonts, the engine asks for the document once more.
    await drawing.fonts()
    say(`  after the fonts were read, otherwise: ${same(worn, await drawing.run(wears)).length} cells`)
    await writeFile(join(out, `${name}.json`), JSON.stringify({ frame: nameOf(frame), at, rows, spans, times }, null, 1))
    return { at, composed }
  } finally { await drawing.close() }
}

let one, other
await part('the set in one look, at 1440', async () => { one = await sheet('sheet-a', 'look-a', '1440', false) }, 300_000)
await part('the same in another look', async () => { other = await sheet('sheet-b', 'look-b', '1440', false) }, 300_000)
if (one && other) await part('are the cells of both at the same places', async () => {
  const key = p => `${p.row} ${p.cell}`, there = new Map(other.at.map(p => [key(p), p])), moved = one.at.flatMap(p => { const o = there.get(key(p)); return !o ? [`${key(p)} is in one alone`] : o.x === p.x && o.y === p.y ? [] : [`${key(p)}: ${p.x},${p.y} and ${o.x},${o.y}`] })
  say(`  ${one.at.length} cells and ${other.at.length}; not at the same place: ${moved.length}\n    ${moved.slice(0, 30).join('\n    ')}`)
})
await part('in the dark', () => sheet('sheet-a-dark', 'look-a', '1440 dark', false), 300_000)
await part('at 390', () => sheet('sheet-a-390', 'look-a', '390', false), 300_000)
await part('with parts that lack something', () => sheet('sheet-odd', 'look-a', '1440', true), 300_000)
await eyes.close()

// SMuFL symbols use the Bravura face supplied by the Dashboard's score view.
// Its em spans four spaces. Lines, stems and hit targets stay in SVG units.
import { alike, fretAt, octaveY, sameFrame, signOf, signX, staffSpace, staffY, stringY, turnX, xAt } from './score-layout.mjs'
import { attackDynamic } from '../studio-dynamics.mjs'
import { keyLabel } from './key-signature.mjs'

const headWidth = staffSpace * 1.16, stemLength = staffSpace * 3.3
const beamWidth = 4.5, beamGap = 7
const cymbals = new Set([42, 44, 46, 49, 51, 52, 53, 55, 57, 59])
function svg(parent, tag, attrs, text) {
  const node = document.createElementNS('http://www.w3.org/2000/svg', tag)
  for (const [key, value] of Object.entries(attrs)) node.setAttribute(key, String(value))
  if (text !== undefined) node.textContent = String(text)
  parent.append(node)
  return node
}
const group = (parent, name) => svg(parent, 'g', { class: name })
const line = (parent, x1, y1, x2, y2, width = 1) => svg(parent, 'line', { x1, y1, x2, y2, stroke: 'currentColor', 'stroke-width': width })
const box = (parent, x, y, width, height, name, rx = 0) => svg(parent, 'rect', { x, y, width, height, class: name, rx })
const label = (parent, x, y, text, name = 'ms-sheet-label') => svg(parent, 'text', { x, y, class: name, 'text-anchor': 'middle' }, text)
const glyph = (parent, x, y, symbol) => label(parent, x, y, symbol, 'ms-sheet-glyph')
const meterText = value => Array.from(String(value), digit => String.fromCodePoint(0xe080 + Number(digit))).join('')
const meterX = bar => bar.left + bar.keySpace + bar.meterSpace / 2
const flags = value => Math.max(0, Math.log2(value.denominator) - 2)
function flag(parent, x, y, value, up) {
  if (!flags(value)) return
  const sign = String.fromCodePoint(0xe240 + 2 * (flags(value) - 1) + Number(!up))
  glyph(parent, x, y, sign).setAttribute('text-anchor', 'start')
}
function dots(parent, x, y, value) {
  for (let i = 0; i < value.dots; i++) svg(parent, 'circle', { cx: x + 11 + i * 5, cy: y, r: 1.65 })
}
function markTime(parent, x, y, value) {
  if (value.triplet) label(parent, x, y, '3', 'ms-sheet-tuplet')
  if (value.exactTicks) label(parent, x, y, value.ticks + 't', 'ms-sheet-fine')
}
function arc(parent, x, y, right, side, end = y) {
  const bend = side * Math.min(staffSpace, (right - x) / 3)
  const cx = (x + right) / 2, cy = (y + end) / 2 + bend
  svg(parent, 'path', { d: 'M' + x + ' ' + y + 'Q' + cx + ' ' + cy + ' ' + right + ' ' + end +
    'Q' + cx + ' ' + (cy + side * 3) + ' ' + x + ' ' + y })
}
// A slide or a hammer up to this note. Its half before a bar line belongs to the bar
// there, so that each bar can be drawn alone. `at` gives the height of a degree.
const slant = 3
function joinTo(parent, bar, { note, from }, right, end, at, tab) {
  if (!from) return
  const within = from.note.tick + from.note.duration > bar.startTick
  const up = note.pitch > from.note.pitch ? 1 : -1, start = at(from.degree)
  const origin = bar.columns.findLast(({ tick, heads }) => tick < note.tick && heads.some(head => head.note === from.note))
  const x = within && origin ? xAt(bar, origin.tick) + 9 + (tab ? 0 : origin.heads.find(head => head.note === from.note).dots * 5)
    : bar.left + bar.signature + 2
  const y = within && origin ? start : (start + end) / 2
  joinInk(parent, from.kind, up, x, y, right, end, tab, !within || !origin)
}
function joinFrom(parent, bar, { note, to }, left, start, at, tab) {
  if (!to) return
  if (!to.note) {
    // Nothing follows on this string yet.
    if (tab) joinInk(parent, to.kind, 1, left, start, left + 9, start, tab, true)
    return
  }
  if (to.note.tick < bar.endTick) return
  const up = to.note.pitch > note.pitch ? 1 : -1
  joinInk(parent, to.kind, up, left, start, bar.right - 2, (start + at(to.degree)) / 2, tab, false)
}
function joinInk(parent, kind, up, x, y, right, end, tab, isRest) {
  const ink = group(parent, 'ms-sheet-join')
  ink.dataset.join = kind
  if (kind === 'slide') return void line(ink, x, y + (tab ? up * slant : 0), right, end - (tab ? up * slant : 0), 1.4)
  arc(ink, x, y - 7, right, -1, end - 7)
  if (tab && !isRest) label(ink, (x + right) / 2, y - 13, up > 0 ? 'H' : 'P', 'ms-sheet-fine')
}
const joinNames = { slide: '슬라이드', hammer: '해머온·풀오프' }
function noteTarget(parent, { note, name, to }, state, part, x, y, detail, members = [note]) {
  const target = group(parent, 'ms-sheet-note')
  state.targets.push({ target, members })
  target.dataset.noteId = note.id
  target.dataset.part = part
  const title = name + ' · ' + detail + note.duration + ' ticks' + (to ? ' · ' + joinNames[to.kind] : '')
  svg(target, 'title', {}, title)
  target.setAttribute('aria-label', title)
  box(target, x - 10, y - 8, 20, 16, 'ms-sheet-hit', 4)
  return target
}

function staffHead(parent, page, state, bar, row, x, head, up) {
  const { degree, note, offset } = head, y = staffY(row, degree)
  const left = x + headWidth * offset
  const target = noteTarget(parent, head, state, 'staff', left, y, '')
  // Ledger lines are every other position from each outer line.
  const direction = degree < 0 ? -1 : 1
  for (let at = degree < 0 ? -2 : 10; direction * (degree - at) >= 0; at += direction * 2) {
    const ruled = staffY(row, at)
    line(target, left - 10, ruled, left + 10, ruled, 1.25)
  }
  if (head.sign) glyph(target, x - 15 - head.column * staffSpace, y, head.sign)
  const symbol = head.denominator === 1 ? '\ue0a2' : head.denominator === 2 ? '\ue0a3' : '\ue0a4'
  if (page.clef.drum && cymbals.has(note.pitch)) {
    line(target, left - 5, y - 5, left + 5, y + 5, 2)
    line(target, left - 5, y + 5, left + 5, y - 5, 2)
  } else glyph(target, left, y, symbol)
  dots(target, left, y - (degree % 2 ? 0 : staffSpace / 2), head)
  const side = up ? 1 : -1, tieY = y + side * 7
  if (head.incoming && bar.startTick === head.tick) arc(target, bar.left + bar.signature + 2, tieY, left - 7, side)
  if (head.outgoing) arc(target, left + 7, tieY, xAt(bar, head.tick + head.ticks) - 6, side)
  const at = degree => staffY(row, degree)
  joinTo(target, bar, head, left - (head.sign ? 21 + head.column * staffSpace : 8), y, at)
  joinFrom(target, bar, head, left + 8 + head.dots * 5, y, at)
}

function tabHeads(parent, page, state, bar, row, column, x) {
  let missing = 0
  for (const head of column.heads) {
    const finger = page.fingers.get(head.note.id)
    const y = finger ? stringY(row, finger.string) : row.tabBottom + 19 * ++missing
    const detail = finger ? finger.string + '번 줄 ' + finger.fret + '프렛 · ' : '지판 범위 밖이거나 줄이 겹칩니다 · '
    const target = noteTarget(parent, head, state, 'tab', x, y, detail)
    if (!finger) {
      label(target, x, y + 4, head.name, 'ms-sheet-unplaced')
      continue
    }
    const text = head.incoming ? '(' + finger.fret + ')' : finger.fret
    label(target, x, y + 4.5, text, 'ms-sheet-number')
    if (!page.staff && head.outgoing) arc(target, x + 7, y + 3, xAt(bar, column.tick + head.ticks) - 6, 1)
    joinTo(target, bar, head, x - 9, y, () => y, true)
    joinFrom(target, bar, head, x + 9, y, () => y, true)
  }
}

// Notes sharing an onset and duration also share a stem. A beam stays
// inside its beat (a dotted beat for compound meters) and stops at a rest.
function stems(bar, row, song) {
  const { numerator, denominator } = bar.meter
  const beat = song.ppq * 4 / denominator * (numerator > 3 && numerator % 3 === 0 ? 3 : 1)
  const groups = []
  for (const column of bar.columns) {
    const byLength = new Map()
    for (const head of column.heads) {
      if (!byLength.has(head.ticks)) byLength.set(head.ticks, [])
      byLength.get(head.ticks).push(head)
    }
    for (const heads of byLength.values()) {
      const x = xAt(bar, column.tick)
      const high = staffY(row, heads[0].degree), low = staffY(row, heads.at(-1).degree)
      const part = { x, high, low, tick: column.tick, heads, value: heads[0] }
      const beam = Math.floor((column.tick - bar.startTick) / beat)
      const previous = groups.at(-1)
      if (byLength.size === 1 && flags(part.value) && previous?.beam === beam && previous.end === part.tick) {
        previous.stems.push(part)
        previous.end = part.tick + part.value.ticks
      } else groups.push({ stems: [part], beam: byLength.size === 1 && flags(part.value) ? beam : null, end: part.tick + part.value.ticks })
    }
  }
  return groups
}

function staffNotes(parent, page, state, bar, row) {
  for (const group of stems(bar, row, state.song)) {
    const high = Math.min(...group.stems.map(stem => stem.high)), low = Math.max(...group.stems.map(stem => stem.low))
    const up = (high + low) / 2 > staffY(row, 4), side = up ? -1 : 1
    const xOf = stem => {
      const offsets = stem.heads.map(head => head.offset)
      const shared = up ? Math.min(...offsets) : Math.max(...offsets)
      return stem.x + shared * headWidth - side * (headWidth / 2 - 0.6)
    }
    const y = (up ? high : low) + side * stemLength
    for (const [i, stem] of group.stems.entries()) {
      const { x, tick, heads, value } = stem
      const ink = groupNode(parent, heads, state)
      for (const head of heads) staffHead(parent, page, state, bar, row, x, { ...head, tick }, up)
      if (value.denominator > 1) {
        line(ink, xOf(stem), up ? stem.low : stem.high, xOf(stem), y, 1.4)
        const next = group.stems[i + 1], prev = group.stems[i - 1]
        if (group.stems.length === 1) flag(ink, xOf(stem), y, value, up)
        else for (let level = 0; level < flags(value); level++) {
          const at = y - side * (level * beamGap + beamWidth / 2)
          if (next && flags(next.value) > level) line(ink, xOf(stem) - 0.7, at, xOf(next) + 0.7, at, beamWidth)
          else if (!prev || flags(prev.value) <= level) line(ink, xOf(stem), at, xOf(stem) + (prev ? -9 : 9), at, beamWidth)
        }
      }
      const triplet = group.stems.length === 3 && group.stems.every(part => part.value.triplet && part.value.ticks === value.ticks)
      if (!triplet || i === 1) markTime(ink, x, y + (up ? -4 : 12), value)
    }
  }
}

function groupNode(parent, heads, state) {
  const target = group(parent, '')
  state.targets.push({ target, members: heads.map(head => head.note), all: true })
  return target
}

function rowRules(parent, row, page, instrument) {
  const rules = group(parent, 'ms-sheet-rules'), left = row.left
  if (page.compact) {
    line(rules, left, row.top + 42, left, row.bottom - 19)
    return rules
  }
  const right = row.bars.at(-1).right
  if (page.staff) {
    for (let degree = 0; degree <= 8; degree += 2) line(rules, left, staffY(row, degree), right, staffY(row, degree))
    glyph(rules, left + 17, staffY(row, page.clef.line), page.clef.glyph)
  }
  if (page.tab) {
    instrument.tuning.forEach((_, index) => line(rules, left, stringY(row, index + 1), right, stringY(row, index + 1)))
    const center = (row.tabTop + row.tabBottom) / 2
    for (const [index, letter] of [...'TAB'].entries()) label(rules, left + 17, center + (index - 1) * 13 + 5, letter, 'ms-sheet-tab')
  }
  line(rules, left, page.staff ? staffY(row, 8) : row.tabTop, left, page.tab ? row.tabBottom : row.bottomLine, 1.4)
  return rules
}

function barRules(parent, row, page, bar) {
  if (page.staff) line(parent, bar.right, staffY(row, 8), bar.right, row.bottomLine, 1.4)
  if (page.tab) line(parent, bar.right, row.tabTop, bar.right, row.tabBottom, 1.4)
  if (page.staff && !page.clef.drum) {
    const sign = (x, { degree, alter }) => {
      glyph(parent, x, staffY(row, degree + page.clef.keyShift), signOf(alter)).dataset.keySign = alter
    }
    bar.keySigns.forEach((each, i) => sign(signX(bar, i), each))
    for (const turn of bar.turns) turn.signs.forEach((each, i) => sign(turnX(bar, turn, i), each))
  }
  if (bar.meterSpace) {
    const center = page.staff ? staffY(row, 4) : (row.tabTop + row.tabBottom) / 2, x = meterX(bar)
    glyph(parent, x, center - staffSpace, meterText(bar.meter.numerator))
    glyph(parent, x, center + staffSpace, meterText(bar.meter.denominator))
  }
}

function compactBarRules(parent, row, compact, bar, carry) {
  const base = row.bottomLine
  line(group(parent, 'ms-sheet-rules'), bar.right, row.top + 42, bar.right, row.bottom - 19)
  if (bar.meterSpace) {
    const x = meterX(bar)
    glyph(parent, x, base - staffSpace, meterText(bar.meter.numerator))
    glyph(parent, x, base + staffSpace, meterText(bar.meter.denominator))
  }
  if (compact.part === 'slash') return
  for (const column of bar.columns) {
    const key = compact.keyAt(column.tick)
    // Each layout makes its own key objects, so a bar kept from the one before is compared by what the key is.
    const written = key && key.tonic + ' ' + key.scale
    if (written === carry.key) continue
    carry.key = written
    const name = key ? '1=' + key.tonic + (key.scale === 'minor' ? 'm' : '') : '1=?'
    const x = column.tick === bar.startTick ? bar.left + 6 : xAt(bar, column.tick) - 8
    label(parent, x, row.top + 35, name, 'ms-sheet-fine').setAttribute('text-anchor', 'start')
  }
}

function compactTie(target, bar, column, x, y, value) {
  if (value.incoming && column.tick === bar.startTick) arc(target, bar.left + bar.signature + 2, y, x - 7, 1)
  if (value.outgoing) arc(target, x + 7, y, xAt(bar, column.tick + value.ticks) - 6, 1)
}

function numberedColumn(sheet, row, state, bar, column, x) {
  const base = row.bottomLine
  const rhythm = column.heads.find(head => head.ticks > 0) ?? column.heads[0] ?? column.rest
  for (const head of column.heads) {
    const { value, rise } = head.number
    const y = base - rise
    const digit = value ? String(value.number) : '?'
    const target = noteTarget(sheet, head, state, 'numbered', x, y, digit + ' · ')
    label(target, x, y + 6, digit, 'ms-sheet-degree')
    if (value?.diff) {
      const sign = value.diff < 0 ? '♭' : '♯'
      label(target, x - 7, y + 2, sign.repeat(Math.abs(value.diff)), 'ms-sheet-alter').setAttribute('text-anchor', 'end')
    }
    const shift = value?.shift ?? 0
    for (let i = 0; i < Math.abs(shift); i++)
      svg(target, 'circle', { cx: x, cy: y + octaveY(i, Math.sign(shift) * -1), r: 1.65 })
    compactTie(target, bar, column, x, y + 7, head)
  }
  if (!column.heads.length) label(sheet, x, base + 6, '0', 'ms-sheet-degree')
  const quarters = rhythm.ticks / state.song.ppq
  const under = base + 11 + (column.lower ?? 0)
  for (let i = 0; i < flags(rhythm); i++) line(sheet, x - 8, under + i * 4, x + 8, under + i * 4, 1.4)
  let at = x
  if (!rhythm.exactTicks) {
    for (let i = 1; i < Math.floor(quarters); i++) {
      at = xAt(bar, column.tick + i * state.song.ppq)
      line(sheet, at - 6, base, at + 6, base, 1.8)
    }
  }
  if (rhythm.denominator >= 4) dots(sheet, x, base, rhythm)
  else if (quarters % 1 === 0.5) dots(sheet, at, base, { dots: 1 })
  markTime(sheet, x, base - column.rise - 19, rhythm)
}

function slashColumn(sheet, row, state, compact, bar, column, x) {
  const y = row.bottomLine
  const members = compact.groups.get(column.tick)
  const head = column.heads.find(h => h.note === members[0])
  const target = noteTarget(sheet, head, state, 'slash', x, y, members.length + '음 · ', members)
  target.dataset.onset = column.tick
  svg(target, 'path', { d: 'M' + (x - 8) + ' ' + (y + 6) + 'l12 -15h4l-12 15Z',
    fill: head.denominator > 2 ? 'currentColor' : 'none', stroke: 'currentColor', 'stroke-width': 1.4 })
  if (head.denominator > 1) {
    line(target, x + 7, y - 7, x + 7, y - stemLength, 1.4)
    flag(target, x + 7, y - stemLength, head, true)
  }
  dots(target, x, y, head)
  markTime(target, x, y - stemLength - 4, head)
  compactTie(target, bar, column, x, y + 9, head)
}

// What is behind the lines of one bar: its number, its chords and the mark of a selection.
function paintBlock(parent, row, bar, state) {
  const block = group(parent, 'ms-sheet-bar')
  block.dataset.bar = bar.bar
  box(block, bar.left, row.top, bar.right - bar.left, row.bottom - row.top, 'ms-sheet-range', 4)
  label(block, bar.left + 11, row.top + 13, bar.bar, 'ms-sheet-bar-number')
  for (const section of bar.harmony) {
    const x = section.startTick <= bar.startTick ? bar.left + 28 : xAt(bar, section.startTick)
    const heading = [section.label, section.chord, keyLabel(section)].filter(Boolean).join(' · ')
    const text = label(block, x, row.top + 13, heading, 'ms-sheet-harmony')
    text.setAttribute('text-anchor', 'start')
    const room = Math.min(bar.right, xAt(bar, section.endTick)) - x - 6
    if (room > 0 && heading.length * 8 > room) {
      text.setAttribute('textLength', room)
      text.setAttribute('lengthAdjust', 'spacingAndGlyphs')
    }
  }
  const beat = state.song.ppq * 4 / bar.meter.denominator
  for (let i = 1; i < bar.meter.numerator && bar.startTick + beat * i < bar.endTick; i++) {
    const x = xAt(bar, bar.startTick + beat * i)
    line(block, x, row.top + 18, x, row.top + 22)
  }
  return block
}

// What stands on the lines of one bar. `carry` holds what the bars before it in the row
// have said and this one need not repeat: the dynamic, and the key of a numbered score.
function paintBar(parent, row, page, bar, state, carry) {
  const ink = group(parent, '')
  if (page.compact) compactBarRules(ink, row, page.compact, bar, carry)
  else barRules(ink, row, page, bar)
  if (page.staff) staffNotes(ink, page, state, bar, row)
  for (const column of bar.columns) {
    const x = xAt(bar, column.tick)
    const marking = attackDynamic(column.heads.map(head => head.note), column.tick)
    if (marking && marking !== carry.dynamic) {
      label(ink, x, row.bottom - 7, marking.mark, 'ms-sheet-dynamic')
      carry.dynamic = marking
    }
    if (page.compact?.part === 'numbered') {
      numberedColumn(ink, row, state, bar, column, x)
      continue
    }
    if (page.compact?.part === 'slash' && column.heads.length)
      slashColumn(ink, row, state, page.compact, bar, column, x)
    if (column.rest) {
      const { rest } = column
      const center = rest.fullBar ? (bar.left + bar.signature + bar.right) / 2
        : column.heads.length ? (x + xAt(bar, column.tick + rest.ticks)) / 2 : x
      const y = page.compact ? row.bottomLine : page.staff ? staffY(row, rest.denominator === 1 ? 6 : 4) : row.tabTop - 18
      const glyphCode = 0xe4e3 + Math.log2(rest.denominator)
      glyph(ink, center, y, String.fromCodePoint(glyphCode))
      dots(ink, center, y - staffSpace / 2, rest)
      markTime(ink, center, y - 23, rest)
    }
    if (!page.tab || !column.heads.length) continue
    tabHeads(ink, page, state, bar, row, column, x)
    if (!page.staff) {
      const head = column.heads.find(h => h.ticks > 0) ?? column.heads[0], y = row.tabTop - 12
      glyph(ink, x, y, head.denominator === 1 ? '\ue0a2' : head.denominator === 2 ? '\ue0a3' : '\ue0a4')
      if (head.denominator > 1) {
        line(ink, x + 5, y, x + 5, y - 24, 1.3)
        flag(ink, x + 5, y - 24, head, true)
      }
      dots(ink, x, y, head)
      markTime(ink, x, y - 26, head)
    }
  }
  return ink
}

// Over a row that was drawn before in the same frame, only the bars that differ are drawn.
// The layout hands on the very object of a bar that still looks the same.
function paintSystem(node, row, page, source, before) {
  const carry = {}
  const { clef } = page, rules = before?.clef === clef ? before.rules : rowRules(node, row, page, source.instrument)
  if (before && before.rules !== rules) before.rules.replaceWith(rules)
  const parts = row.bars.map((bar, i) => {
    const enters = { ...carry }, old = before?.parts[i]
    if (old?.bar === bar && alike(old.enters, enters)) {
      Object.assign(carry, old.leaves)
      return old
    }
    const targets = [], state = { ...source, targets }
    const block = paintBlock(node, row, bar, state), ink = paintBar(node, row, page, bar, state, carry)
    if (old) {
      old.block.replaceWith(block)
      old.ink.replaceWith(ink)
    } else rules.before(block)
    return { bar, block, ink, targets, enters, leaves: { ...carry } }
  })
  return { node, row, clef, rules, parts }
}

export function paintScore(root, page, state) {
  const sheet = svg(root, 'svg', { width: page.width * state.scale, height: page.height * state.scale,
    viewBox: '0 0 ' + page.width + ' ' + page.height, class: 'ms-sheet' })
  const systems = new Map(), music = group(sheet, 'ms-sheet-systems')
  const markers = group(sheet, 'ms-sheet-markers')
  const head = line(markers, 0, 0, 0, 0, 1.8)
  head.classList.add('ms-sheet-playhead')
  const cursor = group(markers, 'ms-sheet-entry')
  const reach = group(sheet, 'ms-sheet-length')
  let activeRange, picked = new Set()
  function markBars({ parts }, range) {
    for (const { bar, block } of parts)
      block.classList.toggle('is-selected', !!range && range.startTick < bar.endTick && range.endTick > bar.startTick)
  }
  function highlight(range) {
    if (range?.startTick === activeRange?.startTick && range?.endTick === activeRange?.endTick) return
    activeRange = range
    for (const system of systems.values()) markBars(system, range)
  }
  // A slash names an entire chord. A shared stem belongs to the selection
  // only when every head that uses it was selected.
  const selected = note => picked.has(note.id)
  function mark({ target, members, all }) {
    target.classList.toggle('is-picked', all ? members.every(selected) : members.some(selected))
  }
  function pick(next) {
    if (next === picked) return
    const previous = picked
    picked = next
    const changed = new Set()
    for (const id of previous) if (!next.has(id)) changed.add(id)
    for (const id of next) if (!previous.has(id)) changed.add(id)
    if (!changed.size) return
    for (const { byNote, targets } of systems.values()) {
      // Selecting a whole song should cost at most one pass per visible row.
      if (changed.size >= byNote.size) {
        for (const target of targets) mark(target)
      } else {
        const affected = new Set()
        for (const id of changed) for (const target of byNote.get(id) ?? []) affected.add(target)
        for (const target of affected) mark(target)
      }
    }
  }
  // Index the mounted system only. Scrolling it away drops its DOM
  // references, and continuations on other systems remain independent.
  function mount(system) {
    const byNote = new Map(), targets = system.parts.flatMap(part => part.targets)
    for (const target of targets) {
      for (const { id } of target.members) {
        const matches = byNote.get(id)
        if (matches) matches.push(target)
        else byNote.set(id, [target])
      }
      if (picked.size) mark(target)
    }
    if (activeRange) markBars(system, activeRange)
    systems.set(system.row.top, { ...system, targets, byNote })
  }
  // A scroll changes only which systems are mounted. In particular a
  // pointer can still be down on a head when another page comes into view.
  function viewport(next, selection) {
    page = next
    const rows = new Map(page.rows.map(row => [row.top, row]))
    for (const [top, system] of systems) if (!rows.has(top) || !sameFrame(rows.get(top), system.row)) {
      system.node.remove()
      systems.delete(top)
    }
    pick(selection.picked)
    highlight(selection.range)
    let previous
    for (const row of page.rows) {
      const drawn = systems.get(row.top)
      if (drawn && drawn.row !== row) mount(paintSystem(drawn.node, row, page, state, drawn))
      else if (!drawn) {
        const before = previous ? previous.nextElementSibling : music.firstElementChild
        const node = group(music, 'ms-sheet-system')
        if (before) music.insertBefore(node, before)
        mount(paintSystem(node, row, page, state))
      }
      previous = systems.get(row.top).node
    }
  }
  viewport(page, state)
  // After an edit only the bars that look different are drawn again.
  function update(next, source) {
    state = source
    sheet.setAttribute('width', next.width * state.scale)
    sheet.setAttribute('height', next.height * state.scale)
    sheet.setAttribute('viewBox', '0 0 ' + next.width + ' ' + next.height)
    viewport(next, source)
  }
  function showEntry(entry, finger) {
    if (cursor.firstChild) cursor.replaceChildren()
    if (!entry) return
    const { tick, pitch } = entry
    const { row, bar } = atTick(page, tick) ?? {}
    if (!row) return
    const x = xAt(bar, tick), { degree, name } = page.written(entry)
    if (page.staff) {
      const y = staffY(row, degree)
      box(cursor, x - 9, y - 8, 18, 16, 'ms-sheet-cell', 3)
    }
    if (page.compact) {
      box(cursor, x - 10, row.bottomLine - 10, 20, 20, 'ms-sheet-cell', 3)
      const degree = page.compact.keyAt?.(tick)?.describe(pitch)
      const digit = degree ? (degree.diff < 0 ? '♭' : '♯').repeat(Math.abs(degree.diff)) + degree.number
        : page.compact.part === 'slash' ? '╱' : '?'
      label(cursor, x, row.bottomLine + 5, digit, 'ms-sheet-entry-name')
    }
    label(cursor, x, row.top + 26, name, 'ms-sheet-entry-name')
    if (page.tab && finger) {
      const y = stringY(row, finger)
      const fret = fretAt(state.instrument, finger, pitch)
      box(cursor, x - 11, y - 8, 22, 16, 'ms-sheet-cell', 3)
      if (fret !== null) label(cursor, x, y + 4.5, fret, 'ms-sheet-entry-name')
    }
  }
  // How long the last picked note lasts, along every system it goes over. Its
  // far end is a grip that the pointer can pull.
  function showLength(shown) {
    if (reach.firstChild) reach.replaceChildren()
    if (!shown) return
    const { from, until, lineOf, text } = shown
    for (const row of page.rows) {
      const start = Math.max(from, row.bars[0].startTick), end = Math.min(until, row.bars.at(-1).endTick)
      if (start >= end) continue
      const first = row.bars.find(bar => start < bar.endTick), last = row.bars.find(bar => end <= bar.endTick)
      if (!first || !last) continue
      const y = lineOf(row), left = xAt(first, start) + (start === from ? 10 : 0)
      const right = Math.max(left + 6, xAt(last, end) - (end === until ? 9 : 0))
      line(reach, left, y, right, y, 3)
      if (end !== until) continue
      const grip = group(reach, 'ms-sheet-grip')
      grip.dataset.grip = ''
      svg(grip, 'title', {}, '끌어서 길이 바꾸기')
      box(grip, right - 7, y - 11, 15, 22, 'ms-sheet-hit', 4)
      box(grip, right - 2, y - 8, 5, 16, 'ms-sheet-grip-bar', 2)
      if (text) label(reach, right, y - 14, text, 'ms-sheet-entry-name')
    }
  }
  return { head, highlight, pick, showEntry, showLength, update, viewport }
}

export function atTick(page, tick) {
  for (const row of page.rows) {
    const bar = row.bars.find(b => b.startTick <= tick && tick < b.endTick)
    if (bar) return { row, bar }
  }
  return null
}

// The score is a view of sounding notes. A head on each side of a bar
// line, the TAB number and the note in the roll all address the same ID.
import { rhythmTicks } from './piano-roll.mjs'
import { accidentalsFor, drumChannel } from './harmony.mjs'
import { activeKeys, numberedKeys } from './score-numbered.mjs'
import { alteration, fifthsOf, signsFor } from './key-signature.mjs'
export { fingersFor, fretAt } from './score-fingering.mjs'

export const staffSpace = 10, stringSpace = 16
const margin = 14, clefSpace = 38, noteSpace = 26
const widthOfQuarter = 60, minBarWidth = 144
// A bar is as wide as so many steps. An accidental or two more then stay within its width,
// and the other bars of the row stand still while a note is edited.
const barWidthStep = 40
const cap = (value, low, high) => Math.max(low, Math.min(value, high))
const endOf = note => note.tick + note.duration
const visibleIn = (note, from, until) => note.tick < until && (note.tick >= from || endOf(note) > from)

// Degrees count lines and spaces from the bottom line. The little 8 below
// the guitar/bass clef lets the written pitch be an octave above the sound.
// These are the sounding MIDI keys for E4, E3, G2 and G1. A key signature
// stands `keyShift` steps from where a treble staff has it.
const clefs = {
  treble: { glyph: '\ue050', line: 2, base: 64, keyShift: 0 },
  treble8: { glyph: '\ue052', line: 2, base: 52, keyShift: 0 },
  bass: { glyph: '\ue062', line: 6, base: 43, keyShift: -2 },
  bass8: { glyph: '\ue064', line: 6, base: 31, keyShift: -2 },
}
// Kick, snare, toms and cymbals have separate positions. Keep all other
// drum keys reachable, too, without spelling a percussion key as a pitch.
const kit = [44, 35, 36, 41, 43, 45, 38, 47, 50, 51, 42, 46, 49, 37, 39, 40, 48]
const pedal = -1
const percussion = { glyph: '\ue069', line: 4, drum: true }
const natural = [0, 2, 4, 5, 7, 9, 11]
const rank = pitch => Math.floor(pitch / 12) * 7 + natural.findLastIndex(key => key <= (pitch % 12 + 12) % 12)
export function degreeOf(clef, pitch) {
  if (!clef.drum) return rank(pitch) - rank(clef.base)
  const index = kit.indexOf(pitch)
  return index < 0 ? pitch < 35 ? pitch - 35 + pedal : pitch - 52 + kit.length + pedal : index + pedal
}
export function pitchAt(clef, degree) {
  if (clef.drum) {
    const index = degree - pedal
    return cap(kit[index] ?? (index < 0 ? 35 + index : 52 + index - kit.length), 0, 127)
  }
  const index = degree + rank(clef.base)
  return cap(12 * Math.floor(index / 7) + natural[(index % 7 + 7) % 7], 0, 127)
}

const letterOf = steps => 'CDEFGAB'[(steps % 7 + 7) % 7]
const signs = new Map([[-2, '\ue264'], [-1, '\ue260'], [0, '\ue261'], [1, '\ue262'], [2, '\ue263']])
export const signOf = alter => signs.get(alter) ?? signs.get(Math.sign(alter)).repeat(Math.abs(alter))
function spelling(clef, keyAt) {
  const choices = new Map()
  return ({ tick, pitch }) => {
    if (clef.drum) return { degree: degreeOf(clef, pitch), name: 'MIDI ' + pitch }
    const key = keyAt(tick)
    if (key && !choices.has(key)) choices.set(key, accidentalsFor({ chord: null, ...key }))
    const alter = choices.get(key)?.get(pitch % 12) ?? pitch - pitchAt(clef, degreeOf(clef, pitch))
    const written = pitch - alter, degree = degreeOf(clef, written)
    const name = letterOf(rank(written)) + (alter < 0 ? '♭' : '♯').repeat(Math.abs(alter)) + (Math.floor(written / 12) - 1)
    return { degree, alter, name }
  }
}

const whole = { denominator: 1, dots: 0 }
function rhythmTable(ppq) {
  const table = new Map()
  for (const denominator of [1, 2, 4, 8, 16, 32, 64]) {
    for (const [dots, feel] of ['straight', 'dotted', 'double-dotted', 'triplet'].entries()) {
      const ticks = rhythmTicks(ppq, denominator, feel)
      if (ticks) table.set(ticks, { denominator, dots: feel === 'triplet' ? 0 : dots, triplet: feel === 'triplet' })
    }
  }
  return table
}

// Prefer one written value. Otherwise split a binary sum into tied values.
// A human performance can be off the notation grid. Preserve its actual
// tick length there and mark it in the score instead of quantizing on read.
function rhythmOf(table, ticks) {
  if (table.has(ticks)) return [{ ticks, ...table.get(ticks) }]
  const pieces = []
  let rest = ticks
  for (const [length, value] of table) {
    if (value.triplet || value.dots || rest < length) continue
    while (rest >= length) {
      pieces.push({ ticks: length, ...value })
      rest -= length
    }
  }
  return rest === 0 && pieces.length ? pieces : [{ ticks, exactTicks: true, denominator: 4, dots: 0 }]
}

// TAB alone has one rhythm stem for all strings. Split at every change
// of sounding notes so a held fret can continue under the next attack.
function tabIntervals(bar, notes) {
  const points = new Set([bar.startTick, bar.endTick])
  for (const note of notes) {
    points.add(Math.max(bar.startTick, note.tick))
    points.add(Math.min(endOf(note), bar.endTick))
  }
  const ticks = [...points].sort((a, b) => a - b)
  return new Map(ticks.slice(1).map((end, i) => [ticks[i], end]))
}

function content(bar, fifthsAt, notes, table, written, tabOnly, compact, joined) {
  const columns = new Map(), accidental = new Map()
  const next = tabOnly ? tabIntervals(bar, notes) : null
  function add(tick, item) {
    if (!columns.has(tick)) columns.set(tick, { tick, heads: [] })
    const column = columns.get(tick)
    if (item.note) column.heads.push(item)
    else column.rest = item
  }
  function silence(from, until) {
    if (until <= from) return
    if (from === bar.startTick && until === bar.endTick && compact?.part !== 'numbered') {
      add(from, { ...whole, fullBar: true })
      return
    }
    for (const piece of rhythmOf(table, until - from)) {
      add(from, piece)
      from += piece.ticks
    }
  }
  let sounded = bar.startTick
  for (const note of notes) {
    let tick = Math.max(note.tick, bar.startTick)
    const end = Math.min(endOf(note), bar.endTick)
    silence(sounded, tick)
    sounded = Math.max(sounded, end)
    // A tie keeps the spelling of the attack across a scale change.
    const position = written(note)
    // A zero-length MIDI event still gets its own selectable head.
    do {
      const until = next && tick < end ? next.get(tick) : end
      for (const piece of rhythmOf(table, until - tick)) {
        const release = tick + piece.ticks
        const incoming = tick > note.tick && !(bar.breakBefore && tick === bar.startTick)
        const outgoing = release < endOf(note) && !(bar.breakAfter && release === bar.endTick)
        const from = tick === note.tick && joined?.from(note), to = release >= endOf(note) && joined?.to(note)
        add(tick, { note, ...position, ...piece, incoming, outgoing, ...(from && { from: { ...from, degree: written(from.note).degree } }),
          ...(to && { to: { ...to, ...(to.note && { degree: written(to.note).degree }) } }) })
        tick += piece.ticks
      }
    } while (tick < end)
  }
  silence(sounded, bar.endTick)
  const ordered = [...columns.values()].sort((a, b) => a.tick - b.tick)
  let fifths = fifthsAt(bar.startTick)
  for (const column of ordered) {
    if (compact) {
      rhythmicColumn(compact, column)
      continue
    }
    // Like a bar line, a new key signature ends the accidentals before it.
    if (fifthsAt(column.tick) !== fifths) {
      fifths = fifthsAt(column.tick)
      accidental.clear()
    }
    const occupied = []
    let previous
    for (const head of column.heads.sort((a, b) => b.degree - a.degree || b.note.pitch - a.note.pitch)) {
      const { degree, alter, name } = head
      // Offset seconds sharing a stem, and stagger close accidentals.
      head.offset = previous && previous.degree - degree < 2 ? (previous.offset + 1) % 2 : 0
      previous = head
      if (alter === undefined || head.incoming) continue
      if (alter !== (accidental.get(degree) ?? alteration(fifths, name[0]))) {
        head.sign = signOf(alter)
        const place = occupied.findIndex(other => other - degree >= 6)
        head.column = place < 0 ? occupied.length : place
        occupied[head.column] = degree
        accidental.set(degree, alter)
      }
    }
    column.before = occupied.length * staffSpace
    column.after = column.heads.reduce((width, head) => Math.max(width, head.offset * staffSpace + head.dots * 5), 0)
  }
  return ordered
}

// The combined duration is split wherever a held chord gains or loses a
// voice. A slash selects the new attack, or the held group on a continuation.
const octaveSpacing = 5
export const octaveY = (index, direction) => direction * (12 + index * octaveSpacing)
function rhythmicColumn(compact, column) {
  const { heads, tick } = column
  column.before = 0
  column.after = 8
  if (compact.part === 'slash') {
    // A tie interrupted by hidden measures is still not a new attack.
    const attacks = heads.filter(h => h.note.tick === tick)
    if (heads.length) compact.groups.set(tick, (attacks.length ? attacks : heads).map(h => h.note))
    return
  }
  const key = compact.keyAt(tick)
  let rise = 0
  // Place the lowest chord member on the baseline. Leave room between
  // adjacent digits for their independent upper and lower octave dots.
  for (const [i, head] of heads.sort((a, b) => a.note.pitch - b.note.pitch).entries()) {
    const value = key?.describe(head.note.pitch)
    const up = Math.max(0, value?.shift ?? 0), down = Math.max(0, -(value?.shift ?? 0))
    if (i) rise += 24 + down * octaveSpacing
    else column.lower = down * octaveSpacing
    head.number = { value, rise }
    column.before = Math.max(column.before, 12 * Math.abs(value?.diff ?? 0))
    rise += up * octaveSpacing
  }
  column.rise = rise
}

// The keys that begin inside a bar. Each stands before the first notes that it counts
// for, or before the bar line when none are left.
const signSpace = 9, afterSigns = 6, headRoom = 10
const spaceFor = signs => signs.length ? signs.length * signSpace + afterSigns : 0
function turnsIn({ startTick, endTick }, columns, { keyTicks, fifthsAt }) {
  const byColumn = new Map(), end = { tick: endTick, before: 0 }
  for (const tick of keyTicks) if (tick > startTick && tick < endTick)
    byColumn.set(columns.find(column => column.tick >= tick) ?? end, fifthsAt(tick))
  let fifths = fifthsAt(startTick)
  return Array.from(byColumn, ([{ tick, before }, next]) => {
    const signs = next === fifths ? [] : signsFor(next, fifths)
    fifths = next
    return { tick, before, fifths, signs, space: spaceFor(signs) }
  })
}

function measure({ song, track, bars, sections = [] }, style, compact) {
  const { written, staff, fifthsAt, joined } = style
  if (!bars.length) return []
  const table = rhythmTable(song.ppq)
  const notes = track.notes.filter(note => visibleIn(note, bars[0].startTick, bars.at(-1).endTick))
    .sort((a, b) => a.tick - b.tick || a.pitch - b.pitch)
  return bars.map(bar => {
    const meter = song.meters.findLast(m => m.tick <= bar.startTick)
    const fifths = fifthsAt(bar.startTick)
    const columns = content(bar, fifthsAt, notes.filter(n => visibleIn(n, bar.startTick, bar.endTick)), table, written, !staff, compact, joined)
    const turns = turnsIn(bar, columns, style)
    const harmony = sections.filter(s => s.startTick < bar.endTick && bar.startTick < s.endTick)
    const length = bar.endTick - bar.startTick
    const density = Math.max(minBarWidth / length, widthOfQuarter / song.ppq)
    const anchors = [{ tick: bar.startTick, x: 0 }]
    let width = 0, after = 0
    for (const column of [...columns, { tick: bar.endTick, before: 0 }]) {
      if (column.tick > bar.startTick) {
        const space = turns.find(turn => turn.tick === column.tick)?.space ?? 0
        width += Math.max(noteSpace + after + space + column.before, density * (column.tick - anchors.at(-1).tick))
        anchors.push({ tick: column.tick, x: width })
      }
      after = column.after
    }
    return { ...bar, meter, fifths, lastFifths: turns.at(-1)?.fifths ?? fifths, turns, harmony, columns, anchors, lead: noteSpace + columns[0].before, width }
  })
}

// Tight onsets get extra room. The cursor and the pointer use the two
// directions of this very same piecewise-linear map.
function project(anchors, input, output, value) {
  if (value >= anchors.at(-1)[input]) return anchors.at(-1)[output]
  if (value <= anchors[0][input]) return anchors[0][output]
  let low = 0, high = anchors.length - 1
  while (high - low > 1) {
    const mid = Math.floor((low + high) / 2)
    if (anchors[mid][input] < value) low = mid
    else high = mid
  }
  const a = anchors[low], b = anchors[high]
  return a[output] + (value - a[input]) * (b[output] - a[output]) / (b[input] - a[input])
}

export const xAt = (bar, tick) => project(bar.anchors, 'tick', 'x', tick)
export const tickAt = (bar, x) => project(bar.anchors, 'x', 'tick', x)
export const staffY = (row, degree) => row.bottomLine - degree * staffSpace / 2
export const stringY = (row, string) => row.tabTop + (string - 1) * stringSpace

// How a note goes on to the next one of its string, and how it was reached. A slide or
// a hammer that nothing follows yet still shows on the note that it was put on.
function joinsOn(fretboard, ppq) {
  if (!fretboard.joins.size) return null
  const links = fretboard.links(ppq), reached = new Map()
  const notes = new Map(fretboard.track.notes.map(note => [note.id, note]))
  for (const [id, { kind, note }] of links) reached.set(note.id, { kind, note: notes.get(id) })
  return { from: note => reached.get(note.id),
    to: note => links.get(note.id) ?? (fretboard.joins.has(note.id) ? { kind: fretboard.joins.get(note.id) } : undefined) }
}

function scoreStyle(state) {
  const { profile, instrument, track, fretboard } = state
  const clef = track.channel === drumChannel ? percussion : clefs[instrument.clef]
  const keys = clef.drum ? [] : activeKeys(state.song, state.sections ?? [])
  const keyAt = tick => keys.findLast(row => row.tick <= tick)?.key
  const written = spelling(clef, keyAt)
  const compact = clef.drum ? null : profile === 'numbered' ? { part: profile, keyAt: numberedKeys(state.song, state.sections) }
    : profile === 'slash' ? { part: profile } : null
  const staff = !compact && (clef.drum || profile !== 'tab'), tab = !compact && !clef.drum && profile !== 'score'
  const fingers = tab ? fretboard.positions() : new Map()
  const fifthsAt = tick => {
    const key = staff ? keyAt(tick) : null
    return key ? fifthsOf(key) : 0
  }
  // The key signature at a tick counts for a pitch taken from a line or a space there.
  const pitchOn = (degree, tick) => cap(pitchAt(clef, degree) +
    (clef.drum ? 0 : alteration(fifthsAt(tick), letterOf(degree + rank(clef.base)))), 0, 127)
  return { clef, written, compact, staff, tab, fingers, joined: compact || clef.drum ? null : joinsOn(fretboard, state.song.ppq),
    keyTicks: staff ? keys.map(row => row.tick) : [], fifthsAt, pitchOn }
}

// What stands before the notes of a bar: a new key and a new meter, and both at the start of a row.
export const signX = (bar, index) => bar.left + 7 + index * signSpace
export const turnX = (bar, { tick, before, space }, index) =>
  xAt(bar, tick) - before - headRoom - space + signSpace / 2 + index * signSpace
export function opening(bar, before) {
  const { numerator, denominator } = bar.meter
  const keySigns = before && before.lastFifths === bar.fifths ? [] : signsFor(bar.fifths, before?.lastFifths)
  const keySpace = spaceFor(keySigns)
  // A bar that was added can state the meter again. The staff shows it once.
  const sameMeter = before?.meter.numerator === numerator && before.meter.denominator === denominator
  const meterSpace = sameMeter ? 0
    : Math.max(String(numerator).length, String(denominator).length) * 18 + 10
  return { keySigns, keySpace, meterSpace, signature: keySpace + meterSpace }
}

// Lay out the supplied bars in a single block. Print uses its own page
// breaks while the editor asks scoreLayout for the current visible blocks.
export function scorePage(state, width, style = scoreStyle(state)) {
  const { clef, written, staff, tab, fingers, pitchOn } = style
  const compact = style.compact?.part === 'slash' ? { ...style.compact, groups: new Map() } : style.compact
  const { instrument } = state
  const rows = [], available = width - margin * 2 - clefSpace
  let bars = [], occupied = 0, top = margin
  function finish() {
    const room = (Math.max(available, occupied) - occupied) / bars.length
    let x = margin + clefSpace
    let high = 8, low = 0, missing = 0, rise = 0, lower = 0
    for (const bar of bars) {
      bar.left = x
      const scale = (bar.width + room) / bar.anchors.at(-1).x
      for (const point of bar.anchors) point.x = x + bar.lead + bar.signature + point.x * scale
      bar.right = x = bar.anchors.at(-1).x
      for (const column of bar.columns) {
        if (compact) {
          rise = Math.max(rise, column.rise ?? 0)
          lower = Math.max(lower, column.lower ?? 0)
          continue
        }
        let outside = 0
        for (const head of column.heads) {
          high = Math.max(high, head.degree)
          low = Math.min(low, head.degree)
          if (!fingers.has(head.note.id)) outside++
        }
        missing = Math.max(missing, outside)
      }
      if (state.entry && state.entry.tick >= bar.startTick && state.entry.tick < bar.endTick) {
        const { degree } = written(state.entry)
        high = Math.max(high, degree)
        low = Math.min(low, degree)
      }
    }
    const bottomLine = compact ? top + 78 + rise : top + 40 + high * staffSpace / 2
    const tabTop = compact ? bottomLine + lower + 42 : staff ? staffY({ bottomLine }, low) + 50 : top + 62
    const tabBottom = tab ? tabTop + (instrument.tuning.length - 1) * stringSpace : tabTop
    const bottom = tab ? tabBottom + 19 * missing + 32 : tabTop + 10
    rows.push({ top, bottom, bottomLine, tabTop, tabBottom, bars, left: margin })
    bars = []
    occupied = 0
    top = bottom + margin
  }
  for (const bar of measure(state, style, compact)) {
    // A bar that only fits a narrow row without the step keeps its own width. Print has no row here.
    const stepped = Math.ceil((bar.lead + bar.width) / barWidthStep) * barWidthStep
    if (stepped + opening(bar).signature <= available) bar.width = stepped - bar.lead
    const next = bar.lead + bar.width
    if (bars.length && (bar.breakBefore || occupied + next + opening(bar, bars.at(-1)).signature > available)) finish()
    Object.assign(bar, opening(bar, bars.at(-1)))
    bars.push(bar)
    occupied += next + bar.signature
  }
  if (bars.length) finish()
  for (const row of rows) width = Math.max(width, row.bars.at(-1).right + margin)
  return { rows, width, height: top, clef, staff, tab, fingers, written, pitchOn, compact }
}

// Preserve the spacing of a page, but put it in the coordinate system of
// the complete song. Pointer, cursor and TAB geometry all use these rows.
function placePage(layout, dy) {
  if (!dy) return layout
  return { ...layout, rows: layout.rows.map(row => ({
    ...row, top: row.top + dy, bottom: row.bottom + dy, bottomLine: row.bottomLine + dy,
    tabTop: row.tabTop + dy, tabBottom: row.tabBottom + dy,
  })) }
}

function preceding(spans, value, field) {
  let low = 0, high = spans.length
  while (high - low > 1) {
    const mid = Math.floor((low + high) / 2)
    if (spans[mid][field] <= value) low = mid
    else high = mid
  }
  return spans[low]
}

// The lines of a row, without what stands on them.
export const sameFrame = (a, b) => a.bars.length === b.bars.length &&
  ['top', 'bottom', 'bottomLine', 'tabTop', 'tabBottom', 'left'].every(edge => a[edge] === b[edge]) &&
  a.bars.at(-1).right === b.bars.at(-1).right

// Everything but the notes and the entry that the look of a page follows from.
const settingOf = ({ song, sections, profile, track, instrument }, width) =>
  [width, song.bars, sections, profile, song.id, song.midi, song.ppq, song.meters, song.sheet?.clock, track.id, track.channel,
    instrument.clef, instrument.capo, instrument.tuning.join()]
const sameItems = (a, b) => a.length === b.length && a.every((item, i) => item === b[i])
const sameFinger = (a, b) => a === b || !!a && !!b && a.string === b.string && a.fret === b.fret
// Notes are never changed in place, so a note is compared as a whole.
export function alike(a, b) {
  if (Object.is(a, b)) return true
  if (!a || !b || typeof a !== 'object' || typeof b !== 'object' || 'pitch' in a) return false
  const keys = Object.keys(a)
  return keys.length === Object.keys(b).length && keys.every(key => alike(a[key], b[key]))
}

// All full pages between two changes of meter, sounding notes or
// key have equal dimensions. Measure one of them, then lay out its siblings
// only as they enter view. A single distant MIDI event or held chord need
// not create thousands of rest or continuation pages. An edit changes few of
// them. The others keep the size that they have in the `previous` layout, and
// the rows in view keep the row, or else each bar in it that looks the same.
export function scoreLayout(state, width, previous) {
  const { pages, track, entry } = state
  if (!pages) {
    const layout = scorePage(state, width)
    return { height: layout.height, visible: () => layout, at: () => layout }
  }
  const style = scoreStyle(state), { fingers } = style
  const setting = settingOf(state, width)
  const before = previous?.kept && sameItems(previous.kept.setting, setting) ? previous.kept : null
  const sameNotes = (a, b) => sameItems(a, b) && a.every(note => sameFinger(before.fingers.get(note.id), fingers.get(note.id)))
  const drawn = new Map([...before?.mounted.values() ?? []].flatMap(block => block.rows.map(row => [row.top, row])))
  const sameBar = (old, bar) => alike(old, bar) && bar.columns.every(column => column.heads.every(({ note }) =>
    sameFinger(before.fingers.get(note.id), fingers.get(note.id))))
  function keepRows(block) {
    if (!drawn.size) return block
    return { ...block, rows: block.rows.map(row => {
      const old = drawn.get(row.top)
      if (!old || !sameFrame(old, row)) return row
      const bars = row.bars.map((bar, i) => sameBar(old.bars[i], bar) ? old.bars[i] : bar)
      return sameItems(old.bars, bars) ? old : { ...row, bars }
    }) }
  }
  const holds = (at, { startTick }, { endTick }) => !!at && at.tick >= startTick && at.tick < endTick
  const cuts = new Set(pages.cuts)
  function isolate(tick) {
    const index = pages.indexAt(tick)
    if (index === null) return
    cuts.add(index)
    cuts.add(index + 1)
  }
  const notes = track.notes.toSorted((a, b) => a.tick - b.tick)
  for (const note of notes) {
    isolate(note.tick)
    isolate(endOf(note))
  }
  if (entry) isolate(entry.tick)
  if (style.staff && !style.clef.drum || style.compact?.part === 'numbered')
    for (const key of activeKeys(state.song, state.sections)) isolate(key.tick)

  const spans = [], sorted = [...cuts].sort((a, b) => a - b)
  let height = 0, widest = width, sounding = [], next = 0
  const mounted = new Map()
  const layout = (bars, notes) => scorePage({ ...state, bars, track: { ...track, notes } }, width, style)
  for (let i = 0; i < sorted.length - 1; i++) {
    const index = sorted[i], bars = pages.bars(index)
    const from = bars[0].startTick, until = bars.at(-1).endTick
    sounding = sounding.filter(note => endOf(note) > from)
    while (next < notes.length && notes[next].tick < until) sounding.push(notes[next++])
    // A longer score can still reuse unchanged drawn rows. Page heights,
    // however, belong to the exact bar index that was measured.
    const old = before?.pages === pages && before.spans.get(index)
    const same = old && sameNotes(old.sounding, sounding) &&
      !holds(entry, bars[0], bars.at(-1)) && !holds(before.entry, bars[0], bars.at(-1))
    const first = same ? old : layout(bars, sounding)
    // Keep the dimensions for scrolling, not every engraved column.
    spans.push({ index, top: height, height: first.height, width: first.width, sounding })
    if (!index && !same) mounted.set(index, keepRows(first))
    widest = Math.max(widest, first.width)
    height += first.height * (sorted[i + 1] - index)
  }
  function atY(y) {
    const span = preceding(spans, Math.max(0, y), 'top')
    return Math.min(pages.length - 1, span.index + Math.floor((Math.max(0, y) - span.top) / span.height))
  }
  function place(index) {
    if (mounted.has(index)) return mounted.get(index)
    const span = preceding(spans, index, 'index')
    return keepRows(placePage(layout(pages.bars(index), span.sounding), span.top + (index - span.index) * span.height))
  }
  let view, first, last, rows, compact
  function visible(top, bottom) {
    const start = atY(top - margin), end = atY(bottom + margin)
    if (first !== start || last !== end) {
      first = start
      last = end
      for (const index of mounted.keys()) if (index < first || index > last) mounted.delete(index)
      const blocks = []
      for (let i = first; i <= last; i++) {
        const block = place(i)
        mounted.set(i, block)
        blocks.push(block)
      }
      rows = blocks.flatMap(block => block.rows)
      compact = style.compact?.part === 'slash'
        ? { ...style.compact, groups: new Map(blocks.flatMap(b => [...b.compact.groups])) } : style.compact
      view = undefined
    }
    // Keep the geometry of complete pages for seeking, but engrave only
    // the systems in view and one neighbour on each side. A dense page
    // can contain a screenful of notation in every single measure.
    let from = 0, until = rows.length
    if (bottom > top) {
      while (from + 1 < until && rows[from + 1].bottom < top) from++
      while (until > from + 1 && rows[until - 2].top > bottom) until--
    }
    if (view && view.rows[0] === rows[from] && view.rows.at(-1) === rows[until - 1]) return view
    view = { ...style, compact, width: widest, height, rows: rows.slice(from, until) }
    return view
  }
  function at(tick) {
    const index = pages.indexAt(tick)
    return index === null ? null : place(index)
  }
  return { height, visible, at, kept: { setting, pages, fingers, entry, mounted, spans: new Map(spans.map(span => [span.index, span])) } }
}

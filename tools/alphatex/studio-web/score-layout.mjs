// The score is a view of sounding notes. A head on each side of a bar
// line, the TAB number and the note in the roll all address the same ID.
import { rhythmTicks } from './piano-roll.mjs'
import { accidentalsFor, drumChannel } from './harmony.mjs'
import { numberedKeys } from './score-numbered.mjs'
export { fingersFor, fretAt } from './score-fingering.mjs'

export const staffSpace = 10, stringSpace = 16
const margin = 14, clefSpace = 38, noteSpace = 26
const widthOfQuarter = 60, minBarWidth = 144
const cap = (value, low, high) => Math.max(low, Math.min(value, high))
const endOf = note => note.tick + note.duration
const visibleIn = (note, from, until) => note.tick < until && (note.tick >= from || endOf(note) > from)

// Degrees count lines and spaces from the bottom line. The little 8 below
// the guitar/bass clef lets the written pitch be an octave above the sound.
// These are the sounding MIDI keys for E4, E3, G2 and G1.
const clefs = {
  treble: { glyph: '\ue050', line: 2, base: 64 },
  treble8: { glyph: '\ue052', line: 2, base: 52 },
  bass: { glyph: '\ue062', line: 6, base: 43 },
  bass8: { glyph: '\ue064', line: 6, base: 31 },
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

const signs = new Map([[-2, '\ue264'], [-1, '\ue260'], [0, '\ue261'], [1, '\ue262'], [2, '\ue263']])
function spelling(clef, sections) {
  const choices = new Map()
  return ({ tick, pitch }) => {
    if (clef.drum) return { degree: degreeOf(clef, pitch), name: 'MIDI ' + pitch }
    const section = sections.find(s => s.startTick <= tick && tick < s.endTick)
    if (section && !choices.has(section)) choices.set(section, accidentalsFor(section))
    const alter = choices.get(section)?.get(pitch % 12) ?? pitch - pitchAt(clef, degreeOf(clef, pitch))
    const written = pitch - alter, degree = degreeOf(clef, written)
    const letter = 'CDEFGAB'[(rank(written) % 7 + 7) % 7]
    const name = letter + (alter < 0 ? '♭' : '♯').repeat(Math.abs(alter)) + (Math.floor(written / 12) - 1)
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

function content(bar, notes, table, written, tabOnly, compact) {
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
        add(tick, { note, ...position, ...piece, incoming: tick > note.tick, outgoing: tick + piece.ticks < endOf(note) })
        tick += piece.ticks
      }
    } while (tick < end)
  }
  silence(sounded, bar.endTick)
  const ordered = [...columns.values()].sort((a, b) => a.tick - b.tick)
  for (const column of ordered) {
    if (compact) {
      rhythmicColumn(compact, column)
      continue
    }
    const occupied = []
    let previous
    for (const head of column.heads.sort((a, b) => b.degree - a.degree || b.note.pitch - a.note.pitch)) {
      const { degree, alter } = head
      // Offset seconds sharing a stem, and stagger close accidentals.
      head.offset = previous && previous.degree - degree < 2 ? (previous.offset + 1) % 2 : 0
      previous = head
      if (alter === undefined || head.incoming) continue
      if (alter !== (accidental.get(degree) ?? 0)) {
        head.sign = signs.get(alter) ?? signs.get(Math.sign(alter)).repeat(Math.abs(alter))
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
    const attacks = heads.filter(h => !h.incoming)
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

function measure({ song, track, bars, sections = [] }, written, tabOnly, compact) {
  if (!bars.length) return []
  const table = rhythmTable(song.ppq)
  const notes = track.notes.filter(note => visibleIn(note, bars[0].startTick, bars.at(-1).endTick))
    .sort((a, b) => a.tick - b.tick || a.pitch - b.pitch)
  return bars.map(bar => {
    const meter = song.meters.findLast(m => m.tick <= bar.startTick)
    const columns = content(bar, notes.filter(n => visibleIn(n, bar.startTick, bar.endTick)), table, written, tabOnly, compact)
    const harmony = sections.filter(s => s.startTick < bar.endTick && bar.startTick < s.endTick)
    const length = bar.endTick - bar.startTick
    const density = Math.max(minBarWidth / length, widthOfQuarter / song.ppq)
    const anchors = [{ tick: bar.startTick, x: 0 }]
    let width = 0, after = 0
    for (const column of [...columns, { tick: bar.endTick, before: 0 }]) {
      if (column.tick > bar.startTick) {
        width += Math.max(noteSpace + after + column.before, density * (column.tick - anchors.at(-1).tick))
        anchors.push({ tick: column.tick, x: width })
      }
      after = column.after
    }
    return { ...bar, meter, harmony, columns, anchors, lead: noteSpace + columns[0].before, width }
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

export function scoreLayout(state, width) {
  const { profile, instrument, track, fretboard } = state
  const clef = track.channel === drumChannel ? percussion : clefs[instrument.clef]
  const written = spelling(clef, state.sections ?? [])
  const compact = clef.drum ? null : profile === 'numbered' ? { part: profile, keyAt: numberedKeys(state.song, state.sections) }
    : profile === 'slash' ? { part: profile, groups: new Map() } : null
  const staff = !compact && (clef.drum || profile !== 'tab'), tab = !compact && !clef.drum && profile !== 'score'
  const fingers = tab ? fretboard.positions() : new Map()
  const rows = [], available = width - margin * 2 - clefSpace
  let bars = [], occupied = 0, top = margin
  function finish() {
    const room = (Math.max(available, occupied) - occupied) / bars.length
    let x = margin + clefSpace
    let high = 8, low = 0, missing = 0, rise = 0, lower = 0
    for (const bar of bars) {
      bar.left = x
      const scale = (bar.width + room) / bar.width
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
  for (const bar of measure(state, written, !staff, compact)) {
    const next = bar.lead + bar.width
    const meterSpace = Math.max(String(bar.meter.numerator).length, String(bar.meter.denominator).length) * 18 + 10
    const changed = bar.meter !== bars.at(-1)?.meter
    if (bars.length && occupied + next + (changed ? meterSpace : 0) > available) finish()
    bar.signature = changed || !bars.length ? meterSpace : 0
    bars.push(bar)
    occupied += next + bar.signature
  }
  if (bars.length) finish()
  for (const row of rows) width = Math.max(width, row.bars.at(-1).right + margin)
  return { rows, width, height: top, clef, staff, tab, fingers, written, compact }
}

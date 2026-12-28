import { busyPitches, stepPortProblem } from './note-edits.mjs'
import { customScale, minorModes } from './scale-formula.mjs'

// The package, the Studio command and the standalone Dashboard all read the
// same choices. Spell by scale degree so that, for instance, F major has Bb.
const alphabet = ['C', 'D', 'E', 'F', 'G', 'A', 'B']
const natural = [0, 2, 4, 5, 7, 9, 11]
const octave = 12
const midiMax = 127
export const drumChannel = 9
const pc = n => (n % octave + octave) % octave
const accidental = delta => delta < 0 ? 'b'.repeat(-delta) : '#'.repeat(delta)
const tones = new Map(), degrees = new Map()
for (const [letter, pitch] of natural.entries()) {
  for (const offset of [-1, 0, 1]) {
    const suffix = accidental(offset)
    tones.set(alphabet[letter] + suffix, { letter, pitch: pc(pitch + offset), delta: offset })
    degrees.set(suffix + (letter + 1), { letter, pitch: pitch + offset })
  }
}
degrees.set('bb7', { letter: alphabet.indexOf('B'), pitch: 9 })
const pitchOrder = (a, b) => tones.get(a).pitch - tones.get(b).pitch
export const tonics = [...tones.keys()].sort(pitchOrder)
const names = ['C', 'Db', 'D', 'Eb', 'E', 'F', 'F#', 'G', 'Ab', 'A', 'Bb', 'B']
export const instrumentPitches = Object.freeze(names.map(name => name.replace('b', '♭').replace('#', '♯')))

// The track panel names the sound of written C. Split off whole octaves
// before measuring both distances in the same direction (B♭3 is −1, −2).
export function instrumentInterval(semitones) {
  if (!Number.isSafeInteger(semitones)) throw new Error('악기의 기보 이조 간격을 읽을 수 없습니다.')
  const octaves = Math.trunc(semitones / octave)
  const chromatic = semitones - octaves * octave
  const { letter } = tones.get(names[pc(chromatic)])
  return { chromatic, diatonic: chromatic < 0 ? letter - alphabet.length : letter, octaves }
}

const shape = formula => formula.split(' ').map(interval => degrees.get(interval))
const automatic = new Map([
  ['major', '1 2 3 4 5 6 7'], ['minor', '1 2 b3 4 5 b6 b7'],
  ['dorian', '1 2 b3 4 5 6 b7'], ['mixolydian', '1 2 3 4 5 6 b7'],
  ['lydian', '1 2 3 #4 5 6 7'], ['phrygian', '1 b2 b3 4 5 b6 b7'], ['locrian', '1 b2 b3 4 b5 b6 b7'],
  ['harmonic minor', '1 2 b3 4 5 b6 7'], ['melodic minor', '1 2 b3 4 5 6 7'],
  ['major pentatonic', '1 2 3 5 6'], ['minor pentatonic', '1 b3 4 5 b7'],
  ['major blues', '1 2 b3 3 5 6'], ['minor blues', '1 b3 4 b5 5 b7'],
  ['whole tone', '1 2 3 #4 #5 b7'], ['altered', '1 b2 #2 3 b5 b6 b7'],
].map(([name, formula]) => [name, shape(formula)]))
// Keep the familiar automatic choices stable. The scale finder offers
// additional modes on request, without taking over the current section.
const scales = new Map(automatic)
for (const name of ['harmonic minor', 'melodic minor']) {
  for (const [index, mode] of minorModes(automatic.get(name)).entries()) {
    // The seventh melodic minor mode already appears as "altered".
    if (name === 'melodic minor' && index + 2 === mode.length) continue
    scales.set(name + ' · ' + (index + 2), mode)
  }
}
export const scaleNames = [...scales.keys()]

const chords = new Map([
  ['', '1 3 5'], ['m', '1 b3 5'], ['maj7', '1 3 5 7'], ['m7', '1 b3 5 b7'], ['7', '1 3 5 b7'],
  ['sus2', '1 2 5'], ['sus4', '1 4 5'], ['7sus4', '1 4 5 b7'], ['dim', '1 b3 b5'], ['aug', '1 3 #5'],
  ['dim7', '1 b3 b5 bb7'], ['m7b5', '1 b3 b5 b7'], ['mMaj7', '1 b3 5 7'],
  ['6', '1 3 5 6'], ['m6', '1 b3 5 6'], ['add9', '1 3 5 2'], ['madd9', '1 b3 5 2'],
  ['9', '1 3 5 b7 2'], ['m9', '1 b3 5 b7 2'], ['maj9', '1 3 5 7 2'],
  ['11', '1 3 5 b7 2 4'], ['m11', '1 b3 5 b7 2 4'], ['13', '1 3 5 b7 2 6'],
  ['7b9', '1 3 5 b7 b2'], ['7#9', '1 3 5 b7 #2'], ['maj7#11', '1 3 5 7 #4'],
  ['7#11', '1 3 5 b7 #4'], ['7b5', '1 3 b5 b7'], ['7#5', '1 3 #5 b7'], ['5', '1 5'],
].map(([name, formula]) => [name, shape(formula)]))
export const chordSuffixes = [...chords.keys()]
const chordSymbols = new Map(tonics.flatMap(tonic =>
  [...chords].map(([name, intervals]) => [tonic + name, { tonic, intervals }])))

// GP diagrams may have arbitrary names. Leave an unfamiliar label intact
// for the musician without interpreting it as a different chord.
export function chordNamed(symbol) {
  if (typeof symbol !== 'string') return null
  const [name, bass, extra] = symbol.split('/')
  const found = chordSymbols.get(name)
  if (!found || extra !== undefined || bass !== undefined && !tones.has(bass)) return null
  let notes = spell(found.tonic, found.intervals)
  if (bass) {
    const { pitch, delta } = tones.get(bass)
    notes = [{ name: bass, pc: pitch, delta }, ...notes.filter(tone => tone.pc !== pitch)]
  }
  return { symbol, tonic: found.tonic, bass: bass ?? found.tonic, notes }
}

export function readChord(symbol) {
  if (typeof symbol !== 'string') throw new Error('코드 이름을 입력하거나 비워 두세요.')
  const chord = chordNamed(symbol)
  if (!chord) throw new Error('코드 기호를 확인하세요. 예를 들어 Cmaj7, F#m7, G/B를 쓸 수 있어요.')
  return chord
}

export function checkedHarmony({ tonic, scale, chord, label }) {
  if (!tones.has(tonic) || !scales.has(scale) && !customScale(scale))
    throw new Error('목록에서 으뜸음과 음계를 고르세요.')
  if (chord !== null) readChord(chord)
  if (label !== undefined && (typeof label !== 'string' || !label.trim())) throw new Error('구간 이름을 확인하세요.')
  return { tonic, scale, chord, ...(label !== undefined && { label: label.trim() }) }
}

function spell(tonic, intervals) {
  const root = tones.get(tonic)
  return intervals.map(interval => {
    const letter = (root.letter + interval.letter) % alphabet.length
    const pitch = pc(root.pitch + interval.pitch)
    // An accidental can cross an octave boundary in either direction.
    const delta = pc(pitch - natural[letter] + octave / 2) - octave / 2
    return { pc: pitch, name: alphabet[letter] + accidental(delta), delta }
  })
}
export function scaleOf({ tonic, scale }) {
  const intervals = scales.get(scale) ?? (customScale(scale) ? shape(scale) : null)
  if (!tones.has(tonic) || !intervals) throw new Error('으뜸음과 음계 구성을 확인하세요.')
  return { tonic, scale, notes: spell(tonic, intervals) }
}

// Only an explicit section changes staff spelling. A chord can use a
// different letter from the surrounding scale for the same piano key.
export function accidentalsFor(section) {
  const chord = section.chord === null ? [] : readChord(section.chord).notes
  return new Map([...scaleOf(section).notes, ...chord].map(tone => [tone.pc, tone.delta]))
}

// Try the bass first, then other inversions. Only exact pitch-class sets
// identify a chord. Never report a collection as simultaneous attacks.
export function chordIn(classes) {
  for (const root of classes) for (const [suffix, intervals] of chords) {
    if (intervals.length === classes.size && intervals.every(tone => classes.has(pc(root + tone.pitch))))
      return readChord(names[root] + suffix)
  }
  return null
}

// Keep the chord's root first, then the sounding bass and the other notes.
// Several scales can fit a passage. These are candidates, not key detection.
function scaleCandidates(classes, chord) {
  // There is no interval to use when the range contains only one pitch class.
  if (classes.size < 2) return []
  const roots = chord ? new Set([tones.get(chord.tonic).pitch, ...classes]) : classes
  return [...roots].flatMap(root => {
    const relative = [...classes].map(pitch => pc(pitch - root))
    return [...automatic].filter(([, intervals]) => relative.every(p => intervals.some(t => t.pitch === p)))
      .map(([scale]) => ({ tonic: names[root], scale }))
  })
}

const contains = (range, tick) => range.startTick <= tick && tick < range.endTick
const overlaps = (range, note) => note.duration > 0 && note.tick < range.endTick && note.tick + note.duration > range.startTick
const byPitch = (a, b) => a.pitch - b.pitch
const pitchClasses = notes => new Set(notes.map(note => pc(note.pitch)))

function analyze({ tracks, sections, writtenHarmony }, range, at) {
  const selected = sections.find(section => contains(section, at))
  const notes = tracks.filter(track => track.channel !== drumChannel).flatMap(track =>
    track.notes.filter(note => note.channel !== drumChannel && overlaps(range, note))).sort(byPitch)
  const classes = pitchClasses(notes)
  // A seek or a loop can move in either direction. Within this interval
  // neither the held pitches nor the assigned harmony can change.
  let startTick = range.startTick, endTick = range.endTick
  const boundary = tick => {
    if (tick <= at) startTick = Math.max(startTick, tick)
    else endTick = Math.min(endTick, tick)
  }
  for (const section of sections) {
    boundary(section.startTick)
    boundary(section.endTick)
  }
  const held = new Set()
  if (!selected?.chord) for (const note of notes) {
    const end = note.tick + note.duration
    boundary(note.tick)
    boundary(end)
    if (note.tick <= at && at < end) held.add(pc(note.pitch))
  }
  const heard = chordIn(held)
  const written = writtenHarmony?.(range, at, selected, heard)
  if (written) {
    boundary(written.startTick)
    boundary(written.endTick)
  }
  const chord = selected?.chord ? readChord(selected.chord) : written?.chord ?? heard ?? chordIn(classes)
  const source = selected?.chord ? 'given' : written?.chord ? 'written' : heard ? 'held' : chord ? 'collection' : 'none'
  const key = selected ?? written?.key
  const candidates = key ? [] : scaleCandidates(classes, chord)
  const scale = key ? scaleOf(key) : candidates.length ? scaleOf(candidates[0]) : null
  const scaleSource = selected ? 'given' : written?.key ? 'written' : scale ? 'candidate' : 'none'
  const tensions = avoidTones(scale, chord)
  const sectionsChange = selected ? selected.startTick > range.startTick || selected.endTick < range.endTick
    : sections.some(section => section.startTick < range.endTick && section.endTick > range.startTick)
  const mixed = sectionsChange || !!written?.mixed
  return { selected, written, classes, scale, scaleSource, candidates, chord, source, tensions, mixed, sounding: { startTick, endTick } }
}

export function avoidTones(scale, chord) {
  const tensions = []
  if (scale && chord) for (const tone of scale.notes) {
    if (chord.notes.some(other => other.pc === tone.pc)) continue
    const lower = chord.notes.find(other => other.pc === pc(tone.pc - 1))
    if (lower) tensions.push({ ...tone, resolves: lower.name })
  }
  return tensions
}

export function hearingAt({ scale, chord, tensions }, pitch) {
  const p = pc(pitch)
  const member = tone => tone.pc === p
  const tension = tensions.find(member)
  if (tension) return { kind: 'tension', ...tension }
  const note = chord?.notes.find(member)
  if (note) return { kind: 'chord', ...note }
  const step = scale?.notes.find(member)
  return step ? { kind: 'scale', ...step } : { kind: 'other', name: names[p], pc: p }
}

// Tuning is written from the thinnest string. Fret numbers are relative
// to the capo, while the instrument's final fret is measured from the nut.
export function fretsOf({ tuning, capo, frets }) {
  return tuning.flatMap((open, index) => Array.from({ length: frets - capo + 1 },
    (_, fret) => ({ string: index + 1, fret, pitch: open + capo + fret })))
    .filter(({ pitch }) => pitch >= 0 && pitch <= midiMax)
}

// Each attack contributes its highest new pitch. A held note is not
// another attack. Simultaneous unisons use the one held longest.
export function topLine(track, range) {
  if (track.channel === drumChannel) return []
  const tops = new Map()
  for (const note of track.notes) {
    if (note.channel === drumChannel || !note.duration) continue
    if (range && (note.tick < range.startTick || note.tick >= range.endTick)) continue
    const previous = tops.get(note.tick)
    if (!previous || note.pitch > previous.pitch || note.pitch === previous.pitch && note.duration > previous.duration)
      tops.set(note.tick, { tick: note.tick, pitch: note.pitch, duration: note.duration })
  }
  return [...tops.values()].sort((a, b) => a.tick - b.tick)
}

export const styles = new Map([
  ['jazz', { name: '재즈', interval: 2, idea: '9도를 길게 두고 코드톤으로 내려오세요.' }],
  ['blues', { name: '블루스', interval: 6, idea: '♭5를 짧게 짚고 5도로 밀어 올려 보세요.' }],
  ['rock', { name: '록', interval: 7, idea: '5도와 근음을 번갈아 치고 마지막 박을 비워 보세요.' }],
  ['funk', { name: '펑크', interval: 10, idea: '♭7을 짧게 끊고 뒷박에 한 번 더 짚어 보세요.' }],
  ['dream', { name: '드림 팝', interval: 5, idea: '4도를 울려 두고 그 아래의 3도로 풀어 보세요.' }],
])

// The two listening suggestions describe available notes, not genre detection.
// Keep one familiar pitch class and try another inside the next harmony.
function styleChoices(target, current, root, positions) {
  const available = new Set(positions.map(p => pc(p.pitch)))
  const choices = []
  for (const [id, style] of styles) {
    const pitch = pc(root + style.interval)
    if (!available.has(pitch)) continue
    const tone = hearingAt(target, pitch)
    if (tone.kind !== 'chord' && tone.kind !== 'scale') continue
    choices.push({ id, tone, fresh: !current.classes.has(pitch) })
  }
  return [false, true].map(fresh => choices.find(choice => choice.fresh === fresh)).filter(Boolean)
}

function suggestions(target, current, instrument, anchor, style, occupied, evidence) {
  const tonic = target.chord?.tonic ?? target.scale?.tonic
  if (!tonic) return null
  const root = tones.get(tonic).pitch
  const positions = fretsOf(instrument).filter(p => !occupied.pitches.has(p.pitch) && !occupied.strings.has(p.string))
  if (!positions.length) return null
  const near = anchor ?? positions[0].pitch
  const distance = pitch => Math.abs(near - pitch)
  const reach = fret => Math.abs(fret - (occupied.hand?.fret ?? 0))
  positions.sort((a, b) => distance(a.pitch) - distance(b.pitch) || a.pitch - b.pitch ||
    reach(a.fret) - reach(b.fret) || a.fret - b.fret)
  const ideas = []
  const add = (kind, title, test) => {
    const position = positions.find(({ pitch }) => !ideas.some(idea => idea.tone.pc === pc(pitch)) && test(pc(pitch), pitch))
    if (!position) return
    const tone = hearingAt(target, position.pitch)
    ideas.push({ kind, title, ...position, tone, fresh: !current.classes.has(tone.pc) })
  }
  const stable = target.chord?.notes ?? target.scale.notes
  add('land', target.chord ? '가까운 코드톤' : '가까운 음계음', p => stable.some(tone => p === tone.pc))
  const color = pc(root + style.interval)
  const title = style.name + ' · ' + tonic + ' 기준'
  if (ideas[0]?.tone.pc === color) ideas[0].title += ' · ' + style.name
  else add('style', title, p => p === color)
  if (current.classes.size && target.scale) add('new', '이 구간에 없던 음', p =>
    !current.classes.has(p) && target.scale.notes.some(tone => p === tone.pc) && !target.tensions.some(tone => p === tone.pc))
  if (evidence?.intervals.length) {
    const same = new Set(evidence.intervals)
    const distinct = pitch => !same.has(pitch - evidence.lastPitch)
    // Only add another button if the first choices all repeat a known move.
    if (ideas.length && !ideas.some(idea => distinct(idea.pitch))) {
      const tones = target.scale?.notes ?? stable
      add('contrast', '다른 진행', (p, pitch) => distinct(pitch) && tones.some(tone => tone.pc === p) &&
        !target.tensions.some(tone => tone.pc === p))
    }
  }
  return { ideas, choices: styleChoices(target, current, root, positions) }
}

export function composition(state, style = 'jazz', evidence = null) {
  const { entry, tick, track, picked, range, nextBar, instrument } = state
  const melody = track.notes.filter(note => note.channel !== drumChannel && overlaps(range, note))
  const lastPicked = [...picked].at(-1)
  const lead = melody.find(note => note.id === lastPicked)
  const last = melody.reduce((end, n) => !end || n.tick > end.tick || n.tick === end.tick && n.pitch > end.pitch ? n : end, null)
  const at = [entry?.tick, lead?.tick, tick, range.startTick].find(t => contains(range, t))
  const current = analyze(state, range, at)
  const destination = state.nextTick ?? nextBar?.startTick ?? range.endTick
  const next = nextBar ? analyze(state, nextBar, destination) : null
  const borrowed = !next?.scale && !next?.chord && !!current.scale &&
    (!next || [...next.classes].every(p => current.scale.notes.some(tone => tone.pc === p)))
  const target = borrowed ? { scale: current.scale, scaleSource: current.scaleSource, selected: current.selected,
    written: next?.written, chord: null, source: 'none', tensions: [] } : next
  const genre = styles.get(style)
  if (!genre) throw new Error('장르를 다시 고르세요.')
  const anchor = lead?.pitch ?? last?.pitch ?? entry?.pitch
  const firstStep = { startTick: destination, endTick: destination + state.step }
  const held = track.notes.filter(note => overlaps(firstStep, note))
  const strings = new Set()
  for (const n of held) if (state.fingers?.has(n.id)) strings.add(state.fingers.get(n.id).string)
  const pitches = busyPitches(state.draft, track, destination, state.step)
  const occupied = { pitches, strings, hand: state.fingers?.get((lead ?? last)?.id) }
  const portProblem = stepPortProblem(track, destination, state.step)
  const choices = target && !portProblem && track.channel !== drumChannel
    ? suggestions(target, current, instrument, anchor, genre, occupied, evidence) : null
  return { current, next, target, at, destination, ideas: choices?.ideas ?? [], styles: choices?.choices ?? [],
    borrowed, portProblem, attacks: topLine(track, range) }
}

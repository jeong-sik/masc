import { concertSignature, signatureFor } from './gp-concert-key.mjs'
import { writtenInstrument } from './gp-transpose-instrument.mjs'
import { matchesPart } from './gp-transpose-keys.mjs'
import { attr, child, children, editableHeads, field, gpPlace, integer, one, property, setProperty } from './gp-tree.mjs'
import { checkLinks, checkVoice } from './gp-voice-assist-check.mjs'
import { scaleOf } from './harmony.mjs'

const octave = 12
const fifthsPerSemitone = 7
const lowest = -2 * octave, highest = 3 * octave - 1
const natural = new Map(scaleOf(signatureFor('major', 0).key).notes.map(n => [n.name, n.pc]))
const signs = new Map([['', 0], ['#', 1], ['b', -1], ['x', 2], ['bb', -2]])
const pc = n => (n % octave + octave) % octave
const location = pos => (pos.track + 1) + '번 트랙 ' + (pos.staff + 1) + '번 보표 ' + (pos.bar + 1) + '마디'

function invalid(where) {
  throw new Error(where + '의 이조 설정이나 음높이를 읽을 수 없습니다.')
}

// The GP reader uses parseInt with defaults and ignores unknown children.
// Do not overwrite such structures as though they were ordinary zeroes.
function fields(node, tags, where) {
  if (node.childElementCount !== tags.length ||
      [...node.childNodes].some(n => n.nodeType !== 1 && (n.nodeType !== 3 || n.textContent.trim()))) invalid(where)
  return tags.map(tag => {
    const values = children(node, tag)
    if (values.length !== 1 || [...values[0].childNodes].some(n => n.nodeType !== 3 && n.nodeType !== 4)) invalid(where)
    return values[0].textContent.trim()
  })
}

function number(text, where) {
  if (!/^[+-]?\d+$/u.test(text) || !Number.isSafeInteger(Number(text))) invalid(where)
  return Number(text)
}

function instrument(tree, score, index) {
  const where = (index + 1) + '번 트랙'
  const { staves } = score.tracks[index]
  if (!staves.length || tree.order.length !== score.tracks.length || tree.masters.length !== score.masterBars.length ||
      new Set(tree.order).size !== tree.order.length ||
      ['Tracks', 'Bars', 'Voices', 'Beats', 'Notes'].some(key => children(tree.root, key).length > 1)) invalid(where)
  if (staves.some(staff => staff.isPercussion)) throw new Error(where + '은 타악기라 표시 이조를 바꿀 수 없습니다.')
  const part = tree.row('Tracks', tree.order[index])
  if (!part || part.parentNode !== one(tree.root, 'Tracks') || one(part, 'PartSounding') ||
      children(part, 'Transpose').length > 1 || children(part, 'Staves').length > 1) invalid(where)
  const shift = one(part, 'Transpose')
  let current = 0
  if (shift) {
    const [octaves, chromatic] = fields(shift, ['Octave', 'Chromatic'], where).map(n => number(n, where))
    current = octaves * octave + chromatic
    if (Math.abs(chromatic) >= octave || current < lowest || current > highest) invalid(where)
  }
  if (staves.some(s => s.displayTranspositionPitch !== current || s.bars.length !== tree.masters.length))
    throw new Error(where + '의 보표마다 기보 기준이나 마디 수가 다릅니다.')
  return { part, current }
}

function readPitch(properties, name, where) {
  const nodes = properties.filter(p => attr(p, 'name') === name)
  if (!nodes.length) return null
  const pitch = one(nodes[0], 'Pitch')
  if (nodes.length !== 1 || nodes[0].childElementCount !== 1 || !pitch) invalid(where)
  const [step, sign, height] = fields(pitch, ['Step', 'Accidental', 'Octave'], where)
  if (!natural.has(step) || !signs.has(sign)) invalid(where)
  return { step, sign, height: number(height, where) }
}

function pitches(head, pos) {
  const where = location(pos) + ' ' + (pos.beat + 1) + '번째 박'
  const groups = children(head, 'Properties')
  if (groups.length !== 1) invalid(where)
  const properties = children(groups[0], 'Property')
  return { concert: readPitch(properties, 'ConcertPitch', where), written: readPitch(properties, 'TransposedPitch', where) }
}

function keyAt(staff, bar, key) {
  if (!key || !matchesPart(staff, bar, key)) {
    const pos = { track: staff.track.index, staff: staff.index, bar: bar.index }
    throw new Error(location(pos) + '의 기보 조표가 실음과 맞지 않습니다.', { cause: pos })
  }
}

// A key is stored once for the whole score. Use its relative major to
// spell the same seven letters in both major and minor on the new part.
function accidentals(key, shift) {
  let fifths = key.fifths
  if (shift % octave) {
    fifths = pc(fifths - fifthsPerSemitone * shift)
    if (fifths > octave / 2 || fifths === octave / 2 && key.fifths < 0) fifths -= octave
  }
  const names = new Map()
  for (const [step, tone] of natural) {
    const sign = fifths < 0 ? 'b' : '#'
    names.set(pc(tone + signs.get(sign)), { step, sign })
  }
  for (const [step, tone] of natural) names.set(tone, { step, sign: '' })
  for (const { name, pc: tone } of scaleOf(signatureFor('major', fifths).key).notes)
    names.set(tone, { step: name[0], sign: name.slice(1) })
  return names
}

function spelling(display, names, { concert, written }) {
  // An octave change can retain an explicit Gb instead of forcing F#.
  // Check the pitch class since a capo or harmonic may have changed it.
  const same = p => p && pc(natural.get(p.step) + signs.get(p.sign)) === pc(display)
  const { step, sign } = same(written) ? written : same(concert) ? concert : names.get(pc(display))
  const height = (display - natural.get(step) - signs.get(sign)) / octave
  return { step, sign, height }
}

function rewrite(head, row, names) {
  const before = pitches(head, row.pos)
  row.concert = before.concert
  row.written = spelling(row.display, names, before)
  const pitch = one(property(head, 'TransposedPitch'), 'Pitch') ?? setProperty(head, 'TransposedPitch', 'Pitch', '')
  field(pitch, 'Step', row.written.step)
  field(pitch, 'Accidental', row.written.sign)
  field(pitch, 'Octave', row.written.height)
}

function samePitch(a, b) {
  return a?.step === b?.step && a?.sign === b?.sign && a?.height === b?.height
}

function checkStaves(score, next, index, semitones, keys) {
  const lost = () => { throw new Error('다시 연 악보의 보표나 악기 조율이 달라져 편집을 취소했습니다.') }
  if (score.tracks.length !== next.tracks.length) lost()
  const notes = new Map()
  for (const [i, track] of score.tracks.entries()) {
    const staves = next.tracks[i].staves
    if (track.staves.length !== staves.length) lost()
    for (const [j, source] of track.staves.entries()) {
      const staff = staves[j]
      if (source.bars.length !== staff.bars.length || source.isPercussion !== staff.isPercussion ||
          staff.displayTranspositionPitch !== (index === i ? semitones : source.displayTranspositionPitch) ||
          source.transpositionPitch !== staff.transpositionPitch || source.capo !== staff.capo ||
          source.tuning.length !== staff.tuning.length || source.tuning.some((n, k) => staff.tuning[k] !== n)) lost()
      for (const [k, before] of source.bars.entries()) {
        const after = staff.bars[k]
        if (before.clefOttava !== after.clefOttava || before.voices.length !== after.voices.length) lost()
        if (index === i) keyAt(staff, after, keys[k])
        else if (before.keySignature !== after.keySignature || before.keySignatureType !== after.keySignatureType) lost()
        for (const [slot, voice] of before.voices.entries())
          checkVoice(voice, after.voices[slot], notes, null, location({ track: i, staff: j, bar: k }))
      }
    }
  }
  checkLinks(notes)
  for (const [before, after] of notes) {
    if (before.beat.ottava !== after.beat.ottava || before.harmonicValue !== after.harmonicValue ||
        before.realValueWithoutHarmonic !== after.realValueWithoutHarmonic) lost()
    if (before.beat.voice.bar.staff.track.index !== index &&
        (before.accidentalMode !== after.accidentalMode || before.displayValueWithoutBend !== after.displayValueWithoutBend))
      throw new Error('다시 연 악보에서 다른 트랙의 기보 음높이나 임시표가 바뀌었습니다.')
  }
  return notes
}

export function writeTrackTranspose(tree, score, index, semitones) {
  integer(index, 0, score.tracks.length - 1, '트랙 번호')
  integer(semitones, lowest, highest, '기보 C4의 실음 차이')
  const { part, current } = instrument(tree, score, index)
  const keys = tree.masters.map(concertSignature)
  const rows = [], names = new Map()
  const staves = score.tracks[index].staves
  for (const staff of staves) if (staff.isStringed) writtenInstrument(tree, score, { track: index, staff: staff.index })
  for (const staff of staves) for (const bar of staff.bars) {
    const key = keys[bar.index]
    keyAt(staff, bar, key)
    if (!names.has(key)) names.set(key, accidentals(key, semitones))
    for (const voice of bar.voices) for (const beat of voice.beats) for (const source of beat.notes) {
      const pos = { track: index, staff: staff.index, bar: bar.index, voice: voice.index, beat: beat.index, note: source.index }
      // This value includes clef and beat ottavas, the natural harmonic
      // node, and the stopped pitch of an artificial harmonic.
      const display = source.displayValueWithoutBend + current - semitones
      if (!Number.isSafeInteger(display) || !source.isPiano && !source.isStringed) invalid(location(pos))
      rows.push({ pos, source, display })
    }
  }
  const heads = editableHeads(tree, score, rows.map(row => row.pos))
  for (const [i, row] of rows.entries()) rewrite(heads[i], row, names.get(keys[row.pos.bar]))
  const shift = child(part, 'Transpose'), octaves = Math.floor(semitones / octave)
  field(shift, 'Chromatic', semitones - octaves * octave)
  field(shift, 'Octave', octaves)
  // The GP reader applies this element only to staves already created.
  // The stock GP exporter writes it before the second piano staff exists.
  if (staves.length > 1) part.appendChild(shift)
  return next => {
    const saved = instrument(next.tree, next.score, index)
    if (saved.current !== semitones || tree.order.some((id, i) => id !== next.tree.order[i]) ||
        keys.some((key, i) => concertSignature(next.tree.masters[i]) !== key))
      throw new Error('다시 연 악보의 트랙, 실음 조표나 기보 기준이 달라졌습니다.')
    const notes = checkStaves(score, next.score, index, semitones, keys)
    for (const { pos, display, source, concert, written } of rows) {
      const { master, measure, line, pulse, head } = gpPlace(next.tree, next.score, pos)
      if (children(master, 'Bars').length !== 1 || children(measure, 'Voices').length !== 1 ||
          children(line, 'Beats').length !== 1 || children(pulse, 'Notes').length !== 1) invalid(location(pos))
      const detail = pitches(head, pos)
      if (notes.get(source)?.displayValueWithoutBend !== display ||
          !samePitch(detail.concert, concert) || !samePitch(detail.written, written))
        throw new Error(location(pos) + '의 실음이나 기보 음높이가 달라져 편집을 취소했습니다.', { cause: pos })
    }
  }
}

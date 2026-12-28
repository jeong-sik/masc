import { ticksPerQuarter } from '../score-performance.mjs'
import { writtenPitch } from './gp-pitch-spelling.mjs'

// MusicXML numbers strings from the treble side and tuning lines from the bass side.
export const escapeXml = text => String(text).replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;')
export const tag = (key, value) => value == null || value === '' ? '' : '<' + key + '>' + escapeXml(value) + '</' + key + '>'
const types = new Map([[-4, 'long'], [-2, 'breve'], [1, 'whole'], [2, 'half'], [4, 'quarter'], [8, 'eighth'],
  [16, '16th'], [32, '32nd'], [64, '64th'], [128, '128th'], [256, '256th']])
const alterations = new Map([
  ['ForceDoubleFlat', -2], ['ForceFlat', -1], ['ForceNatural', 0], ['ForceSharp', 1], ['ForceDoubleSharp', 2],
])
export function spelling(value, key, prefix = '', mode) {
  if (!Number.isSafeInteger(value)) throw new Error('MusicXML에 적을 수 없는 음높이입니다.')
  // The written octave can cross C when the key uses B-sharp or C-flat.
  const { step, alter, octave } = writtenPitch(value, key, alterations.get(mode))
  if (octave < 0 || octave > 9)
    throw new Error('MusicXML에 적을 수 없는 음높이입니다. 기보 옥타브 ' + octave + ' (0~9)')
  return tag(prefix + 'step', step) + (alter ? tag(prefix + 'alter', alter) : '') + tag(prefix + 'octave', octave)
}
const wrap = (key, value) => value ? '<' + key + '>' + value + '</' + key + '>' : ''

function noteValue(beat) {
  const name = types.get(beat.duration)
  if (!name) throw new Error('음표 길이를 MusicXML로 옮기지 못했습니다.')
  return tag('type', name) + '<dot/>'.repeat(beat.dots)
}
function tuplet(beat) {
  if (!beat.hasTuplet) return ''
  return wrap('time-modification', tag('actual-notes', beat.tupletNumerator) + tag('normal-notes', beat.tupletDenominator))
}
const gcd = (a, b) => b ? gcd(b, a % b) : a
// Keep exact rational note lengths. Rounded playback ticks cannot distinguish
// a tuplet from the following beat when a player borrows time for grace notes.
export function quarterLength(beat) {
  if (beat.graceType) return [0, 1]
  const d = beat.duration
  let units = 4 * (d < 0 ? -d : 1), parts = d < 0 ? 1 : d
  if (beat.isFullBarRest) {
    const bar = beat.voice.bar.masterBar
    units = 4 * bar.timeSignatureNumerator
    parts = bar.timeSignatureDenominator
  } else {
    units *= 2 ** (beat.dots + 1) - 1
    parts *= 2 ** beat.dots
    if (beat.hasTuplet) {
      units *= beat.tupletDenominator
      parts *= beat.tupletNumerator
    }
  }
  const divisor = gcd(units, parts)
  return [units / divisor, parts / divisor]
}
export function partDivisions(track, repeats = new Map()) {
  let divisions = ticksPerQuarter
  for (const staff of track.staves) for (const bar of staff.bars) {
    if (repeats.has(bar)) continue
    for (const voice of bar.voices) for (const beat of voice.beats) {
      const [, parts] = quarterLength(beat)
      divisions *= parts / gcd(divisions, parts)
      if (!(divisions > 0 && Number.isSafeInteger(divisions)))
        throw new Error('잇단음표를 정확히 나타낼 수 없습니다. ' + track.name + ' ' + (bar.index + 1) + '마디')
    }
  }
  return divisions
}
export function drumKey(note) {
  const track = note.beat.voice.bar.staff.track
  const articulation = track.percussionArticulations[note.percussionArticulation]
  const key = articulation?.outputMidiNumber ?? note.percussionArticulation
  if (!Number.isInteger(key) || key < 0 || key > 127) throw new Error('타악기의 MIDI 음 번호를 확인하세요.')
  return key
}
function connection(note, kind) {
  return (note.isTieDestination ? '<' + kind + ' type="stop"/>' : '') +
    (note.isTieOrigin ? '<' + kind + ' type="start"/>' : '')
}
function technique(note, m) {
  const beat = note.beat, staff = beat.voice.bar.staff
  let xml = ''
  if (note.isStringed) xml += tag('string', staff.tuning.length + 1 - note.string) + tag('fret', note.fret)
  if (note.isPalmMute) xml += tag('other-technical', 'P.M.')
  if (note.isLetRing) xml += tag('other-technical', 'let ring')
  if (note.isLeftHandTapped || beat.tap) xml += '<tap>T</tap>'
  if (beat.pickStroke === m.PickStroke.Up) xml += '<up-bow/>'
  if (beat.pickStroke === m.PickStroke.Down) xml += '<down-bow/>'
  if (note.harmonicType) xml += wrap('harmonic', note.harmonicType === m.HarmonicType.Natural ? '<natural/>' : '<artificial/>')
  if (note.leftHandFinger >= 0 && note.leftHandFinger <= 4)
    xml += tag('fingering', note.leftHandFinger === 0 ? 'T' : note.leftHandFinger)
  if (note.rightHandFinger >= 0 && note.rightHandFinger <= 4)
    xml += tag('pluck', ['p', 'i', 'm', 'a', 'c'][note.rightHandFinger])
  if (note.bendPoints?.length) {
    let previous = 0
    for (const point of note.bendPoints) {
      if (point.value === previous) continue
      const distance = Math.abs(point.value - previous) / 2
      const change = point.offset === 0 ? '<pre-bend/>' : point.value < previous ? '<release/>' : ''
      xml += wrap('bend', tag('bend-alter', distance) + change)
      previous = point.value
    }
  }
  return wrap('technical', xml)
}
function notation(note, model) {
  let marks = note.isStaccato ? '<staccato/>' : ''
  if (note.accentuated === model.AccentuationType.Normal) marks += '<accent/>'
  if (note.accentuated === model.AccentuationType.Heavy) marks += '<strong-accent/>'
  if (note.accentuated === model.AccentuationType.Tenuto) marks += '<tenuto/>'
  let signs = note.trillValue >= 0 ? '<trill-mark/>' : ''
  const ornaments = { Turn: 'turn', InvertedTurn: 'inverted-turn', UpperMordent: 'inverted-mordent', LowerMordent: 'mordent' }
  const ornament = ornaments[model.NoteOrnament[note.ornament]]
  if (ornament) signs += '<' + ornament + '/>'
  const arpeggio = note.beat.brushType === model.BrushType.ArpeggioUp ? '<arpeggiate direction="up"/>' :
    note.beat.brushType === model.BrushType.ArpeggioDown ? '<arpeggiate direction="down"/>' : ''
  return wrap('notations', connection(note, 'tied') + wrap('ornaments', signs) + technique(note, model) +
    wrap('articulations', marks) + arpeggio)
}
function lyrics(beat) {
  return (beat.lyrics ?? []).map((text, index) =>
    text ? '<lyric number="' + (index + 1) + '">' + tag('text', text) + '</lyric>' : '').join('')
}
export function writeBeat(beat, context) {
  const { model, divisions, multi, part } = context
  const [units, parts] = quarterLength(beat)
  const duration = (divisions / parts) * units
  if (!Number.isSafeInteger(duration)) throw new Error('음표 길이를 정확히 기록할 수 없습니다.')
  const address = tag('voice', beat.voice.index + 1)
  const staff = multi ? tag('staff', beat.voice.bar.staff.index + 1) : ''
  const rows = beat.notes.length ? beat.notes : [null]
  const xml = rows.map((note, index) => {
    const chord = index > 0 ? '<chord/>' : ''
    const grace = beat.graceType ? '<grace' + (beat.graceType === model.GraceType.BeforeBeat ? ' slash="yes"' : '') + '/>' : ''
    let pitch, instrument = '', head = ''
    if (!note) pitch = beat.isFullBarRest ? '<rest measure="yes"/>' : '<rest/>'
    else if (note.isPercussion) {
      pitch = '<unpitched/>'
      instrument = '<instrument id="' + part + '-D' + drumKey(note) + '"/>'
    } else {
      const bar = beat.voice.bar
      const written = note.realValueWithoutHarmonic - bar.staff.displayTranspositionPitch
      pitch = wrap('pitch', spelling(written, bar.keySignature, '', model.NoteAccidentalMode[note.accidentalMode]))
      if (note.isDead) head = '<notehead>x</notehead>'
      else if (note.isGhost) head = '<notehead parentheses="yes">normal</notehead>'
    }
    return '<note>' + grace + chord + pitch + (grace ? '' : tag('duration', duration)) +
      (note ? connection(note, 'tie') : '') + instrument + address + (beat.isFullBarRest ? '' : noteValue(beat)) +
      tuplet(beat) + head + staff + (note ? notation(note, model) : '') + (index === 0 ? lyrics(beat) : '') +
      (note?.isPalmMute ? '<play><mute>palm</mute></play>' : '') + '</note>'
  }).join('')
  return { xml, duration }
}

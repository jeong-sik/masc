import { assignments, noteLinks, problem } from './gp-transpose-fingering.mjs'
import { writtenInstrument } from './gp-transpose-instrument.mjs'
import { pitchProperty } from './gp-pitches.mjs'
import { field, integer, one, property, setProperty, textOf } from './gp-tree.mjs'
import { pitch, rhythm } from './gp-voice-assist-check.mjs'
import { quarterLength } from './musicxml-note.mjs'

const beatKeys = [...rhythm, 'playbackStart', 'hasRasgueado', 'hasWhammyBar', 'deadSlapped', 'tap']
const noteKeys = [...pitch, 'isStringed', 'isPiano', 'realValueWithoutHarmonic', 'displayValueWithoutBend',
  'isTrill', 'trillValue', 'harmonicValue', 'hasBend', 'isLeftHandTapped']
const kitKeys = ['elementType', 'staffLine', 'outputMidiNumber', 'noteHeadDefault',
  'noteHeadHalf', 'noteHeadWhole', 'techniqueSymbol', 'techniqueSymbolPlacement']
const read = (source, keys) => Object.fromEntries(keys.map(key => [key, source[key]]))
const points = curve => curve?.map(({ offset, value }) => ({ offset, value }))

// Keep the musical values without retaining the original score through
// note.beat.voice. Each repetition also gets a separate graph of ties.
export function copyModel(beats) {
  const links = new Map()
  const copies = beats.map(source => {
    const beat = { ...read(source, beatKeys), lyrics: source.lyrics?.slice(),
      whammyBarPoints: points(source.whammyBarPoints),
      meterRest: source.isFullBarRest ? quarterLength(source) : source.meterRest,
      clefOttava: source.clefOttava ?? source.voice.bar.clefOttava }
    beat.notes = source.notes.map(head => {
      const note = { ...read(head, noteKeys), bendPoints: points(head.bendPoints), beat }
      links.set(head, note)
      return note
    })
    return beat
  })
  for (const [head, note] of links) {
    for (const key of noteLinks) if (head[key]) {
      if (!links.has(head[key])) throw new Error('서로 연결된 음표를 모두 선택하세요.')
      note[key] = links.get(head[key])
    }
  }
  return copies
}

export function partOf(tree, score, pos, staff) {
  return {
    drums: staff.isPercussion,
    kit: staff.track.percussionArticulations.map(hit => read(hit, kitKeys)),
    transposition: staff.transpositionPitch,
    display: staff.displayTranspositionPitch,
    instrument: writtenInstrument(tree, score, pos),
  }
}

function guitarEffects(beat) {
  return beat.brushType || beat.hasRasgueado || beat.hasWhammyBar || beat.deadSlapped
    || beat.tap || beat.slap || beat.pop || beat.notes.some(n => n.hasBend || n.harmonicType || n.isDead
      || n.isPalmMute || n.slideInType || n.slideOutType || n.isHammerPullOrigin || n.isLeftHandTapped
      || n.showStringNumber)
}

function checkKit(clip, target) {
  for (const beat of clip.beats) for (const note of beat.notes) {
    const source = clip.part.kit[note.percussionArticulation]
    const dest = target.kit[note.percussionArticulation]
    if (!source || !dest || kitKeys.some(key => source[key] !== dest[key]))
      throw new Error('다른 타악기 배치입니다. 같은 키트를 선택하거나 리듬만 붙여 넣으세요.')
  }
}

// The clipboard spans one voice. Assign each simultaneous attack one
// interval, so every link in a string's chain participates in the search.
export function pitchPlan(clip, target, pos, selected) {
  if (target.drums) {
    checkKit(clip, target)
    return null
  }
  const from = clip.part.instrument, to = target.instrument
  const same = clip.part.transposition === target.transposition && (from && to
    ? from.tuning.length === to.tuning.length && from.capo === to.capo && from.frets <= to.frets
      && from.tuning.every((pitch, i) => pitch === to.tuning[i])
    : !from && !to)
  const rows = [], groups = []
  for (const [i, beat] of clip.beats.entries()) {
    if (from && !to && guitarEffects(beat))
      throw new Error('줄에 연결된 주법은 건반으로 옮길 수 없습니다. 리듬만 붙여 넣으세요.')
    const group = beat.notes.map((source, note) => {
      const address = selected.length ? { ...selected[i].pos, note } : { ...pos, beat: pos.beat + i, note }
      if (from ? !source.isStringed : !source.isPiano) problem({ pos: address }, '원래 음높이를 확인할 수 없습니다.')
      const base = integer(source.realValueWithoutHarmonic, 0, 127, '실음')
      const written = integer(base + target.transposition, 0, 127, '악기 음높이')
      // A piano has no preferred string. Its tied pitches still need to
      // use a common string when they are played on a fretted instrument.
      const string = from ? from.tuning.length + 1 - source.string : -1
      const trill = source.isTrill ? source.trillValue : null
      const row = { pos: address, source, written, string, trill, start: i, end: i + 1 }
      rows.push(row)
      return row
    })
    groups.push(group)
  }
  if (!same && to) assignments(rows, to, 'pitch')
  return { groups, same, to, display: clip.part.display - target.display }
}

// Preserve the original step and accidental between octave-transposing
// staves. Rebuilding a flat from MIDI alone would turn it into a sharp.
function changeDisplay(head, note, offset) {
  const pitch = one(property(head, 'TransposedPitch'), 'Pitch')
  const octave = textOf(pitch, 'Octave').trim()
  if (offset % 12 === 0 && octave && Number.isInteger(Number(octave)))
    field(pitch, 'Octave', Number(octave) + offset / 12)
  else pitchProperty(head, 'TransposedPitch', note.displayValueWithoutBend + offset)
}

// The five Ottavia enum values run from 15ma to 15mb in octave steps.
export function writePositions(plan, index, beat, heads, bar) {
  const offset = plan.display + (bar.clefOttava - beat.clefOttava) * 12
  for (const [i, head] of heads.entries()) {
    const note = beat.notes[i]
    if (!plan.same) {
      const { string, fret, written } = plan.groups[index][i]
      note.string = plan.to ? plan.to.tuning.length + 1 - string : NaN
      note.fret = plan.to ? fret : NaN
      setProperty(head, 'String', 'String', plan.to ? note.string - 1 : null)
      setProperty(head, 'Fret', 'Fret', plan.to ? fret : null)
      setProperty(head, 'Octave', 'Number', plan.to ? null : Math.floor(written / 12))
      setProperty(head, 'Tone', 'Step', plan.to ? null : written % 12)
      setProperty(head, 'Midi', 'Number', note.realValue)
    }
    if (offset) changeDisplay(head, note, offset)
  }
}

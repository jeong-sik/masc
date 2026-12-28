import { children, field, integer, property, setProperty, textOf } from './gp-tree.mjs'

// GPIF indexes only InstrumentSet. NotationPatch has a similar shape but
// only changes how instruments look. alphaTab appends built-in hits to the
// model in first-use order, so their model indices cannot go back on disk.
function drumEntries(part, track) {
  const written = ['InstrumentSet', 'Elements', 'Element', 'Articulations', 'Articulation']
    .reduce((parents, tag) => parents.flatMap(node => children(node, tag)), [part])
  return track.percussionArticulations.map((hit, index) => ({
    hit, definition: written[index], reference: written[index] ? index : hit.id,
  }))
}

export function drumOptions(part, track) {
  return Object.fromEntries(drumEntries(part, track).map(({ hit, definition, reference }, index) => {
    const name = textOf(definition, 'Name').trim() || hit.elementType || '타악기'
    return [index, name + ' · MIDI ' + hit.outputMidiNumber + ' · GP ' + reference]
  }))
}

function hitOf(note) {
  if (!note?.isPercussion) return
  return note.beat.voice.bar.staff.track.percussionArticulations[note.percussionArticulation]
}

const identity = ['elementType', 'id', 'outputMidiNumber', 'staffLine', 'noteHeadDefault',
  'noteHeadHalf', 'noteHeadWhole', 'techniqueSymbol', 'techniqueSymbolPlacement']
function sameHit(expected, actual) {
  return actual && identity.every(key => expected[key] === actual[key])
}

export function drumEdit(part, track, pos, action) {
  const entries = drumEntries(part, track)
  function write(target, input, previous) {
    if (input.drumTrack && input.drumTrack !== track)
      throw new Error('악보가 바뀌었습니다. 타악기를 다시 고르세요.')
    if (!entries.length) throw new Error('이 트랙에 타악기 목록이 없습니다.')
    const index = integer(input.articulation, 0, entries.length - 1, '타악기 번호')
    const { hit, definition, reference } = entries[index]
    const midi = integer(hit.outputMidiNumber, 0, 127, '타악기 MIDI 음높이')
    if (!definition) integer(reference, 0, 127, '타악기 기호')
    // A file can name the same hit by its built-in ID or its kit index.
    // Preserve that choice when the musician reapplies an unchanged hit.
    if (previous?.percussionArticulation !== index) {
      if (children(target, 'InstrumentArticulation').length > 1 || property(target, 'Element') && property(target, 'Variation'))
        throw new Error('이 음표에는 별도 타격 기호가 있어 타악기 번호만 바꿀 수 없습니다.')
      // GP also carries the output key as the fret on a percussion staff.
      setProperty(target, 'Fret', 'Fret', midi)
      setProperty(target, 'Midi', 'Number', midi)
      field(target, 'InstrumentArticulation', reference)
    }
    return note => {
      if (!sameHit(hit, hitOf(note)) || definition && note.percussionArticulation !== index)
        throw new Error('다시 연 악보에서 타악기 기호나 소리가 달라 편집을 취소했습니다.')
    }
  }
  return { write, check: reopened => checkOtherDrums(track, reopened.score.tracks[pos.track], pos, action) }
}

// A reference outside the declared table can point into the append-only
// portion of the kit. Removing its first use may retarget later notes.
function checkOtherDrums(track, next, pos, action) {
  for (const staff of track.staves) for (const bar of staff.bars) for (const voice of bar.voices) {
    const selectedVoice = staff.index === pos.staff && bar.index === pos.bar && voice.index === pos.voice
    const after = next.staves[staff.index]?.bars[bar.index]?.voices[voice.index]
    for (const beat of voice.beats) {
      const selected = selectedVoice && beat.index === pos.beat
      for (const [i, note] of beat.notes.entries()) {
        if (!note.isPercussion || selected && action !== 'add' && i === pos.note) continue
        const shift = selected && action === 'remove' && i > pos.note ? 1 : 0
        const saved = after?.beats[beat.index]?.notes[i - shift]
        const oldHit = hitOf(note), newHit = hitOf(saved)
        if (oldHit && sameHit(oldHit, newHit)) continue
        if (!oldHit && !newHit && saved?.percussionArticulation === note.percussionArticulation) continue
        throw new Error((bar.index + 1) + '마디의 다른 타악기 소리가 바뀌어 편집을 취소했습니다.')
      }
    }
  }
}

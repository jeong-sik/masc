import { atDiagram } from './gp-scale-data.mjs'
import { attr, children, one, property, textOf } from './gp-tree.mjs'
import { instrumentNodes, tuningLabel, writtenInstrument } from './gp-transpose-instrument.mjs'
import { problem } from './gp-transpose-fingering.mjs'
import { checkLinks, checkVoice, pitch, rhythm, sameNote } from './gp-voice-assist-check.mjs'

const collections = new Set(['ChordCollection', 'DiagramCollection', 'DiagramWorkingSet'])

// A player's library includes unreferenced shapes and the GP working
// set. Neither is necessarily present in the reader's chord collection.
function checkLibrary(owner, count, last, playable) {
  for (const prop of children(one(owner, 'Properties'), 'Property')) {
    if (!collections.has(attr(prop, 'name'))) continue
    for (const item of children(one(prop, 'Items'), 'Item')) for (const diagram of children(item, 'Diagram')) {
      const frets = children(diagram, 'Fret')
      const strings = Number(attr(diagram, 'stringCount'))
      if (strings === 0 && !frets.length) continue
      const base = Number(attr(diagram, 'baseFret'))
      // GPIF counts the bass string as zero. Fret offsets can be
      // negative for open strings in a higher position.
      if (strings !== count || base + 1 > Math.max(1, last) || frets.some(point =>
        !playable(strings - Number(attr(point, 'string')), base + Number(attr(point, 'fret'))))) {
        const name = attr(item, 'name') || attr(item, 'id')
        throw new Error('코드 도표 ‘' + name + '’의 줄 수, 프렛이나 음높이가 달라집니다. 도표를 먼저 확인하세요.')
      }
    }
  }
}

export function checkShapes(tree, score, pos, staff, current, instrument) {
  const { tuning, capo, frets } = instrument
  const count = tuning.length, last = frets - capo
  const resized = count !== current.tuning.length
  const playable = (string, fret) => Number.isInteger(fret) && fret >= 0 && fret <= last &&
    current.tuning[string - 1] + current.capo === tuning[string - 1] + capo
  const changed = resized || tuning.some((_, i) => !playable(i + 1, 0))
  if (!changed && last >= current.frets - current.capo) return
  const { part, stave } = instrumentNodes(tree, pos)
  for (const owner of [part, stave]) checkLibrary(owner, count, last, playable)
  for (const bar of staff.bars) for (const voice of bar.voices) for (const beat of voice.beats) {
    const point = { ...pos, bar: bar.index, voice: voice.index, beat: beat.index }
    if (beat.isBarre && (resized || beat.barreFret > last))
      problem({ pos: point }, '바레의 줄 수나 프렛을 유지할 수 없습니다.')
    if (beat.deadSlapped && changed)
      problem({ pos: point }, '데드 슬랩으로 치는 개방현이 달라집니다.')
    if (!tree.diagrams.size) continue
    const diagram = atDiagram(tree, score, point)
    if (diagram && (diagram.strings !== count || diagram.first + diagram.frets - 1 > last ||
        diagram.points.some(p => !playable(p.string, p.fret))))
      problem({ pos: point }, '음계도 ‘' + diagram.name + '’의 줄 수, 프렛이나 음높이가 달라집니다.')
  }
}

const techniques = pitch.filter(key => !['realValue', 'string', 'fret'].includes(key))

// A shared GPIF row may also belong to a different instrument. Compare
// the untouched notes and their links after copy-on-write and reopening.
export function checkInstrument(score, staff, current, instrument, next, notes) {
  const pos = { track: staff.track.index, staff: staff.index }
  const settings = writtenInstrument(next.tree, next.score, pos)
  const { part, stave } = instrumentNodes(next.tree, pos)
  const setting = key => property(stave, key) ?? property(part, key)
  const flags = setting('PartialCapoStringFlags')
  const resized = current.tuning.length !== instrument.tuning.length
  const renamed = current.label !== instrument.label
  const read = next.score.tracks[pos.track].staves[pos.staff]
  if (settings?.frets !== instrument.frets || tuningLabel(next.tree, next.score, pos) !== instrument.label ||
      renamed && textOf(setting('Tuning'), 'LabelVisible') !== String(Boolean(instrument.label)) ||
      renamed && instrument.label && stave && read.tuningName !== instrument.label ||
      resized && flags && textOf(flags, 'Bitset') !== '0'.repeat(instrument.tuning.length))
    throw new Error('다시 연 악기의 조율 이름, 프렛 또는 카포 설정이 달라 편집을 취소했습니다.')
  const changedNotes = notes.size > 0
  for (const track of score.tracks) for (const original of track.staves) {
    const actual = next.score.tracks[track.index].staves[original.index]
    for (const bar of original.bars) {
      const voices = actual.bars[bar.index].voices
      for (let i = 0; i < Math.max(voices.length, bar.voices.length); i++) {
        const before = bar.voices[i], after = voices[i]
        const where = (bar.index + 1) + '마디 ' + (i + 1) + '성부'
        if (original !== staff || !changedNotes) {
          checkVoice(before, after, notes, undefined, where)
          continue
        }
        if (!after || before?.beats.length !== after.beats.length || before.beats.some((beat, j) => {
          const read = after.beats[j]
          return !sameNote(read, beat, rhythm) || beat.notes.length !== read.notes.length ||
            beat.notes.some((note, k) => !sameNote(read.notes[k], note, techniques))
        })) throw new Error(where + '의 박이나 주법이 달라 편집을 취소했습니다.')
      }
    }
  }
  checkLinks(notes)
}

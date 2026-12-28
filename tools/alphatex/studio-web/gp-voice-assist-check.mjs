import { noteLinks } from './gp-transpose-fingering.mjs'

export const rhythm = ['duration', 'dots', 'tupletNumerator', 'tupletDenominator', 'graceType',
  'playbackDuration', 'text', 'chordId', 'brushType', 'pickStroke', 'dynamics',
  'isLegatoOrigin', 'isLegatoDestination', 'slap', 'pop', 'vibrato', 'crescendo', 'fade', 'wahPedal']
export const pitch = ['realValue', 'string', 'fret', 'percussionArticulation', 'harmonicType', 'harmonicValue',
  'slideInType', 'slideOutType', 'isHammerPullOrigin', 'isTieOrigin', 'isTieDestination',
  'isDead', 'isStaccato', 'isLetRing', 'isPalmMute', 'isGhost', 'accentuated', 'vibrato',
  'ornament', 'leftHandFinger', 'rightHandFinger', 'showStringNumber']

// alphaTab uses NaN for an absent string, fret or drum articulation.
// Compare each field by value so two missing fields agree, but a change
// between a drum, pitched note and fretted note remains visible.
export function sameNote(head, source, fields = pitch, edit) {
  return fields.every(key => Object.is(head[key], edit?.key === key ? edit.enabled : source[key]))
}

// GP creates an empty placeholder beat for a vacant voice. It is not a
// written rest and may disappear when the last occupied slot moves left.
const written = voice => !voice || voice.isEmpty ? [] : voice.beats

// The decoded time and height both affect playback. A bend still has the
// same starting pitch when just the release or its timing is lost.
function sameCurve(before, after) {
  if (!before?.length || !after?.length) return !before?.length && !after?.length
  return before.length === after.length && before.every(({ offset, value }, index) =>
    offset === after[index].offset && value === after[index].value)
}

export function checkVoice(before, after, mapping, mark, where, retimed = false) {
  const expected = written(before), actual = written(after)
  const changed = () => { throw new Error(where + '의 음표나 음가가 달라져 편집을 취소했습니다.') }
  if (actual.length !== expected.length) changed()
  for (const [i, beat] of expected.entries()) {
    const next = actual[i]
    const words = beat.lyrics ?? [], reopened = next.lyrics ?? []
    if (!retimed && beat.playbackStart !== next.playbackStart ||
        rhythm.some(key => beat[key] !== next[key]) || !sameCurve(beat.whammyBarPoints, next.whammyBarPoints) ||
        beat.notes.length !== next.notes.length ||
        words.length !== reopened.length || words.some((word, j) => word !== reopened[j])) changed()
    for (const [j, note] of beat.notes.entries()) {
      const head = next.notes[j]
      if (!sameNote(head, note, pitch, mark?.notes.has(note) ? mark : undefined) ||
          !sameCurve(note.bendPoints, head.bendPoints)) changed()
      mapping.set(note, head)
    }
  }
}

// Compare the actual endpoints, including a tie that starts and ends
// outside the edited bars and might now attach to a new attack between them.
export function checkLinks(notes) {
  for (const [old, head] of notes) for (const key of noteLinks) {
    const linked = old[key]
    if (linked ? !notes.has(linked) || notes.get(linked) !== head[key] : head[key])
      throw new Error((head.beat.voice.bar.index + 1) + '마디의 붙임줄이나 연결 주법이 달라져 편집을 취소했습니다.')
  }
}

// A copied voice must link to its own notes, and the original to its own.
// Other staves can share GPIF beat or note rows with the selected staff.
export function checkVoices(score, { changes, mark }) {
  return next => {
    const originals = new Map(), copies = new Map()
    for (const track of score.tracks) for (const staff of track.staves) {
      const after = next.score.tracks[track.index].staves[staff.index]
      if (!after || after.bars.length !== staff.bars.length) throw new Error('다시 연 보표의 마디 수가 달라졌습니다.')
      for (const bar of staff.bars) {
        const change = changes?.get(bar)
        const expected = change?.voices ?? bar.voices
        const actual = after.bars[bar.index].voices
        for (let slot = 0; slot < Math.max(expected.length, actual.length); slot++) {
          const mapping = slot === change?.copy ? copies : originals
          const where = (bar.index + 1) + '마디 ' + (slot + 1) + '성부'
          checkVoice(expected[slot], actual[slot], mapping, mark, where, change?.retimed?.has(slot))
        }
      }
    }
    checkLinks(originals)
    checkLinks(copies)
  }
}

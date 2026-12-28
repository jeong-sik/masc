import { scaleOf, tonics } from './harmony.mjs'
import { concertSignature, signatureFor } from './gp-concert-key.mjs'
import { children, field, integer, one, sameGpXml } from './gp-tree.mjs'

const octave = 12
const maxMidi = 127
const fifthsPerSemitone = 7
const lastInterval = 15
const major = signatureFor('major', 0).pitches
const diatonic = major.length
const mod = (n, divisor) => (n % divisor + divisor) % divisor
const pc = n => mod(n, octave)
const unisonOffsets = new Map([['perfect', 0], ['augmented', 1]])
const perfectOffsets = new Map([...unisonOffsets, ['diminished', -1]])
const majorOffsets = new Map([['major', 0], ['minor', -1], ['augmented', 1], ['diminished', -2]])

function checkDirection(direction) {
  if (direction !== -1 && direction !== 1) throw new Error('이조할 방향을 선택하세요.')
}

function offsets(number) {
  integer(number, 1, lastInterval, '음정')
  if (number === 1) return unisonOffsets
  return [0, 3, 4].includes((number - 1) % diatonic) ? perfectOffsets : majorOffsets
}

export function intervalQualities(number) {
  return [...offsets(number).keys()]
}

export function intervalSteps({ number, quality, direction }) {
  checkDirection(direction)
  const offset = offsets(number).get(quality)
  if (offset === undefined) throw new Error(number + '도에 맞는 음정의 성질을 선택하세요.')
  const degree = (number - 1) % diatonic
  const steps = Math.floor((number - 1) / diatonic) * octave + major[degree] + offset
  return steps === 0 ? 0 : direction * steps
}

function selectedKeys(tree, first, last) {
  integer(first, 0, tree.masters.length - 1, '첫 마디')
  integer(last, first, tree.masters.length - 1, '마지막 마디')
  const keys = []
  for (let bar = first; bar <= last; bar++) {
    const signature = concertSignature(tree.masters[bar])
    if (!signature) throw new Error((bar + 1) + '마디의 GP 조표와 장단조를 확인하세요.', { cause: { bar } })
    keys.push(signature)
  }
  return keys
}

export function degreeSteps(tree, { first, last }, { number, direction }) {
  integer(number, 2, lastInterval, '음정')
  checkDirection(direction)
  const keys = selectedKeys(tree, first, last)
  const advance = number - 1
  const octaves = Math.floor(advance / diatonic) * octave
  return (pitch, pos) => {
    integer(pitch, 0, maxMidi, '실음 MIDI 음높이')
    const bar = integer(pos.bar, first, last, '이조할 마디')
    const { pitches, key } = keys[bar - first]
    const index = pitches.indexOf(pc(pitch))
    if (index < 0) {
      let where = (bar + 1) + '마디'
      if (Number.isInteger(pos.voice)) where += ' ' + (pos.voice + 1) + '성부'
      if (Number.isInteger(pos.beat)) where += ' ' + (pos.beat + 1) + '번째 박'
      const mode = key.scale === 'major' ? '장조' : '자연단음계'
      throw new Error(where + ' · ' + key.tonic + ' ' + mode + '의 조표 밖 음입니다 (MIDI ' + pitch + ').', { cause: pos })
    }
    // Scale degrees start on the tonic, not necessarily C. Count whole
    // octaves first, then measure the remaining distance in the chosen direction.
    const end = pitches[mod(index + direction * advance, diatonic)]
    return direction * (octaves + pc(direction * (end - pitch)))
  }
}

// Seven fifths move one semitone modulo the octave. Prefer fewer signs.
// Keep the original spelling across octaves and use its side for a tie.
function movedFifths(fifths, step) {
  if (step % octave === 0) return fifths
  const distance = pc(fifths + fifthsPerSemitone * step)
  return distance > octave / 2 || distance === octave / 2 && fifths < 0 ? distance - octave : distance
}

const names = new Map(tonics.map(tonic => [tonic, scaleOf({ tonic, scale: 'major' }).notes[0]]))

export function shiftedTonic(name, step) {
  const root = names.get(name)
  if (!root) throw new Error('이조할 으뜸음을 확인하세요.')
  integer(step, -maxMidi, maxMidi, '반음 수')
  if (step % octave === 0) return name
  const target = pc(root.pc + step)
  const standard = signatureFor('major', movedFifths(0, target)).key.tonic
  if (!root.delta || !names.get(standard).delta) return standard
  for (const note of names.values()) if (note.pc === target && note.delta === root.delta) return note.name
  return standard
}

export function matchesPart(staff, bar, { key, fifths }) {
  const shift = staff.displayTranspositionPitch % octave
  if (!Number.isInteger(shift) || !signatureFor(key.scale, bar.keySignature) ||
      bar.keySignatureType !== Number(key.scale === 'minor')) return false
  if (shift === 0) return bar.keySignature === fifths
  // Transposing instruments may use an enharmonic written key.
  return pc(bar.keySignature + fifthsPerSemitone * shift) === pc(fifths)
}

function verifyParts(score, original, first, keys) {
  const lost = () => { throw new Error('이조할 트랙이나 보표가 바뀌었습니다.') }
  if (score.tracks.length !== original.tracks.length || score.masterBars.length !== original.masterBars.length) lost()
  for (const track of original.tracks) {
    const part = score.tracks[track.index]
    if (!part || part.staves.length !== track.staves.length) lost()
    for (const staff of track.staves) {
      const copy = part.staves[staff.index]
      if (!copy || copy.isPercussion !== staff.isPercussion || copy.displayTranspositionPitch !== staff.displayTranspositionPitch
          || copy.bars.length !== staff.bars.length || copy.bars.length !== score.masterBars.length) lost()
      if (staff.isPercussion) continue
      for (const bar of copy.bars) {
        const key = keys[bar.index - first], old = staff.bars[bar.index]
        if (key ? matchesPart(copy, bar, key)
          : bar.keySignature === old.keySignature && bar.keySignatureType === old.keySignatureType) continue
        const pos = { track: track.index, staff: staff.index, bar: bar.index }
        throw new Error((track.index + 1) + '번 트랙 ' + (staff.index + 1) + '번 보표 ' +
          (bar.index + 1) + '마디의 기보 조표가 실음과 맞지 않습니다.', { cause: pos })
      }
    }
  }
}

function sameMarks(a, b) {
  const source = children(a, 'Key'), target = children(b, 'Key')
  return source.length === target.length && source.every((mark, i) => sameGpXml(mark, target[i]))
}

export function planKeys(tree, score, { first, last }, step) {
  integer(step, -maxMidi, maxMidi, '반음 수')
  if (tree.masters.length !== score.masterBars.length) throw new Error('GP 마디와 조표의 수가 다릅니다.')
  const before = selectedKeys(tree, first, last)
  const after = before.map(({ key, fifths }) => signatureFor(key.scale, movedFifths(fifths, step)))
  verifyParts(score, score, first, before)
  return {
    count: after.filter((key, i) => key !== before[i]).length,
    change(draft, original) {
      if (original !== score || draft.masters.length !== tree.masters.length)
        throw new Error('악보가 바뀌었습니다. 이조할 조표를 다시 확인하세요.')
      for (const [i, target] of after.entries()) {
        const master = draft.masters[first + i]
        if (concertSignature(master) !== before[i]) throw new Error((first + i + 1) + '마디의 조표가 바뀌었습니다.')
        if (target !== before[i]) field(one(master, 'Key'), 'AccidentalCount', target.fifths)
      }
      return next => {
        if (next.tree.masters.length !== tree.masters.length) throw new Error('다시 연 악보의 마디 수가 바뀌었습니다.')
        for (const [bar, master] of next.tree.masters.entries()) {
          const expected = after[bar - first]
          if (expected ? concertSignature(master) !== expected : !sameMarks(tree.masters[bar], master))
            throw new Error((bar + 1) + '마디의 조표를 다시 읽지 못했습니다.')
        }
        verifyParts(next.score, score, first, after)
      }
    },
  }
}

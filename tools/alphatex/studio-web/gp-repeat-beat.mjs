import { addRational, rationalToNumber, subRational } from '../exact-time.mjs'
import { ordinaryRests, writtenCapacity } from './gp-capacity.mjs'
import { keepTies } from './gp-continuity.mjs'
import { alignVoices, editMeasure, rest } from './gp-rhythm.mjs'
import { noteAt, tieForward, tieMatches } from './gp-pitches.mjs'
import { attr, child, gpPlace, one, refs } from './gp-tree.mjs'
import { pitch, sameNote } from './gp-voice-assist-check.mjs'
import { quarterLength } from './musicxml-note.mjs'

const beatsAt = (score, pos) => score.tracks[pos.track].staves[pos.staff].bars[pos.bar]?.voices[pos.voice]?.beats ?? []
const length = beat => quarterLength(beat).map(BigInt)
// These also depend on the note that follows, which is another one after a copy.
const followed = ['isTieOrigin', 'isTieDestination', 'slideOutType', 'isHammerPullOrigin']
const own = pitch.filter(key => !followed.includes(key))
const isRest = beat => !beat.notes.length && !beat.graceType

// The rests that are left behind a copy. Inside a tuplet they are written in its ratio.
function restsFor(left, source) {
  if (left[0] <= 0n) return []
  const { hasTuplet, tupletNumerator: numerator, tupletDenominator: denominator } = source
  const inTuplet = hasTuplet && ordinaryRests([left[0] * BigInt(numerator), left[1] * BigInt(denominator)])
  if (inTuplet) return inTuplet.map(value => ({ ...value, numerator, denominator }))
  const rests = ordinaryRests(left)
  if (!rests) throw new Error('남는 자리를 쉼표로 적을 수 없는 길이입니다. 음 길이를 먼저 맞추세요.')
  return rests
}

function setTie(head, origin, destination) {
  const tie = child(head, 'Tie')
  tie.setAttribute('origin', String(origin))
  tie.setAttribute('destination', String(destination))
}

// A new row for the beat with its rhythm, strings and marks. It is struck, or held on from the beat it copies.
function copied(tree, score, from, tied) {
  const { pulse } = gpPlace(tree, score, from)
  const copy = tree.create('Beats', pulse)
  tree.setLinks(copy, 'Notes', refs(pulse, 'Notes').map(id => {
    if (id === '-1') return id
    const head = tree.create('Notes', tree.row('Notes', id))
    if (tied) setTie(head, false, true)
    else one(head, 'Tie')?.remove()
    return attr(head, 'id')
  }))
  return attr(copy, 'id')
}

// The beat gives up its place, with as many rests after it as the copy needs.
function replaced(row, target, need) {
  const taken = [target]
  let room = length(target)
  for (const next of row.slice(target.index + 1)) {
    if (subRational(room, need)[0] >= 0n || !isRest(next)) break
    taken.push(next)
    room = addRational(room, length(next))
  }
  if (subRational(room, need)[0] < 0n) throw new Error('다음 자리가 이 음보다 짧습니다. 길이를 줄이거나 박을 먼저 끼우세요.')
  keepTies(taken)
  return { count: taken.length, left: subRational(room, need) }
}

// Strikes a beat once more in the next place of its voice: the one at the cursor, or the last one
// when the cursor is on a rest. It takes the place of what is there. What it leaves over stays a
// rest, so that the bar keeps its length. After the last bar comes a new one.
export const repeatBeat = (current, pos) => nextBeat(current, pos, false)

// Holds the beat before the cursor on, into a rest or into the same note struck again. Once more lets it go.
export function tieBefore(current, pos) {
  const { score } = current, here = beatsAt(score, pos)[pos.beat], before = here?.previousBeat
  if (!before?.notes.length) throw new Error('바로 앞 박에 이을 음이 없습니다.')
  if (!here.notes.length) return nextBeat(current, pos, true)
  const note = noteAt(score, pos)
  const from = before.notes.findIndex(other => note && (note.isTieDestination ? other === note.tieOrigin : tieMatches(other, note)))
  if (from < 0) throw new Error('바로 앞 박에 같은 줄, 같은 높이의 음이 필요합니다.')
  return { change: tieForward({ ...pos, bar: before.voice.bar.index, beat: before.index, note: from }), move: {} }
}

function nextBeat({ score }, pos, tied) {
  const row = beatsAt(score, pos), here = row[pos.beat]
  let source = here
  while (source && !source.notes.length) source = source.previousBeat
  if (!source) throw new Error('되풀이할 음이 앞에 없습니다. 음을 먼저 넣으세요.')
  if (source.graceType) throw new Error('꾸밈음 다음의 본음을 고르세요.')
  if (tied && source.notes.some(note => note.isTieOrigin)) throw new Error('앞 음이 이미 다른 음으로 이어져 있습니다.')
  const meter = writtenCapacity(score, pos)
  if (meter.status === 'invalid') throw new Error(meter.reason)
  const goesOn = source === here && here.index === row.length - 1 && ['under', 'free'].includes(meter.status)
  const target = source !== here ? here : goesOn ? null : here.nextBeat
  const isNewBar = !goesOn && !target
  if (isNewBar && pos.bar !== score.masterBars.length - 1) throw new Error('다음 마디의 성부를 확인하세요.')
  const to = isNewBar ? { ...pos, bar: pos.bar + 1, beat: 0 } : goesOn ? { ...pos, beat: pos.beat + 1 }
    : { ...pos, bar: target.voice.bar.index, beat: target.index }
  const need = length(source)
  if (goesOn && meter.status === 'under' && rationalToNumber(need) > meter.remaining)
    throw new Error('이 마디에 남은 자리가 이 음보다 짧습니다. 길이를 먼저 줄이세요.')

  function change(tree, original, views, archive, engine) {
    const checkBar = isNewBar ? editMeasure(pos.bar, 'insert')(tree, original, views, archive, engine) : null
    const from = { ...pos, bar: source.voice.bar.index, beat: source.index }
    const id = copied(tree, original, from, tied)
    if (tied) source.notes.forEach(({ isTieDestination }, note) =>
      setTie(gpPlace(tree, original, { ...from, note }, 'note').head, true, isTieDestination))
    const { measure, line, beats, staffSlot } = gpPlace(tree, original, to, 'voice')
    if (!measure) throw new Error('보표의 마디가 없습니다.')
    const written = left => [id, ...restsFor(left, source).map(value => rest(tree, value))]
    if (!line) {
      // A voice that is not written in this bar yet gets the copy and rests to the end of the bar.
      const { numerator, denominator } = isNewBar ? meter : writtenCapacity(original, to)
      const voice = tree.create('Voices'), slots = refs(measure, 'Voices')
      tree.setLinks(voice, 'Beats', written(subRational([BigInt(numerator * 4), BigInt(denominator)], need)))
      while (slots.length < pos.voice) slots.push('-1')
      slots[pos.voice] = attr(voice, 'id')
      tree.setLinks(measure, 'Voices', slots)
      alignVoices(tree, staffSlot)
    } else {
      const ids = refs(line, 'Beats')
      if (goesOn) ids.splice(beats.at(-1) + 1, 0, id)
      else {
        const { count, left } = replaced(beatsAt(original, to), target, need)
        ids.splice(beats[to.beat], beats[to.beat + count - 1] - beats[to.beat] + 1, ...written(left))
      }
      tree.setLinks(line, 'Beats', ids)
    }
    return reopened => {
      checkBar?.(reopened)
      const heads = beatsAt(reopened.score, to)[to.beat]?.notes ?? []
      if (heads.length !== source.notes.length || heads.some((note, i) =>
        !sameNote(note, source.notes[i], own) || note.isTieDestination !== tied))
        throw new Error('다시 연 악보에서 되풀이한 음이 달라져 편집을 취소했습니다.')
    }
  }
  return { change, move: { bar: to.bar, beat: to.beat, note: Math.max(0, Math.min(pos.note, source.notes.length - 1)) } }
}

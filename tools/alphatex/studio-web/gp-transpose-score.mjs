import { assignHarmony } from './gp-harmony-edit.mjs'
import { selectedBars } from './gp-selection.mjs'
import { integer } from './gp-tree.mjs'
import { planTransposition, transpositionRange } from './gp-transpose.mjs'
import { selectedStaff } from './gp-transpose-instrument.mjs'
import { degreeSteps, intervalSteps, planKeys, shiftedTonic } from './gp-transpose-keys.mjs'
import { planChordShift, shiftedChord } from './gp-transpose-chords.mjs'

function targets(score, pos, scope) {
  const staff = selectedStaff(score, pos)
  switch (scope) {
    case 'staff': return [staff]
    case 'track': return staff.track.staves
    case 'score': return score.tracks.flatMap(track => track.staves)
    default: throw new Error('이조할 보표나 트랙을 선택하세요.')
  }
}

function passage(score, pos, range) {
  const end = score.masterBars.length - 1
  if (range === 'all') return { first: 0, last: end }
  if (range !== 'selected') throw new Error('이조할 마디를 고르세요.')
  integer(pos.bar, 0, end, '마디')
  if (pos.anchor !== undefined) integer(pos.anchor, 0, end, '선택 시작 마디')
  return selectedBars(pos)
}

function shiftOf(tree, span, interval) {
  let step
  switch (interval.kind) {
    case 'degrees': return degreeSteps(tree, span, interval)
    case 'semitones': step = integer(interval.value, -127, 127, '반음 수'); break
    case 'interval': step = intervalSteps(interval); break
    default: throw new Error('이조할 음정의 종류를 선택하세요.')
  }
  if (!step) throw new Error('음높이가 달라지는 음정을 선택하세요.')
  return step
}

function transposeChoices(tree, { first, last }, step) {
  const moves = []
  for (let bar = first; bar <= last; bar++) {
    const original = tree.harmony.get(tree.masters[bar])
    let apply
    if (original) {
      const tonic = shiftedTonic(original.tonic, step)
      const chord = original.chord === null ? null : shiftedChord(original.chord, step)
      if (tonic !== original.tonic || chord !== original.chord)
        apply = assignHarmony({ first: bar, last: bar }, { ...original, tonic, chord })
    }
    moves.push({ bar, original, apply })
  }
  return {
    count: moves.filter(row => row.apply).length,
    change(draft) {
      // A saved Studio harmony change can keep the same GP score instance.
      for (const { bar, original, apply } of moves) {
        if (draft.harmony.get(draft.masters[bar]) !== original)
          throw new Error('작곡 설정이 바뀌었습니다. 이조할 구간을 다시 확인하세요.')
        apply?.(draft)
      }
    },
  }
}

function partProblem(staff, error) {
  const where = (staff.track.index + 1) + '번 트랙 ' + (staff.index + 1) + '번 보표'
  return new Error(where + ' · ' + error.message, { cause: error })
}

function plannedPart(tree, score, staff, span, step, chords) {
  const { first, last } = span
  const pos = { track: staff.track.index, staff: staff.index, bar: first, anchor: last }
  const measures = staff.bars.slice(first, last + 1)
  const any = predicate => measures.some(bar => bar.voices.some(voice => voice.beats.some(predicate)))
  const pitched = any(beat => beat.notes.length > 0)
  const chart = chords && any(beat => beat.chordId)
  if (!pitched && !chart && !measures.some(bar => bar.simileMark)) return null
  try {
    if (!pitched) transpositionRange(staff, pos)
    const notes = pitched ? planTransposition(tree, score, pos, step) : null
    const symbols = chart ? planChordShift(tree, score, staff, span, step) : null
    if (!notes && !symbols?.count) return null
    return { notes, symbols }
  } catch (error) { throw partProblem(staff, error) }
}

// Every plan sees the same source objects. Run the writes against one
// copy-on-write GPIF tree, then validate the reopened score once per plan.
export function planScoreShift(tree, score, pos, { scope, range, interval, chords, keys, harmony }) {
  if (![chords, keys, harmony].every(value => typeof value === 'boolean'))
    throw new Error('조표, 코드와 작곡 설정을 함께 옮길지 확인하세요.')
  if (scope !== 'score' && (keys || harmony))
    throw new Error('모든 트랙에 공통인 조표와 작곡 설정은 전체 트랙을 고른 뒤 옮기세요.')
  const span = passage(score, pos, range)
  const step = shiftOf(tree, span, interval)
  if (typeof step === 'function' && (chords || keys || harmony))
    throw new Error('온음계 이조에서는 코드, 조표와 작곡 설정을 옮길 수 없습니다.')
  const staffPlans = targets(score, pos, scope)
    .filter(staff => !staff.isPercussion)
    .map(staff => plannedPart(tree, score, staff, span, step, chords))
    .filter(Boolean)
  if (!staffPlans.length) throw new Error('이 구간에 옮길 음표나 코드가 없습니다.')
  const signature = keys ? planKeys(tree, score, span, step) : null
  const choices = harmony ? transposeChoices(tree, span, step) : null
  const sum = get => staffPlans.reduce((count, part) => count + (get(part) ?? 0), 0)
  const edits = [...staffPlans.flatMap(part => [part.notes, part.symbols]), signature, choices].filter(Boolean)
  return {
    ...span, staves: staffPlans.length,
    pitches: sum(part => part.notes?.pitches), positions: sum(part => part.notes?.positions),
    sample: staffPlans.find(part => part.notes?.sample)?.notes.sample,
    chords: sum(part => part.symbols?.count), keys: signature?.count ?? 0, harmony: choices?.count ?? 0,
    change(draft, original, views, archiveId, engine) {
      if (original !== score) throw new Error('악보가 바뀌었습니다. 이조할 구간을 다시 확인하세요.')
      const checks = edits.map(edit => edit.change(draft, original, views, archiveId, engine))
      return next => { for (const check of checks) check?.(next) }
    },
  }
}

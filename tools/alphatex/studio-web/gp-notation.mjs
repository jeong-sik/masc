import { beatIn, beatSpan, isBeatRange } from './gp-beat-selection.mjs'
import { beatMarks, setMark } from './gp-marks.mjs'
import { address, beatBatch } from './gp-notation-beats.mjs'
import { firstTime } from './gp-notation-timer.mjs'
import { selectedStaff, writtenInstrument } from './gp-transpose-instrument.mjs'
import { append, attr, child, children, field, gpPlace, integer, one, setProperty } from './gp-tree.mjs'
import { checkVoices } from './gp-voice-assist-check.mjs'

const stem = beatMarks.find(item => item.key === 'UserTransposedPitchStemOrientation')
export const stemOptions = { auto: '자동', invert: '자동 방향 반전', ...stem.options }
export const beamOptions = { auto: '자동', join: '묶기', split: '나누기', secondary: '두 번째 빔부터 나누기' }
export const barreOptions = { none: '없음', full: '전체 바레', half: '부분 바레' }

// GPIF stores these three independent flags alongside other data such
// as brush duration. Only replace the flag the musician changed.
const beamId = '1124204546', secondaryId = '1124204552', invertId = '1124204545'
function flag(pulse, id, value) {
  const list = one(pulse, 'XProperties')
  const current = children(list, 'XProperty').filter(entry => attr(entry, 'id') === id)
  if (current.length > 1) throw new Error('같은 기보 기호가 한 박에 여러 번 들어 있습니다.')
  if (value === null) {
    current[0]?.remove()
    return
  }
  const entry = current[0] ?? append(child(pulse, 'XProperties'), 'XProperty')
  entry.setAttribute('id', id)
  field(entry, 'Int', value)
}

function beamModes({ model: { BeatBeamingMode: value } }) {
  return { auto: value.Auto, join: value.ForceMergeWithNext, split: value.ForceSplitToNext,
    secondary: value.ForceSplitOnSecondaryToNext }
}

export function notationFields(beat, engine) {
  return {
    beam: Object.keys(beamOptions).find(key => beamModes(engine)[key] === beat.beamingMode),
    stem: beat.preferredBeamDirection === null ? beat.invertBeamDirection ? 'invert' : 'auto'
      : beat.preferredBeamDirection === engine.rendering.BeamDirection.Up ? 'Upward' : 'Downward',
    shape: !beat.isBarre ? 'none' : beat.barreShape === engine.model.BarreShape.Full ? 'full' : 'half',
    fret: beat.barreFret,
  }
}

export function notationBeats(score, pos, single) {
  const staff = selectedStaff(score, pos)
  integer(pos.voice, 0, 3, '성부')
  integer(pos.bar, 0, staff.bars.length - 1, '마디')
  const beat = beatIn(score, pos)
  if (!beat || beat.isEmpty) throw new Error('기호를 표시할 박을 고르세요.')
  if (single) return [beat]
  const anchor = integer(pos.anchor ?? pos.bar, 0, staff.bars.length - 1, '선택 시작 마디')
  const range = isBeatRange(pos)
  if (!range && anchor === pos.bar) return [beat]
  const { start, end } = range ? beatSpan(pos) : {
    start: { bar: Math.min(anchor, pos.bar), beat: 0 }, end: { bar: Math.max(anchor, pos.bar), beat: Infinity },
  }
  if (range && (!beatIn(score, start) || !beatIn(score, end))) throw new Error('선택의 양 끝 박을 확인하세요.')
  const beats = []
  for (const bar of staff.bars.slice(start.bar, end.bar + 1)) {
    if (bar.simileMark) throw new Error('마디 반복 기호를 제외하고 박을 선택하세요.')
    for (const item of bar.voices[pos.voice]?.beats ?? []) {
      if (item.isEmpty || bar.index === start.bar && item.index < start.beat ||
          bar.index === end.bar && item.index > end.beat) continue
      beats.push(item)
    }
  }
  return beats
}

function spec(tree, score, pos, key, value, engine) {
  const { model, rendering } = engine
  if (key === 'timer' && typeof value === 'boolean') {
    const timer = value ? firstTime(score, engine, pos) : null
    return { patch: { showTimer: value, timer }, write: pulse => field(pulse, 'Timer', timer) }
  }
  if (key === 'slash' && typeof value === 'boolean')
    return { patch: { slashed: value }, mark: ['Slashed', value] }
  if (key === 'stem' && typeof value === 'string' && Object.hasOwn(stemOptions, value)) {
    const preferred = { Upward: rendering.BeamDirection.Up, Downward: rendering.BeamDirection.Down }
    const explicit = Object.hasOwn(preferred, value)
    return { patch: { preferredBeamDirection: explicit ? preferred[value] : null, invertBeamDirection: value === 'invert' },
      mark: [stem.key, explicit ? value : ''], write(pulse) {
        flag(pulse, invertId, value === 'invert' ? 1 : null)
        field(pulse, 'TransposedPitchStemOrientation', explicit ? value : null)
      } }
  }
  if (key === 'beam' && typeof value === 'string' && Object.hasOwn(beamOptions, value)) {
    return { patch: { beamingMode: beamModes(engine)[value] }, write(pulse) {
      flag(pulse, beamId, value === 'join' ? 1 : value === 'split' ? 2 : null)
      flag(pulse, secondaryId, value === 'secondary' ? 1 : null)
    } }
  }
  if (key === 'barre' && typeof value?.shape === 'string' && Object.hasOwn(barreOptions, value.shape)) {
    const clear = value.shape === 'none'
    const shape = clear ? model.BarreShape.None : value.shape === 'half' ? model.BarreShape.Half : model.BarreShape.Full
    if (!clear) {
      const instrument = writtenInstrument(tree, score, pos)
      if (!instrument) throw new Error('줄과 프렛이 있는 보표에 바레를 표시할 수 있습니다.')
      integer(value.fret, 1, instrument.frets - instrument.capo, '카포 기준 바레 프렛')
    }
    return { patch: { barreShape: shape, barreFret: clear ? -1 : value.fret }, write(pulse) {
      setProperty(pulse, 'BarreFret', 'Fret', clear ? null : value.fret)
      setProperty(pulse, 'BarreString', 'String', clear ? null : value.shape === 'half' ? 1 : 0)
    } }
  }
  throw new Error('기보 기호와 값을 다시 선택하세요.')
}

export function beamEdges(beats, value, { model: { Duration } }) {
  const within = new Set(beats)
  const edges = beats.length === 1 ? beats : beats.filter(beat =>
    beat.nextBeat?.voice === beat.voice && within.has(beat.nextBeat))
  if (value === 'auto') return edges
  const shortest = value === 'secondary' ? Duration.Sixteenth : Duration.Eighth
  for (const beat of edges) {
    const next = beat.nextBeat
    if (next?.voice !== beat.voice || beat.graceType || next.graceType ||
        beat.duration < shortest || next.duration < shortest || beat.deadSlapped || next.deadSlapped)
      throw new Error((beat.voice.bar.index + 1) + '마디에서 연속된 ' + shortest + '분음표나 더 짧은 음표를 고르세요.')
  }
  return edges
}

const symbols = ['showTimer', 'timer', 'slashed', 'preferredBeamDirection', 'invertBeamDirection',
  'beamingMode', 'barreShape', 'barreFret']

export function markNotation(pos, key, value) {
  return (tree, score, _views, _archiveId, engine) => {
    let beats = notationBeats(score, pos, key === 'timer')
    const { patch, mark, write } = spec(tree, score, pos, key, value, engine)
    if (key === 'beam') beats = beamEdges(beats, value, engine)
    if (key === 'slash' && value) beats = beats.filter(beat => beat.notes.length)
    if (!beats.length) throw new Error('선택한 구간에 이 기호를 표시할 박이 없습니다.')
    const fields = Object.keys(patch)
    beats = beats.filter(beat => fields.some(k => beat[k] !== patch[k]))
    if (!beats.length) throw new Error('선택한 박에 이미 같은 기호가 적용되어 있습니다.')
    const targets = new Set(beats), indexed = beatBatch(tree)
    for (const beat of beats) {
      const point = address(beat)
      if (mark) setMark(point, ...mark)(indexed, score)
      if (write) {
        const { pulse } = gpPlace(indexed, score, point, 'beat')
        if (!pulse) throw new Error('기보 파일에서 박을 찾을 수 없습니다.')
        write(pulse)
      }
    }
    return next => {
      checkVoices(score, {})(next)
      for (const track of score.tracks) for (const staff of track.staves) for (const bar of staff.bars)
        for (const voice of bar.voices) for (const beat of voice.beats) {
          const after = beatIn(next.score, address(beat))
          if (!after || symbols.some(k => after[k] !== (targets.has(beat) && Object.hasOwn(patch, k) ? patch[k] : beat[k])))
            throw new Error((bar.index + 1) + '마디의 기호를 다시 읽지 못해 편집을 취소했습니다.')
        }
    }
  }
}

import { byTime, offsetIn, stepped, stripAt, writtenBars } from '../score-mix.mjs'
import { editMix } from './gp-mix-edit.mjs'
import { editSound, initialSound, soundPoints } from './gp-sound-change.mjs'
import { setAutomation, tempoAt } from './gp-measures.mjs'
import { children, field, one, textOf } from './gp-tree.mjs'
import { instrumentName } from './instruments.mjs'

export const laneNames = { volume: '음량', pan: '좌우', sound: '악기', tempo: '빠르기' }

const same = (a, b) => byTime(a,b) === 0
const time = node => ({ bar: Number(textOf(node, 'Bar')), position: Number(textOf(node, 'Position')) })
function tempoNodes(tree) {
  const group = one(one(tree.root, 'MasterTrack'), 'Automations')
  return children(group, 'Automation').filter(node => textOf(node, 'Type') === 'Tempo')
}

function tempos(tree, engine) {
  return tempoNodes(tree).map(node => {
    const { bar, position } = time(node)
    const { bpm, linear, unit } = tempoAt(tree, bar, position)
    const factor = engine.model.Automation.buildTempoAutomation(false, 0, 1, Number(unit)).value
    const value = Number(bpm) * factor
    if (!bpm || !Number.isFinite(value) || value <= 0 || !Number.isFinite(position) || position < 0 || position >= 1
        || !tree.masters[bar]) throw new Error('원래 빠르기 지점의 위치와 값을 확인하세요.')
    return { bar, position, value, linear, unit, factor }
  }).sort(byTime)
}

function editTempo(prior, next) {
  return (tree, score, views, archiveId, engine) => {
    const list = tempos(tree, engine)
    const here = prior && list.find(p => same(p, prior))
    if (prior && (!here || here.value !== prior.value || here.linear !== prior.linear))
      throw new Error('빠르기 지점이 바뀌었습니다. 다시 선택하세요.')
    if (next && list.some(p => p !== here && same(p, next))) throw new Error('이미 빠르기 지점이 있는 위치입니다.')
    if (here && next && !same(here, next)) {
      // Keep original text, unit and visibility with the marker as it moves.
      const node = tempoNodes(tree).find(n => same(time(n), here))
      field(node, 'Bar', next.bar)
      field(node, 'Position', next.position)
    }
    const p = next ?? prior
    setAutomation(p, 'Tempo', p.position, next ? next.value / (here?.factor ?? 1) : null,
      next?.linear, here?.unit ?? '2')(tree, score)
    const nodes = tempoNodes(tree)
    const sorted = nodes.toSorted((a, b) => byTime(time(a), time(b)))
    const placeholders = nodes.map(node => {
      const gap = tree.doc.createTextNode('')
      node.replaceWith(gap)
      return gap
    })
    sorted.forEach((node, i) => placeholders[i].replaceWith(node))
    const points = tempos(tree, engine)
    stepped(points, writtenBars(score))
    return reopened => {
      if (points.some(point => !reopened.score.masterBars[point.bar]?.tempoAutomations.some(event =>
        event.ratioPosition === point.position && Math.abs(event.value - point.value) < 1e-7 && event.isLinear === point.linear)))
        throw new Error('다시 연 사본의 빠르기나 변화 방식이 달라 편집을 취소했습니다.')
    }
  }
}

export function automationLane(current, engine, track, kind) {
  const { score, tree } = current
  const bars = writtenBars(score)
  const based = { bars, track, kind, min: 0, max: 127, describe: String }
  switch (kind) {
    case 'sound':
      return { ...based, base: initialSound(tree, score, track).value, points: soundPoints(tree, score, track),
        describe: value => value + ' · ' + instrumentName(value, false),
        edit: (before, after) => editSound(track, before, after) }
    case 'volume':
    case 'pan':
      return { ...based, base: stripAt(score.tracks[track], kind),
        points: current.mix.filter(p => p.track === track && p.kind === kind),
        edit: (before, after) => editMix(before, after && { ...after, track, kind }) }
    case 'tempo': {
      const points = tempos(tree, engine)
      const limits = points.reduce((n, p) => Math.max(n, p.value), score.tempo)
      return { ...based, base: score.tempo, min: 10, max: Math.max(240, Math.ceil(limits)),
        points, describe: value => value + ' BPM', edit: editTempo }
    }
    default: throw new Error('바꿀 믹스 항목을 선택하세요.')
  }
}

export function valueAt(lane, pos) {
  const { points, bars, base } = lane
  const index = points.findLastIndex(p => byTime(p, pos) <= 0)
  if (index < 0) return base
  const previous = points[index], next = points[index + 1]
  if (!previous.linear || !next) return previous.value
  const tick = p => bars[p.bar].tick + offsetIn(bars[p.bar], p.position)
  const until = tick(next) - tick(previous)
  return previous.value + (until ? Math.trunc((next.value - previous.value) * (tick(pos) - tick(previous)) / until) : 0)
}

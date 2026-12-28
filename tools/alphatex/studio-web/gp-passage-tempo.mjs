import { byTime } from '../score-mix.mjs'
import { tempoNodes } from './gp-automation.mjs'
import { checkedBpm, readTempo, tempoUnits, writeAutomation, writeTempo } from './gp-measures.mjs'
import { child, integer, one, textOf } from './gp-tree.mjs'

const crossing = '구간 경계를 지나는 빠르기 변화가 있습니다. 변화의 양쪽 지점을 함께 고르세요.'

function marks(tree) {
  const result = tempoNodes(tree).map(node => {
    const bar = integer(Number(textOf(node, 'Bar')), 0, tree.masters.length - 1, '빠르기의 마디 번호')
    const position = Number(textOf(node, 'Position'))
    const { bpm, unit, linear } = readTempo(node)
    if (!Number.isFinite(position) || position < 0 || position >= 1 ||
        !Number.isFinite(Number(bpm)) || Number(bpm) <= 0 || !Object.hasOwn(tempoUnits, unit))
      throw new Error((bar + 1) + '마디의 빠르기 지점을 확인하세요.')
    return { bar, position, bpm: Number(bpm), unit, linear }
  })
  for (let i = 1; i < result.length; i++) {
    if (byTime(result[i - 1], result[i]) >= 0) throw new Error('곡의 빠르기 지점 순서와 중복을 확인하세요.')
  }
  return result
}

function grid(master) {
  if (master.isFreeTime || master.isAnacrusis)
    throw new Error('자유 박자와 못갖춘마디의 빠르기를 다른 창에 옮길 수 없습니다.')
  return { numerator: master.timeSignatureNumerator, denominator: master.timeSignatureDenominator,
    duration: master.calculateDuration() }
}

function steady(previous, score) {
  if (previous?.linear) throw new Error(crossing)
  return { position: 0, bpm: checkedBpm(previous?.bpm ?? score.tempo), unit: previous?.unit ?? '2', linear: false }
}

// A passage starting after a tempo mark inherits its value, including
// the reference note. Never extrapolate part of an accelerando.
export function copyTempo({ tree, score }, first, last) {
  const result = score.masterBars.slice(first, last + 1).map(master => ({ ...grid(master), points: [] }))
  const events = marks(tree)
  let prior
  for (const { bar, ...point } of events) {
    if (bar > last) break
    if (bar < first) prior = point
    else result[bar - first].points.push(point)
  }
  const opening = result[0].points
  if (opening[0]?.position !== 0) opening.unshift(steady(prior, score))
  if (events.findLast(event => event.bar <= last)?.linear) throw new Error(crossing)
  return result
}

function sameTempo(a, b) {
  return a.bpm === b.bpm && a.unit === b.unit && a.linear === b.linear
}

function pointNode(doc, event) {
  const node = doc.createElement('Automation')
  writeAutomation(node, 'Tempo', event.bar, event.position, event.linear, true)
  writeTempo(node, event.bpm, event.unit)
  return node
}

export function tempoBytes(tree, rows, size) {
  // Bar zero uses one digit. Even that minimum representation must fit.
  let bytes = 0
  for (const row of rows) for (const point of row.points)
    bytes += size(pointNode(tree.doc, { ...point, bar: 0 }))
  return bytes
}

function replaceTempo(tree, first, end, incoming) {
  const group = child(one(tree.root, 'MasterTrack'), 'Automations')
  let next
  for (const node of tempoNodes(tree)) {
    const bar = Number(textOf(node, 'Bar'))
    if (bar >= end) { next = node; break }
    if (bar >= first) node.remove()
  }
  const fragment = tree.doc.createDocumentFragment()
  for (const event of incoming) fragment.appendChild(pointNode(tree.doc, event))
  group.insertBefore(fragment, next ?? null)
}

// Plan the entire replacement before changing the draft. A boundary
// restoration belongs to the destination and is never repeated as part
// of the copied bars.
export function planTempo({ tree, score }, rows, first, end) {
  const existing = marks(tree)
  const before = existing.filter(point => point.bar < first)
  const after = existing.filter(point => point.bar >= end)
  if (before.at(-1)?.linear) throw new Error(crossing)
  const incoming = []
  for (let bar = first; bar < end; bar++) {
    const source = rows[(bar - first) % rows.length], target = grid(score.masterBars[bar])
    if (source.numerator !== target.numerator || source.denominator !== target.denominator ||
        source.duration !== target.duration)
      throw new Error((bar + 1) + '마디의 박자표나 기보 길이가 달라 빠르기를 옮길 수 없습니다.')
    for (const point of source.points) incoming.push({ ...point, bar })
  }

  const count = incoming.length
  if (end < score.masterBars.length && !(after[0]?.bar === end && after[0].position === 0)) {
    const original = steady(existing.findLast(point => point.bar < end), score)
    if (!sameTempo(original, incoming.at(-1))) incoming.push({ ...original, bar: end })
  }
  const expected = [...before, ...incoming, ...after]
  return {
    summary: '빠르기 ' + count + '곳 교체' + (count < incoming.length ? ' · ' + (end + 1) + '마디에서 원래 빠르기 복원' : ''),
    apply(draft) { replaceTempo(draft, first, end, incoming) },
    verify(next, engine) {
      const actual = marks(next.tree)
      if (actual.length !== expected.length || actual.some((p, i) => byTime(p, expected[i]) || !sameTempo(p, expected[i])) ||
          first && next.score.tempo !== score.tempo)
        throw new Error('다시 연 악보의 빠르기 지점이나 시작 빠르기가 달라졌습니다.')
      let master, positions
      for (const event of incoming) {
        const { bar, position, linear, bpm, unit } = event
        if (bar !== master) {
          master = bar
          positions = new Map(next.score.masterBars[bar].tempoAutomations.map(point => [point.ratioPosition, point]))
        }
        const wanted = engine.model.Automation.buildTempoAutomation(linear, position, bpm, Number(unit))
        const point = positions.get(position)
        if (!point || point.value !== wanted.value || point.isLinear !== linear)
          throw new Error((bar + 1) + '마디의 빠르기 변화를 다시 읽지 못했습니다.')
      }
    },
  }
}

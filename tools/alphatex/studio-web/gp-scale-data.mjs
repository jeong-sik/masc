import { attr, children, gpPlace, integer, one, refs } from './gp-tree.mjs'
import { editBeat } from './gp-rhythm.mjs'

export const scalePath = 'Content/MascStudioScales.json'
export const symbols = { dot: '원', square: '네모', diamond: '마름모', triangle: '세모' }
export const maxDiagramFrets = 24
export const maxLabel = 3
export const pointId = ({ string, fret }) => string + ':' + fret

const invalid = () => { throw new Error('음계도의 이름과 프렛, 표시 기호를 확인하세요.') }
const color = value => typeof value === 'string' && /^#[\da-f]{6}$/iu.test(value)
function label(value, length) {
  if (typeof value !== 'string' || [...value].length > length || /[\p{Cc}]/u.test(value)) invalid()
  return value
}

export function checkedDiagram(input) {
  if (!input || !Array.isArray(input.points) || typeof input.vertical !== 'boolean' || typeof input.markers !== 'boolean')
    invalid()
  const { strings, first, frets, vertical, markers } = input
  const name = label(input.name, 80).trim()
  if (!name) invalid()
  integer(strings, 1, 16, '음계도의 줄 수')
  integer(first, 0, 127, '시작 프렛')
  integer(frets, 1, Math.min(maxDiagramFrets, 128 - first), '표시하는 프렛 수')
  const seen = new Set()
  const points = input.points.map(p => {
    if (!p || !color(p.fill) || !color(p.ink) || typeof p.symbol !== 'string' ||
        !Object.hasOwn(symbols, p.symbol) || seen.has(pointId(p))) invalid()
    integer(p.string, 1, strings, '줄')
    integer(p.fret, first, first + frets - 1, '프렛')
    seen.add(pointId(p))
    return Object.freeze({ string: p.string, fret: p.fret, symbol: p.symbol, fill: p.fill,
      ink: p.ink, text: label(p.text, maxLabel) })
  })
  return Object.freeze({ name, strings, first, frets, vertical, markers, points: Object.freeze(points) })
}

// An edited archive may still contain detached table rows. Only attach
// Studio diagrams to beats reached by a staff through a current master bar.
function reachable(tree) {
  const found = new Set()
  for (const master of children(one(tree.root, 'MasterBars'), 'MasterBar'))
    for (const id of refs(master, 'Bars'))
      for (const voice of refs(tree.row('Bars', id), 'Voices'))
        for (const beat of refs(tree.row('Voices', voice), 'Beats'))
          if (beat !== '-1') found.add(beat)
  return found
}

export function scaleRows(tree) {
  if (!tree.diagrams.size) return []
  const used = reachable(tree)
  return [...tree.diagrams].flatMap(([beat, diagram]) => used.has(beat) ? [{ beat, diagram }] : [])
}

export function readScaleRows(tree, bytes) {
  if (!bytes) return
  const list = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes))
  if (!Array.isArray(list)) invalid()
  const used = reachable(tree)
  for (const item of list) {
    if (!item || typeof item.beat !== 'string' || !used.has(item.beat) || tree.diagrams.has(item.beat))
      throw new Error('음계도가 연결된 박을 구별할 수 없습니다.')
    tree.diagrams.set(item.beat, checkedDiagram(item.diagram))
  }
}

export function atDiagram(tree, score, pos) {
  const { pulse } = gpPlace(tree, score, pos)
  return tree.diagrams.get(attr(pulse, 'id'))
}

function sameDiagram(a, b) {
  if (!a || !b) return a === b
  const details = ['name', 'strings', 'first', 'frets', 'vertical', 'markers']
  const style = ['string', 'fret', 'symbol', 'fill', 'ink', 'text']
  return details.every(key => a[key] === b[key]) && a.points.length === b.points.length &&
    a.points.every((point, i) => style.every(key => point[key] === b.points[i][key]))
}

export function setDiagram(pos, input) {
  return (tree, score) => {
    const { staff, bar, pulse } = gpPlace(tree, score, pos)
    if (!staff.isStringed || staff.isPercussion || bar.simileMark)
      throw new Error('줄과 프렛이 있는 마디에 음계도를 붙일 수 있습니다.')
    const diagram = input === null ? null : checkedDiagram(input)
    if (diagram && diagram.strings !== staff.tuning.length) throw new Error('보표와 음계도의 줄 수가 다릅니다.')
    if (!diagram && !tree.diagrams.has(attr(pulse, 'id'))) throw new Error('이 박에는 음계도가 없습니다.')
    if (!pulse) editBeat(pos, 'insert', { duration: 'Whole' })(tree, score)
    const target = gpPlace(tree, score, pos, 'beat').pulse
    if (!target) throw new Error('음계도를 표시할 박을 찾지 못했습니다.')
    const id = attr(target, 'id')
    if (diagram) tree.diagrams.set(id, diagram)
    else tree.diagrams.delete(id)
    return next => {
      const after = atDiagram(next.tree, next.score, pos) ?? null
      if (!sameDiagram(after, diagram))
        throw new Error('다시 연 음계도가 달라 변경을 취소했습니다.')
    }
  }
}

import { children, field, one, textOf } from './gp-tree.mjs'

// Removing a destination can make the following same-string note borrow a
// different fret. A connected pair must move, disappear or be copied together.
export function keepTies(beats) {
  const range = new Set(beats)
  for (const beat of range) for (const note of beat.notes) {
    if ((note.isTieOrigin && !range.has(note.tieDestination?.beat)) ||
        (note.isTieDestination && !range.has(note.tieOrigin?.beat)))
      throw new Error('선택한 구간 밖으로 이어진 붙임줄을 먼저 풀거나 두 음을 함께 선택하세요.')
  }
}

export function writtenBeats(score, first, last = first) {
  return score.tracks.flatMap(t => t.staves.flatMap(s => s.bars.slice(first, last + 1)
    .flatMap(b => b.voices.flatMap(v => v.beats))))
}

export const carries = new Set(['Tempo', 'Sound', 'SustainPedal', 'Volume', 'Pan', 'Balance'])
export function point(node) {
  const nested = one(one(node, 'Value'), 'BarIndex')
  const outer = one(node, 'Bar')
  const index = Number((nested ?? outer)?.textContent)
  if (!Number.isInteger(index)) return null
  const position = Number(textOf(node, 'Position'))
  if (!Number.isFinite(position)) throw new Error('마디 안의 변화 위치를 읽지 못했습니다.')
  return { node, index, position, type: textOf(node, 'Type'), nested, outer }
}

export function move(event, index) {
  for (const target of [event.nested, event.outer])
    if (target && Number(target.textContent) === event.index) target.textContent = String(index)
}

// Resolve each part separately. A sound change in one track cannot supersede
// another's. Sync points describe an instant and do not continue across a cut.
export function relocateEvents(tree, index, delta) {
  const following = index + Math.max(0, -delta)
  const keepNext = following < tree.masters.length
  for (const group of tree.doc.getElementsByTagName('Automations')) {
    const points = children(group, 'Automation').map(point).filter(Boolean)
    const surviving = new Map()
    for (const event of points) {
      if (!keepNext || !carries.has(event.type) || event.index < index || event.index > following) continue
      if (event.index === following && event.position !== 0) continue
      const old = surviving.get(event.type)
      if (!old || old.index < event.index || old.index === event.index && old.position <= event.position)
        surviving.set(event.type, event)
    }
    for (const event of points) {
      if (event.index < index) continue
      if (event.index >= following) move(event, event.index + delta)
      else if (surviving.get(event.type) === event) {
        move(event, index)
        field(event.node, 'Position', 0)
      } else event.node.remove()
    }
  }
}

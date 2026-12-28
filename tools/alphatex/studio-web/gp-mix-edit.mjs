import { checkedMix, mixLanes, samePoint, writtenBars } from '../score-mix.mjs'
import { children, one, refs } from './gp-tree.mjs'

// Archive points carry indexes. During a transaction they refer to master
// elements and track ids so moving a track or inserting a bar cannot silently
// retarget a change. Never attach Studio properties to the GPIF document.
export function bindMix(tree, settings) {
  tree.mix = new WeakMap()
  for (const { bar, track, ...point } of settings) {
    const master = tree.masters[bar]
    const rows = tree.mix.get(master) ?? []
    rows.push({ ...point, id: tree.order[track] })
    tree.mix.set(master, rows)
  }
  return tree
}

export function mixOf(tree) {
  const order = refs(one(tree.root, 'MasterTrack'), 'Tracks')
  const slots = new Map(order.map((id, index) => [id, index]))
  const masters = children(one(tree.root, 'MasterBars'), 'MasterBar')
  const rows = masters.flatMap((master, bar) =>
    (tree.mix.get(master) ?? []).flatMap(({ id, ...p }) => slots.has(id) ? [{ ...p, bar, track: slots.get(id) }] : []))
  return checkedMix(rows, order.length, masters.length)
}

export function copyStrip(tree, from, to) {
  const kit = tree.drumMix.get(from)
  if (kit) tree.drumMix.set(to, kit)
  const style = tree.interpretation.get(from)
  if (style) tree.interpretation.set(to, style)
  for (const master of tree.masters) {
    const rows = tree.mix.get(master)
    if (rows) rows.push(...rows.filter(r => r.id === from).map(row => ({ ...row, id: to })))
  }
}

export function copyMix(source, from, target, to) {
  const rows = source.mix.get(from)
  if (rows) target.mix.set(to, rows.map(row => ({ ...row })))
}

export function editMix(prior, next) {
  return (tree, score) => {
    const rows = mixOf(tree)
    if (prior) {
      const index = rows.findIndex(p => samePoint(p, prior) && p.value === prior.value && p.linear === prior.linear)
      if (index < 0) throw new Error('변화 지점이 바뀌었습니다. 다시 고르세요.')
      rows.splice(index, 1)
    }
    if (next) rows.push(next)
    if (!prior && !next) throw new Error('바꿀 지점을 선택하세요.')
    const ordered = checkedMix(rows, tree.order.length, tree.masters.length)
    mixLanes(ordered, writtenBars(score))
    bindMix(tree, ordered)
    return current => {
      if (current.mix.length !== ordered.length || current.mix.some((row, i) =>
        !samePoint(row, ordered[i]) || row.value !== ordered[i].value || row.linear !== ordered[i].linear))
        throw new Error('다시 연 사본의 믹스가 달라 변경을 취소했습니다.')
    }
  }
}

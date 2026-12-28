import { attr, one, refs } from './gp-tree.mjs'

const links = { Bars: ['Voices'], Voices: ['Beats'], Beats: ['Notes', 'Rhythms'], Notes: [], Rhythms: [] }

// Copy the reachable GPIF tables so the source can be edited or undone.
// Each bar and voice owns its row. Beats, notes and rhythms may share rows
// within a copy and use gpPlace's copy on write.
export function rowTransfer(source, target) {
  const shared = new Map()
  function importRow(table, id) {
    if (id === '-1') return id
    const original = source.row(table, id)
    if (!original) throw new Error('복사할 기보의 연결을 찾지 못했습니다.')
    if (shared.has(original)) return shared.get(original)
    const node = target.create(table, original, source), next = attr(node, 'id')
    if (table !== 'Bars' && table !== 'Voices') shared.set(original, next)
    for (const key of links[table]) {
      if (key === 'Rhythms') {
        const rhythm = attr(one(original, 'Rhythm'), 'ref')
        target.setLinks(node, key, [importRow(key, rhythm)])
      } else {
        const ids = refs(original, key)
        if (ids.length) target.setLinks(node, key, ids.map(ref => importRow(key, ref)))
      }
    }
    return next
  }
  return importRow
}

export function transfer(source, target, masters) {
  const importRow = rowTransfer(source, target)
  for (const master of masters)
    target.setLinks(master, 'Bars', refs(master, 'Bars').map(id => importRow('Bars', id)))
}

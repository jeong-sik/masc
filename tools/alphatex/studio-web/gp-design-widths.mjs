import { append, attr, child, children, integer, refs } from './gp-tree.mjs'

// GPIF keeps independent weights on MasterBar (ensemble) and Bar (part).
// A part can have several staves but the renderer sizes them as one column.
const ensembleWidth = '1124073984', partWidth = '1124139520'
const valid = weight => Number.isFinite(weight) && weight > 0
const location = (part, bar) => (part === null ? '총보' : (part + 1) + '번 트랙') + ' ' + (bar + 1) + '마디'

function columns(tree, score, part) {
  if (!tree.masters.length || tree.masters.length !== score.masterBars.length ||
      tree.order.length !== score.tracks.length || new Set(tree.order).size !== tree.order.length)
    throw new Error('악보의 마디나 트랙 수가 달라졌습니다.')
  if (part === null) return [{ slot: null, bars: score.masterBars }]
  const track = score.tracks[integer(part, 0, score.tracks.length - 1, '트랙')]
  if (!track.staves.length || !tree.row('Tracks', tree.order[part]))
    throw new Error('폭을 조정할 트랙의 보표를 찾을 수 없습니다.')
  const offset = score.tracks.slice(0, part).reduce((sum, t) => sum + t.staves.length, 0)
  return track.staves.map(({ bars }, i) => ({ slot: offset + i, bars }))
}

// The reader falls back to 1 on malformed input. Distinguish a missing
// property from an unreadable one before replacing or clearing anything.
function widthField(owner, id, where) {
  if (!owner) throw new Error(where + '에서 마디를 찾을 수 없습니다.')
  const groups = children(owner, 'XProperties')
  const entries = children(groups[0], 'XProperty').filter(node => attr(node, 'id') === id)
  if (groups.length > 1 || entries.length > 1) throw new Error(where + '에 마디 폭 속성이 중복됩니다.')
  const entry = entries[0]
  if (!entry) return { field: null, weight: null }
  const field = entry.firstElementChild
  const weight = Number(field?.textContent)
  if (entry.childElementCount !== 1 || entry.textContent.trim() !== field.textContent.trim() ||
      !(field.localName === 'Double' || id === partWidth && field.localName === 'Float') ||
      [...field.childNodes].some(n => n.nodeType !== 3 && n.nodeType !== 4) ||
      !valid(weight) || Number.parseFloat(field.textContent) !== weight)
    throw new Error(where + '의 마디 폭을 읽을 수 없습니다.')
  return { field, weight }
}

function inspect(tree, score, part, expected) {
  const targets = columns(tree, score, part)
  const id = part === null ? ensembleWidth : partWidth
  return tree.masters.map((master, bar) => {
    let weight
    const where = location(part, bar)
    for (const [i, { slot, bars }] of targets.entries()) {
      const owner = slot === null ? master : tree.at(master, 'Bars', slot)
      const { weight: stored } = widthField(owner, id, where)
      const value = stored ?? 1
      if (bars[bar]?.displayScale !== value || expected?.has(bar) && expected.get(bar) !== stored)
        throw new Error(where + '의 마디 폭이 GP 파일과 일치하지 않습니다.')
      if (i && value !== weight)
        throw new Error(where + '에서 1번 보표와 ' + (i + 1) + '번 보표의 마디 폭이 다릅니다.')
      weight = value
    }
    return weight
  })
}

export function readWidths(tree, score, part) {
  return inspect(tree, score, part)
}

function write(tree, master, slot, weight, previous, where, counts) {
  const id = slot === null ? ensembleWidth : partWidth
  const current = slot === null ? master : tree.at(master, 'Bars', slot)
  const before = widthField(current, id, where)
  if ((before.weight ?? 1) !== previous) throw new Error(where + '의 폭이 이미 바뀌었습니다.')
  if (weight === before.weight) return false
  const target = slot === null ? master : tree.at(master, 'Bars', slot, true, counts)
  let field = before.field
  if (target !== current) {
    // alphaTab binds each GPIF voice to a single bar. A detached bar
    // needs its own voice rows, while the beats can stay shared.
    for (const [i, voice] of refs(target, 'Voices').entries())
      if (voice !== '-1') tree.at(target, 'Voices', i, true, counts)
    field = widthField(target, id, where).field
  }
  if (weight === null) field.parentElement.remove()
  else if (field) {
    if (field.childNodes.length === 1) field.firstChild.nodeValue = String(weight)
    else field.textContent = String(weight)
  } else {
    const entry = append(child(target, 'XProperties'), 'XProperty')
    entry.setAttribute('id', id)
    append(entry, 'Double', weight)
  }
  return true
}

const same = (a, b) => a.length === b.length && a.every((value, i) => value === b[i])
const sameSystems = (a, b) => a.defaultSystemsLayout === b.defaultSystemsLayout && same(a.systemsLayout, b.systemsLayout)
const sameWidths = (a, b) => a.length === b.length && a.every((bar, i) => bar.displayScale === b[i].displayScale)

export function planWidths(tree, score, part, entries) {
  const weights = readWidths(tree, score, part)
  if (!Array.isArray(entries) || !entries.length) throw new Error('폭을 조정할 마디를 고르세요.')
  const changes = new Map()
  for (const entry of entries) {
    const bar = integer(entry?.bar, 0, weights.length - 1, '마디')
    const { weight } = entry
    if (changes.has(bar)) throw new Error(location(part, bar) + '의 폭을 두 번 지정했습니다.')
    if (weight !== null && !valid(weight)) throw new Error('마디 폭은 0보다 큰 유한한 수로 입력하세요.')
    changes.set(bar, weight)
    weights[bar] = weight ?? 1
  }
  return {
    change(draft, original) {
      if (original !== score || !same(draft.order, tree.order))
        throw new Error('악보가 바뀌었습니다. 마디 폭을 다시 지정하세요.')
      const targets = columns(draft, original, part), counts = new Map()
      let changed = false
      for (const [bar, weight] of changes) for (const { slot, bars } of targets)
        if (write(draft, draft.masters[bar], slot, weight, bars[bar].displayScale, location(part, bar), counts))
          changed = true
      if (!changed) throw new Error('이미 같은 마디 폭을 사용하고 있습니다.')
      return ({ tree: saved, score: next }) => {
        if (!same(tree.order, saved.order) || !sameSystems(score, next) ||
            !same(weights, inspect(saved, next, part, changes)) ||
            part !== null && !sameWidths(score.masterBars, next.masterBars))
          throw new Error('다시 연 GP에서 총보의 단 구성이나 마디 폭이 달라졌습니다.')
        for (const [i, track] of score.tracks.entries()) {
          const copy = next.tracks[i]
          if (!sameSystems(track, copy) || track.staves.length !== copy.staves.length ||
              i !== part && track.staves.some((staff, j) => !sameWidths(staff.bars, copy.staves[j].bars)))
            throw new Error((i + 1) + '번 트랙의 단 구성이나 마디 폭이 달라져 편집을 취소했습니다.')
        }
      }
    },
  }
}

import { simileReference } from './gp-range-structure.mjs'
import { child, children, integer, words } from './gp-tree.mjs'

// GPIF uses different tags for the ensemble and a track, including the
// spelling "Defaut" in the single-part form.
const ensemble = { size: 'ScoreSystemsDefaultLayout', counts: 'ScoreSystemsLayout' }
const single = { size: 'SystemsDefautLayout', counts: 'SystemsLayout' }
const similes = ['None', 'Simple', 'FirstOfDouble', 'SecondOfDouble']
const same = (a, b) => a.length === b.length && a.every((value, i) => value === b[i])

function owner(tree, part) {
  if (part === null) {
    const scores = children(tree.root, 'Score')
    if (scores.length !== 1) throw new Error('총보의 조판 설정을 찾을 수 없습니다.')
    return scores[0]
  }
  const tables = children(tree.root, 'Tracks')
  const track = tree.row('Tracks', tree.order[part])
  if (tables.length !== 1 || !track || track.parentNode !== tables[0]) throw new Error('파트보의 트랙을 찾을 수 없습니다.')
  return track
}

function positive(value) {
  if (!Number.isSafeInteger(value) || value < 1) throw new Error('한 단의 마디 수는 1 이상의 정수여야 합니다.')
  return value
}

function raw(element, tag) {
  const fields = children(element, tag)
  if (fields.length > 1 || fields.length && [...fields[0].childNodes].some(node => node.nodeType !== 3 && node.nodeType !== 4))
    throw new Error('GP 파일의 단 구성 항목이 중복되었거나 복잡해 읽을 수 없습니다.')
  return fields[0]?.textContent.trim()
}

function decode(value) {
  if (!/^\+?\d+$/u.test(value)) throw new Error('GP 파일에 저장된 단의 마디 수를 확인하세요.')
  return positive(Number(value))
}

// The two-bar sign is painted at the barline between its two halves.
// Boundaries count the bars before a break, while bar indices start at 0.
function protectedBreaks(score, part) {
  const keep = new Set()
  for (const track of part === null ? score.tracks : [score.tracks[part]]) {
    if (!track.staves.length) throw new Error('조판할 보표를 찾을 수 없습니다.')
    for (const staff of track.staves) {
      if (staff.bars.length !== score.masterBars.length) throw new Error('보표마다 마디 수가 다릅니다.')
      for (const [index, bar] of staff.bars.entries()) {
        const link = simileReference(index, similes[bar.simileMark])
        if (!link) continue
        if (link.source < 0) throw new Error((index + 1) + '마디에서 반복할 원래 마디가 없습니다.')
        if (link.partner === undefined) continue
        if (similes[staff.bars[link.partner]?.simileMark] !== link.partnerMark)
          throw new Error((index + 1) + '마디의 두 마디 반복 기호가 짝을 이루지 않습니다.')
        keep.add(Math.max(index, link.partner))
      }
    }
  }
  return keep
}

// alphaTab uses explicit counts first and the default for all further rows.
// Existing layouts can back up one or more bars to avoid a simile split.
function expand(total, size, explicit, keep) {
  const counts = []
  for (let start = 0; start < total;) {
    let count = Math.min(explicit[counts.length] ?? size, total - start)
    while (count > 1 && keep?.has(start + count)) count--
    counts.push(count)
    start += count
  }
  return counts
}

function layoutOf(tree, score, part) {
  const total = score.masterBars.length
  if (!total || total !== tree.masters.length || tree.order.length !== score.tracks.length ||
      new Set(tree.order).size !== tree.order.length) throw new Error('단을 구성할 트랙과 마디를 확인하세요.')
  if (part !== null) integer(part, 0, score.tracks.length - 1, '트랙 번호')
  const tags = part === null ? ensemble : single
  const model = part === null ? score : score.tracks[part]
  const element = owner(tree, part)
  const savedSize = raw(element, tags.size), savedCounts = raw(element, tags.counts)
  const size = savedSize === undefined ? positive(model.defaultSystemsLayout) : decode(savedSize)
  const explicit = words(savedCounts ?? '').map(decode)
  if (size !== model.defaultSystemsLayout || !same(explicit, model.systemsLayout))
    throw new Error('GP 파일의 단 구성이 읽어 온 악보와 다릅니다.')
  const keep = protectedBreaks(score, part)
  return { size, explicit, keep, total, tags, savedSize, savedCounts, counts: expand(total, size, explicit, keep) }
}

export function readSystems(tree, score, part) {
  const { size, counts } = layoutOf(tree, score, part)
  return { size, counts }
}

function rearrange({ counts, total }, { kind, bar }) {
  integer(bar, 0, total - 1, '마디 번호')
  const result = counts.slice()
  let i = 0, start = 0
  while (bar >= start + result[i]) start += result[i++]
  const count = result[i], next = result[i + 1]
  switch (kind) {
    case 'more':
      if (!next) throw new Error('마지막 단에는 가져올 다음 마디가 없습니다.')
      result[i]++
      if (next === 1) result.splice(i + 1, 1)
      else result[i + 1]--
      break
    case 'less':
      if (count === 1) throw new Error('한 단에 한 마디 이상 남겨야 합니다.')
      result[i]--
      result[i + 1] = (next ?? 0) + 1
      break
    case 'break': {
      const left = bar - start + 1
      if (left === count) throw new Error('이미 단의 마지막 마디입니다.')
      result.splice(i, 1, left, count - left)
      break
    }
    case 'join':
      if (!next) throw new Error('합칠 다음 단이 없습니다.')
      result.splice(i, 2, count + next)
      break
    default: throw new Error('단을 편집할 명령을 선택하세요.')
  }
  return result
}

function requested(layout, command) {
  if (!command) throw new Error('단을 편집할 명령을 선택하세요.')
  if (command.kind === 'default') return { size: positive(command.size), explicit: [] }
  if (command.kind === 'layout') {
    if (!Array.isArray(command.counts)) throw new Error('단별 마디 수를 입력하세요.')
    return { size: layout.size, explicit: [...command.counts] }
  }
  return { size: layout.size, explicit: rearrange(layout, command) }
}

function write(element, tag, text, cdata) {
  const node = child(element, tag)
  if (cdata || node.firstChild?.nodeType === 4) node.replaceChildren(element.ownerDocument.createCDATASection(text))
  else node.textContent = text
}

function sameModel(a, b) {
  return a.defaultSystemsLayout === b.defaultSystemsLayout && same(a.systemsLayout, b.systemsLayout)
}

function sameWidths(a, b) {
  return a.length === b.length && a.every((bar, i) => bar.displayScale === b[i].displayScale)
}

function checkOtherSettings(score, next, part) {
  if (score.tracks.length !== next.tracks.length || !sameWidths(score.masterBars, next.masterBars) ||
      part !== null && !sameModel(score, next))
    throw new Error('다시 연 총보의 단 구성이나 마디 폭이 바뀌었습니다.')
  for (const [i, track] of score.tracks.entries()) {
    const actual = next.tracks[i]
    if (i !== part && !sameModel(track, actual) || track.staves.length !== actual.staves.length ||
        track.staves.some((staff, j) => !sameWidths(staff.bars, actual.staves[j].bars)))
      throw new Error((i + 1) + '번 트랙의 다른 단 구성이나 마디 폭이 바뀌었습니다.')
  }
}

export function planSystems(tree, score, part, command) {
  const layout = layoutOf(tree, score, part)
  const { size, explicit } = requested(layout, command)
  const reset = command.kind === 'default'
  const counts = reset ? expand(layout.total, size, explicit) : explicit
  let end = 0
  for (const value of counts) {
    end += positive(value)
    if (layout.keep.has(end)) throw new Error(end + '마디 뒤에서 두 마디 반복 기호를 나눌 수 없습니다.')
  }
  if (end !== layout.total) throw new Error('단별 마디 수의 합을 전체 ' + layout.total + '마디에 맞추세요.')
  const { tags } = layout
  return {
    change(draft, original) {
      if (score !== original || !same(tree.order, draft.order)) throw new Error('단을 편집할 악보가 바뀌었습니다.')
      if (size === layout.size && same(layout.explicit, explicit)) throw new Error('이미 같은 단 구성을 사용하고 있습니다.')
      const element = owner(draft, part)
      if (raw(element, tags.size) !== layout.savedSize || raw(element, tags.counts) !== layout.savedCounts)
        throw new Error('단 구성이 바뀌었습니다. 마디를 다시 선택하세요.')
      if (reset) write(element, tags.size, String(size), part === null)
      write(element, tags.counts, explicit.join(' '), part === null)
      return next => {
        if (!same(tree.order, next.tree.order) || next.tree.masters.length !== layout.total)
          throw new Error('다시 연 악보의 트랙이나 마디 수가 바뀌었습니다.')
        checkOtherSettings(score, next.score, part)
        const result = layoutOf(next.tree, next.score, part)
        if (result.size !== size || !same(result.explicit, explicit) || !same(result.counts, counts))
          throw new Error('다시 연 파일의 단 구성이 선택한 마디와 다릅니다.')
      }
    },
  }
}

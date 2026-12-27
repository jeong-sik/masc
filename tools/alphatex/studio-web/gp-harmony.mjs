import { checkedHarmony } from './harmony.mjs'
import { checkedSections, emptySheet } from '../studio-sheet.mjs'

const conflict = Symbol('mixed harmony')
const same = (left, right) => left === right || !!(left && right && left !== conflict && right !== conflict &&
  left.tonic === right.tonic && left.scale === right.scale && left.chord === right.chord && left.label === right.label)

export function projectHarmony(project) {
  const rows = new Map()
  if (!project?.sheet?.sections?.length) return rows
  const sections = checkedSections(project.sheet.sections)
  let next = 0
  for (const { tick, end, index } of project.bars) {
    while (next < sections.length && sections[next].endTick <= tick) next++
    const row = sections[next]
    const choice = !row || row.startTick >= end ? null
      : row.startTick <= tick && end <= row.endTick ? checkedHarmony(row) : conflict
    rows.set(index, rows.has(index) && !same(rows.get(index), choice) ? conflict : choice)
  }
  return rows
}

export function mixedBars(choices) {
  return [...choices].filter(([, choice]) => choice === conflict).map(([index]) => index + 1)
}

export function copyHarmonyFields(choices) {
  const mixed = mixedBars(choices)
  if (mixed.length) throw new Error(mixed.join(', ') + '마디의 음계가 연주마다 다릅니다. 작곡에서 지정하거나 해제하세요.')
  const gpHarmony = [...choices].flatMap(([index, choice]) => choice ? [{ index, ...checkedHarmony(choice) }] : [])
  return gpHarmony.length ? { gpHarmony } : {}
}

// One map entry per written measure. Rebuild the time spans from the actual
// performance so that changes to the meter and repeats also change the draft.
export function harmonySpans(choices, bars) {
  const sections = []
  for (const { tick, end, index } of bars) {
    const choice = choices.get(index)
    if (!choice || choice === conflict) continue
    const previous = sections.at(-1)
    if (previous?.endTick === tick && same(previous, choice)) previous.endTick = end
    else sections.push({ startTick: tick, endTick: end, ...checkedHarmony(choice) })
  }
  return checkedSections(sections)
}

export function copySheet(rows, bars) {
  if (!Array.isArray(rows) || !Array.isArray(bars)) throw new Error('GP 사본의 마디별 음계를 확인하세요.')
  const choices = new Map()
  const played = new Set(bars.map(bar => bar.index))
  for (const row of rows) {
    const index = row?.index
    if (!Number.isSafeInteger(index) || index < 0 || choices.has(index))
      throw new Error('음계를 지정할 마디가 잘못되었거나 겹칩니다.')
    if (!played.has(index)) throw new Error((index + 1) + '마디를 연주하지 않습니다. 음계 지정이나 반복 기호를 확인하세요.')
    choices.set(index, checkedHarmony(row))
  }
  if (!choices.size) return null
  const sections = harmonySpans(choices, bars)
  return { ...emptySheet, endTick: sections.at(-1).endTick, sections }
}

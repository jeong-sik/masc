import { children, one } from './gp-tree.mjs'
import { barName, measureRepeats } from './musicxml-repeat.mjs'

// Both single-bar operations and passage edits can reorder the master list.
// GPIF links to the previous bars by distance. Equal bar counts or pitches
// alone cannot prove that a sign still points at the same performance.
export function keepSimileSources(edit, model) {
  return (tree, score, ...context) => {
    const before = tree.masters
    const check = edit(tree, score, ...context)
    const after = children(one(tree.root, 'MasterBars'), 'MasterBar')
    const moved = before.length !== after.length || before.some((node, i) => node !== after[i])
    if (moved) {
      const positions = new Map(after.map((node, i) => [node, i]))
      for (const [bar, link] of measureRepeats(score, model)) {
        const i = bar.index, at = positions.get(before[i])
        if (at === undefined) continue
        const distance = link.size
        if (at < distance || after[at - distance] !== before[i - distance] ||
            !link.end && after[at + 1] !== before[i + 1] ||
            !link.start && after[at - 1] !== before[i - 1])
          throw new Error(barName(bar.staff, i) + '의 반복 연결이 달라집니다. 앞 마디와 반복 기호를 함께 옮기거나 먼저 펼치세요.')
      }
    }
    return next => {
      check?.(next)
      // A meter edit can silently truncate a repeat even when neither
      // the sign nor its target moved. Honor equal-length substitutions.
      if (moved || score.masterBars.some((bar, i) =>
        bar.timeSignatureNumerator !== next.score.masterBars[i].timeSignatureNumerator ||
        bar.timeSignatureDenominator !== next.score.masterBars[i].timeSignatureDenominator ||
        bar.isFreeTime !== next.score.masterBars[i].isFreeTime ||
        bar.isAnacrusis !== next.score.masterBars[i].isAnacrusis ||
        (bar.isFreeTime || bar.isAnacrusis) && bar.calculateDuration() !== next.score.masterBars[i].calculateDuration()))
        measureRepeats(next.score, model)
    }
  }
}

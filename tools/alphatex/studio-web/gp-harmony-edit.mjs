import { checkedHarmony } from './harmony.mjs'
import { children, one } from './gp-tree.mjs'
import { copyMix } from './gp-mix-edit.mjs'

// Keep Studio's analysis outside the GP document. Measure edits move XML
// elements, and a clipboard transfer explicitly carries the annotation.
export function bindHarmony(tree, choices) {
  for (const [index, value] of choices) {
    if (!value) continue
    const master = tree.masters[index]
    if (!master) throw new Error('저장된 음계와 악보의 마디 수가 다릅니다.')
    tree.harmony.set(master, value)
  }
  return tree
}

export function harmonyOf(tree) {
  const masters = children(one(tree.root, 'MasterBars'), 'MasterBar')
  const choices = new Map()
  for (const [i, master] of masters.entries()) {
    const choice = tree.harmony.get(master)
    if (choice) choices.set(i, choice)
  }
  return choices
}

export function copyBarSettings(source, from, target, to) {
  copyMix(source, from, target, to)
  const choice = source.harmony.get(from)
  if (choice) target.harmony.set(to, choice)
}

export function assignHarmony({ first, last }, choice) {
  const setting = choice && checkedHarmony(choice)
  return tree => {
    if (!tree.masters[first] || !tree.masters[last] || last < first)
      throw new Error('음계를 지정할 마디를 다시 선택하세요.')
    for (let index = first; index <= last; index++) {
      const master = tree.masters[index]
      if (setting) tree.harmony.set(master, setting)
      else tree.harmony.delete(master)
    }
  }
}

import { writeSection } from './gp-measures.mjs'
import { children, one, textOf } from './gp-tree.mjs'

function symbol(master) {
  const sections = children(master, 'Section')
  if (sections.length > 1) throw new Error('한 마디에 구간 표기가 여러 개 있습니다.')
  const node = sections[0]
  if (!node) return null
  for (const child of node.children) {
    if (!['Letter', 'Text'].includes(child.localName) || child.childElementCount ||
        child !== one(node, child.localName)) throw new Error('구간 기호와 이름만 복사할 수 있습니다.')
  }
  const label = textOf(node, 'Letter'), section = textOf(node, 'Text')
  return label || section ? { label, section } : null
}

export function copySections(tree, first, last) {
  return tree.masters.slice(first, last + 1).map(symbol)
}

export function sectionBytes(tree, sections, size) {
  let bytes = 0
  for (const point of sections) if (point) {
    const master = tree.doc.createElement('MasterBar')
    writeSection(master, point)
    bytes += size(one(master, 'Section'))
  }
  return bytes
}

export function planSections({ tree }, sections, first, end) {
  const expected = []
  let added = 0, removed = 0
  for (let bar = first; bar < end; bar++) {
    const previous = symbol(tree.masters[bar])
    const incoming = sections[(bar - first) % sections.length]
    if (incoming) added++
    else if (previous) removed++
    expected.push(incoming ?? { label: '', section: '' })
  }
  return {
    summary: '구간 기호와 이름 ' + added + '곳 적용 · ' + removed + '곳 지우기',
    apply(draft) {
      for (const [i, point] of expected.entries()) writeSection(draft.masters[first + i], point)
    },
    verify(next) {
      for (const [i, point] of expected.entries()) {
        const bar = first + i
        const row = symbol(next.tree.masters[bar])
        const shown = next.score.masterBars[bar].section
        if ((row?.label ?? '') !== point.label || (row?.section ?? '') !== point.section ||
            (shown?.marker ?? '') !== point.label || (shown?.text ?? '') !== point.section)
          throw new Error((bar + 1) + '마디의 구간 기호나 이름이 달라져 취소했습니다.')
      }
    },
  }
}

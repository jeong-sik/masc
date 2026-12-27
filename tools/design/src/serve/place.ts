// What lies at a place of a drawing: the smallest thing there that somebody wrote.
import type { Placed } from '../eyes/nodes.ts'
import type { Answers, MeasuredElement } from '../protocol.ts'
import type { Remembered } from '../remember.ts'
import { refuse } from './refused.ts'

const MOST_SAID = 40
/** Its words up to a whole letter. An emoji takes two places of a text, and half of one is nothing. */
const label = ({ reads, shows }: Placed) => {
  const letters = [...(reads || shows || '')]
  return letters.slice(0, MOST_SAID).join('') + (letters.length > MOST_SAID ? '…' : '')
}

function smallest({ nodes }: Remembered, x: number, y: number) {
  const there = nodes.filter(n => x >= n.x && x <= n.x + n.w && y >= n.y && y <= n.y + n.h)
  // Of two that are as large as each other, the inner one comes later.
  return there.reduce<Placed | undefined>((least, n) => (least && least.w * least.h < n.w * n.h ? least : n), undefined)
}

/** Where nothing lies. */
export const GROUND: Answers['place'] = { say: 'the empty ground' }

export function placeAt(facts: Remembered, x: number, y: number): Answers['place'] {
  const on = smallest(facts, x, y)
  if (!on) return facts.frame.page === undefined ? GROUND : { say: `${GROUND.say} of ${facts.frame.page}` }
  const words = label(on)
  return { mark: on.mark, say: words ? `${on.tag} "${words}"` : on.tag }
}

function measured({ worn, built }: Remembered, node: Placed): MeasuredElement {
  const { mark, tag, x, y, w, h, family, size, weight, ink } = node
  const part = built.places[mark]?.part
  const look = worn.looks[mark]
  const style = look && worn.dresses[look.dress]?.style['font-style']
  const fill = node.behind ?? node.fill
  return {
    mark, tag, label: label(node), x, y, width: w, height: h,
    ...(part && { part }), ...(fill && { fill }),
    ...(node.words && { font: { family, size, weight, ...(style && { style }), ...(ink && { ink }) } }),
  }
}

export function inspectAt(facts: Remembered, x: number, y: number): Answers['inspect'] {
  const on = smallest(facts, x, y)
  if (!on) return { path: [] }
  // Geometric overlap alone says nothing about containment. Follow the marked
  // parents, passing through boxes such as display:contents that have no size.
  const nodes = new Map(facts.nodes.map(node => [node.mark, node]))
  const seen = new Set<string>()
  const path: MeasuredElement[] = []
  let mark: string | undefined = on.mark
  while (mark !== undefined) {
    if (seen.has(mark)) return refuse('unreadable', 'a measured element contains itself')
    seen.add(mark)
    const node = nodes.get(mark)
    if (node) path.push(measured(facts, node))
    mark = node ? node.within : facts.worn.looks[mark]?.bare?.within
  }
  return { path: path.reverse() }
}

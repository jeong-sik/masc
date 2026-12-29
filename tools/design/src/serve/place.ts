// What lies at a place of a drawing: the smallest thing there that somebody wrote, or another one that they picked.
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

const said = (node: Placed) => {
  const words = label(node)
  return words ? `${node.tag} "${words}"` : node.tag
}

export function placeAt(facts: Remembered, x: number, y: number): Answers['place'] {
  const on = smallest(facts, x, y)
  return on ? { mark: on.mark, say: said(on) } : { say: 'the empty ground' }
}

export function named({ frame, nodes }: Remembered, mark: string): Answers['named'] {
  const node = nodes.find(one => one.mark === mark)
  return node ? { say: said(node), x: node.x, y: node.y, width: node.w, height: node.h }
    : refuse('no_place', `there is no ${mark} in the drawing at ${frame}`)
}

function measured({ worn, built }: Remembered, node: Placed, around: number | undefined): MeasuredElement {
  const { mark, tag, x, y, w, h, family, size, weight, ink } = node
  const part = built.places[mark]?.part
  const look = worn.looks[mark]
  const style = look && worn.dresses[look.dress]?.style['font-style']
  const fill = node.behind ?? node.fill
  return {
    mark, tag, label: label(node), x, y, width: w, height: h,
    ...(part && { part }), ...(around !== undefined && { around }), ...(fill && { fill }),
    ...(node.words && { font: { family, size, weight, ...(style && { style }), ...(ink && { ink }) } }),
  }
}

export function measuredIn(facts: Remembered): Answers['measured'] {
  const { nodes, worn } = facts
  const places = new Map(nodes.map(({ mark }, place) => [mark, place]))
  // Geometric overlap alone says nothing about containment. Follow the marked
  // parents, passing through boxes such as display:contents that have no size.
  const around = ({ within }: Placed): number | undefined => {
    const met = new Set<string>()
    for (let mark = within; mark !== undefined; mark = worn.looks[mark]?.bare?.within) {
      const place = places.get(mark)
      if (place !== undefined) return place
      if (met.has(mark)) return refuse('unreadable', 'an element without a size contains itself')
      met.add(mark)
    }
    return undefined
  }
  return {
    elements: nodes.map((node, place) => {
      const outer = around(node)
      if (outer !== undefined && outer >= place) return refuse('unreadable', 'a measured element comes before what it lies in')
      return measured(facts, node, outer)
    }),
  }
}

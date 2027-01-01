import type { FleetEdge } from '../../api/keeper-fleet-edges'

// Give each connection a separate row through the centre. Reverse and
// parallel connections keep their own badge, even in a two-Keeper graph.
const WIDTH = 384
const NODE_WIDTH = 120
const LINE = 15
const NAME_COLUMNS = 14
const LEFT = 12 + NODE_WIDTH / 2
const RIGHT = WIDTH - LEFT
const MID = WIDTH / 2

interface Position {
  readonly name: string
  readonly labels: readonly string[]
  readonly x: number
  readonly y: number
}

// Keeper names use portable ASCII. Keep every character visible in a
// monospace label, including the middle that distinguishes siblings.
function labelRows(name: string) {
  const labels: string[] = []
  while (name.length > NAME_COLUMNS) {
    const boundary = name.lastIndexOf('-', NAME_COLUMNS - 1)
    const count = boundary > 0 ? boundary + 1 : NAME_COLUMNS
    labels.push(name.slice(0, count))
    name = name.slice(count)
  }
  labels.push(name)
  return labels
}

function compare(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0
}

export function collabLayout(input: readonly FleetEdge[]) {
  // Stable across weight and recency changes. Keep connected Keepers on
  // opposite sides when possible. Cycles can route back to the same side.
  const edges = [...input].sort((a, b) => compare(a.source, b.source)
    || compare(a.target, b.target) || compare(a.kind, b.kind))
  const side = new Map<string, number>()
  const rows = new Map<string, number[]>()
  for (const [i, edge] of edges.entries()) {
    if (!side.has(edge.source)) side.set(edge.source, side.get(edge.target) === LEFT ? RIGHT : LEFT)
    if (!side.has(edge.target)) side.set(edge.target, side.get(edge.source) === LEFT ? RIGHT : LEFT)
    for (const name of [edge.source, edge.target]) {
      const indices = rows.get(name)
      if (indices) indices.push(i)
      else rows.set(name, [i])
    }
  }
  const names = Array.from(rows, ([name, indices]) => ({ name, indices, labels: labelRows(name) }))
  const nodeHeight = 32 + LINE * (Math.max(1, ...names.map(n => n.labels.length)) - 1)
  const row = nodeHeight + 8
  const height = Math.max(96, edges.length * row + 24)
  const rowY = (i: number) => height / 2 + (i - (edges.length - 1) / 2) * row
  const nodes: Position[] = []
  for (const x of [LEFT, RIGHT]) {
    const column = names.map(({ name, labels, indices }) => ({
      name, labels, x, y: rowY(indices.reduce((a, b) => a + b, 0) / indices.length),
    })).filter(node => side.get(node.name) === x).sort((a, b) => a.y - b.y || compare(a.name, b.name))
    const margin = 12 + nodeHeight / 2
    let previous = margin - row
    for (const [i, node] of column.entries()) {
      const last = height - margin - (column.length - i - 1) * row
      const y = Math.min(last, Math.max(previous + row, node.y))
      nodes.push({ name: node.name, labels: node.labels, x, y })
      previous = y
    }
  }
  nodes.sort((a, b) => a.y - b.y || a.x - b.x)
  const byName = new Map(nodes.map(node => [node.name, node]))
  const port = (name: string, i: number) => {
    const node = byName.get(name)!
    const indices = rows.get(name)!
    const direction = node.x === LEFT ? 1 : -1
    const x = node.x + direction * (NODE_WIDTH / 2 + 3)
    const y = node.y + 24 * ((indices.indexOf(i) + 1) / (indices.length + 1) - 0.5)
    return { x, y, bend: x + direction * 22 }
  }
  const links = edges.map((edge, i) => {
    const a = port(edge.source, i)
    const b = port(edge.target, i)
    const y = rowY(i)
    const loop = a.x === b.x
    const path = `M ${a.x} ${a.y} C ${a.bend} ${a.y} ${a.bend} ${y - (loop ? 12 : 0)} ${MID} ${y}`
      + ` C ${b.bend} ${y + (loop ? 12 : 0)} ${b.bend} ${b.y} ${b.x} ${b.y}`
    return { edge, path, y }
  })
  return { width: WIDTH, height, nodeWidth: NODE_WIDTH, nodeHeight, lineHeight: LINE, nodes, links }
}

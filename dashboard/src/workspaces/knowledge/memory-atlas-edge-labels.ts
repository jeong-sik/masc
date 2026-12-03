import type { GraphBounds, GraphEdgePath, GraphNodeBox } from './memory-graph-model'

export const ATLAS_EDGE_LABEL_BASELINE = -5

function priority(edge: GraphEdgePath): number {
  if (edge.kind === 'contradicts') return 3
  if (edge.tone === 'warn' || edge.tone === 'err') return 2
  return edge.kind === 'supersedes' ? 1 : 0
}

function labelBounds({ labelX, labelY }: GraphEdgePath, text: string): GraphBounds {
  // Reserve space for 10.5px glyphs and their halo in world coordinates.
  let halfWidth = 3
  for (const char of text) halfWidth += char.charCodeAt(0) <= 0x7e ? 3.5 : 6
  const baseline = labelY + ATLAS_EDGE_LABEL_BASELINE
  return { left: labelX - halfWidth, top: baseline - 14, right: labelX + halfWidth, bottom: baseline + 5 }
}

function overlaps(a: GraphBounds, b: GraphBounds): boolean {
  return a.left <= b.right && a.right >= b.left && a.top <= b.bottom && a.bottom >= b.top
}

export function planAtlasEdgeLabels(
  edges: readonly GraphEdgePath[],
  viewport: GraphBounds,
  visibleNodes: (bounds: GraphBounds) => readonly GraphNodeBox[],
  suffixFor: (edge: GraphEdgePath) => string | undefined = () => undefined,
): ReadonlyMap<string, string> {
  const labels = new Map<string, string>()
  const occupied: GraphBounds[] = []
  // Stable sort keeps recorded order among equally important relationships.
  for (const edge of [...edges].sort((a, b) => priority(b) - priority(a))) {
    if (!edge.label) continue
    const characters = [...edge.label]
    const text = characters.length > 14 ? `${characters.slice(0, 13).join('')}…` : edge.label
    const suffix = suffixFor(edge)
    for (const label of suffix ? [`${text} · ${suffix}`, suffix, text] : [text]) {
      const bounds = labelBounds(edge, label)
      if (bounds.left < viewport.left || bounds.right > viewport.right
        || bounds.top < viewport.top || bounds.bottom > viewport.bottom) continue
      if (occupied.some((occupiedLabel) => overlaps(occupiedLabel, bounds)) || visibleNodes(bounds).length > 0) continue
      labels.set(edge.id, label)
      occupied.push(bounds)
      break
    }
  }
  return labels
}

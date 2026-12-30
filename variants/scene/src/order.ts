// The order that values are computed in, for the command line. Inside masc the
// add-on decides it with its proven code.
import type { Need, Order } from './foundation.ts'

export function orderOf(needs: readonly Need[]): Order {
  const all = new Map(needs.map(n => [n.name, n.needs])), names: string[] = [], open: string[] = []
  const visit = (name: string, from: string): Order | undefined => {
    if (names.includes(name)) return undefined
    if (open.includes(name)) return { kind: 'circle', names: open.slice(open.indexOf(name)) }
    const wants = all.get(name)
    if (!wants) return { kind: 'missing', name: from, wanted: name }
    open.push(name)
    for (const w of wants) { const wrong = visit(w, name); if (wrong) return wrong }
    open.pop(); names.push(name)
    return undefined
  }
  for (const { name } of needs) { const wrong = visit(name, name); if (wrong) return wrong }
  return { kind: 'ordered', names }
}

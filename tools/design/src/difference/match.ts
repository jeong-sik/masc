// Which element is which when a text was typed anew. Elements are matched by
// what they say and hold. A match by place would call a strip that was put on
// top a change of everything below it.

export interface Item {
  readonly mark: string
  readonly tag: string
  /** The mark of the element that holds it. */
  readonly within: string | undefined
  /** Its own words, or what a picture shows. */
  readonly words: string
  /** Its class and its strokes, which speak where no words do. */
  readonly kind: string
}

/** An element with all that it holds. */
interface Held extends Item { readonly inside: readonly Held[]; readonly text: string; readonly key: string; readonly depth: number }

function held(items: readonly Item[]): { readonly all: ReadonlyMap<string, Held>; readonly tops: readonly Held[] } {
  const all = new Map<string, Held>(), marks = new Set(items.map(i => i.mark)), holderOf = ({ within }: Item) => (within !== undefined && marks.has(within) ? within : '')
  const by = Map.groupBy(items, holderOf)
  const build = (item: Item): Held => {
    const inside = (by.get(item.mark) ?? []).map(build), text = [item.words, ...inside.map(i => i.text)].filter(Boolean).join(' ')
    const one = { ...item, inside, text, key: `${item.tag} ${item.kind} ${text}`, depth: 1 + Math.max(0, ...inside.map(i => i.depth)) }
    all.set(item.mark, one)
    return one
  }
  return { tops: (by.get('') ?? []).map(build), all }
}

/** How much of the letters, taken two by two, are in both: 1 for the same words, 0 for others. */
function alike(one: string, other: string): number {
  if (one === other) return 1
  const pairs = (text: string) => { const found = new Map<string, number>(); for (let i = 0; i < text.length - 1; i++) { const p = text.slice(i, i + 2); found.set(p, (found.get(p) ?? 0) + 1) } return found }
  const a = pairs(one), b = pairs(other), all = Math.max(0, one.length - 1) + Math.max(0, other.length - 1)
  let both = 0
  for (const [p, n] of a) both += Math.min(n, b.get(p) ?? 0)
  return all ? (2 * both) / all : 0
}

const ALIKE = 0.5

/** By the marks before, the marks after, for the elements that are in both. */
export function matched(before: readonly Item[], after: readonly Item[]): Map<string, string> {
  const olds = held(before), news = held(after), to = new Map<string, string>(), taken = new Set<string>()
  const pair = (b: Held, a: Held): boolean => { if (to.has(b.mark) || taken.has(a.mark)) return false; to.set(b.mark, a.mark); taken.add(a.mark); return true }
  /** Pairs what one key names once on each side, or as often on both. */
  const byKey = (key: (i: Held) => string, often: boolean) => {
    const ours = Map.groupBy([...olds.all.values()].filter(i => !to.has(i.mark)), key), theirs = Map.groupBy([...news.all.values()].filter(i => !taken.has(i.mark)), key)
    for (const [k, list] of ours) { const others = theirs.get(k); if (k && others?.length === list.length && (often || list.length === 1)) list.forEach((i, n) => pair(i, others[n]!)) }
  }
  const speaks = (i: Held) => !!i.text || i.tag === 'svg', said = (i: Held) => (i.text ? `${i.tag} ${i.text}` : '')
  byKey(i => (speaks(i) ? i.key : ''), false)
  byKey(said, false)
  // A holder is the one that holds most of what it held.
  for (const item of [...olds.all.values()].filter(i => i.inside.length && !to.has(i.mark)).sort((p, q) => p.depth - q.depth)) {
    const votes = new Map<string, number>()
    for (const child of item.inside) { const now = to.get(child.mark), holder = now && news.all.get(now)?.within; if (holder && news.all.has(holder) && !taken.has(holder)) votes.set(holder, (votes.get(holder) ?? 0) + 1) }
    const [most] = [...votes].sort((p, q) => q[1] - p[1])
    if (most && most[1] * 2 >= Math.min(item.inside.length, news.all.get(most[0])!.inside.length)) pair(item, news.all.get(most[0])!)
  }
  // Inside a pair, what is left is matched by its kind and its words, in order.
  // The same kind at the same place is the same one, said otherwise.
  const only = (one: Held, all: readonly Held[]) => all.filter(i => i.tag === one.tag).length === 1
  for (let more = true; more;) {
    more = false
    for (const { b, a } of [{ b: olds.tops, a: news.tops }, ...[...to].map(([m, n]) => ({ b: olds.all.get(m)!.inside, a: news.all.get(n)!.inside }))]) {
      const ours = b.filter(i => !to.has(i.mark)), theirs = a.filter(i => !taken.has(i.mark))
      if (!ours.length || !theirs.length) continue
      const tries: ((o: Held, t: Held) => boolean)[] = [
        (o, t) => o.key === t.key,
        (o, t) => o.tag === t.tag && alike(o.text, t.text) >= ALIKE,
        (o, t) => !!o.text && o.text === t.text,
        (o, t) => o.tag === t.tag && o.kind === t.kind,
        (o, t) => o.tag === t.tag && only(o, ours) && only(t, theirs),
      ]
      for (const fits of tries) for (const o of ours) { if (to.has(o.mark)) continue; const t = theirs.find(x => !taken.has(x.mark) && fits(o, x)); if (t && pair(o, t)) more = true }
    }
  }
  byKey(said, true)
  return to
}

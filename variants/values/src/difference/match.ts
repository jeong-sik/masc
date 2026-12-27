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

/** Letters that tell one element from another. A page that nests deep would otherwise hold its words many times. */
const ENOUGH = 1000

/** An element with all that it holds. */
interface Held extends Item {
  readonly inside: readonly Held[]
  /** Its words with those of all that it holds. */
  readonly text: string
  readonly key: string
  /** How many elements are in each other from here down. */
  readonly depth: number
}
interface Page { readonly all: ReadonlyMap<string, Held>; readonly tops: readonly Held[] }

/** The items stand in the order of the page, each before what it holds. */
function held(items: readonly Item[]): Page {
  const marks = new Set(items.map(i => i.mark)), all: Held[] = [], tops: Held[] = [], inside = new Map<string, Held[]>()
  for (const item of items.toReversed()) {
    const own = (inside.get(item.mark) ?? []).toReversed(), depth = 1 + own.reduce((most, i) => Math.max(most, i.depth), 0)
    const text = [item.words, ...own.map(i => i.text)].filter(Boolean).join(' ').slice(0, ENOUGH)
    const one = { ...item, inside: own, text, key: `${item.tag} ${item.kind} ${text}`, depth }
    all.push(one)
    if (item.within === undefined || !marks.has(item.within)) { tops.push(one); continue }
    const beside = inside.get(item.within)
    if (beside) beside.push(one); else inside.set(item.within, [one])
  }
  return { tops: tops.toReversed(), all: new Map(all.toReversed().map(one => [one.mark, one])) }
}

/** Tells how much of the letters, taken two by two, are in both: 1 for the same words, 0 for others. */
function likeness(): (one: string, other: string) => number {
  const known = new Map<string, ReadonlyMap<string, number>>()
  const pairs = (text: string): ReadonlyMap<string, number> => {
    const before = known.get(text)
    if (before) return before
    const found = new Map<string, number>()
    for (let i = 0; i < text.length - 1; i++) { const two = text.slice(i, i + 2); found.set(two, (found.get(two) ?? 0) + 1) }
    known.set(text, found)
    return found
  }
  return (one, other) => {
    if (one === other) return 1
    const all = Math.max(0, one.length - 1) + Math.max(0, other.length - 1), theirs = pairs(other)
    let both = 0
    for (const [two, n] of pairs(one)) both += Math.min(n, theirs.get(two) ?? 0)
    return all ? (2 * both) / all : 0
  }
}

const ALIKE = 0.5

/** Tells of one of these whether it is the only one with its tag. */
function lone(all: readonly Held[]): (one: Held) => boolean {
  const tags = Map.groupBy(all, i => i.tag)
  return one => tags.get(one.tag)?.length === 1
}

/** By the marks before, the marks after, for the elements that are in both. */
export function matched(before: readonly Item[], after: readonly Item[]): Map<string, string> {
  const olds = held(before), news = held(after), to = new Map<string, string>(), taken = new Set<string>(), alike = likeness()
  const open = (i: Held) => !to.has(i.mark), free = (i: Held) => !taken.has(i.mark)
  const pair = (b: Held, a: Held) => {
    if (!open(b) || !free(a)) return
    to.set(b.mark, a.mark)
    taken.add(a.mark)
  }
  /** Pairs what one key names once on each side, or as often on both. */
  const byKey = (key: (i: Held) => string, often: boolean) => {
    const theirs = Map.groupBy([...news.all.values()].filter(free), key)
    for (const [k, ours] of Map.groupBy([...olds.all.values()].filter(open), key)) {
      const others = theirs.get(k)
      if (k && others?.length === ours.length && (often || ours.length === 1)) ours.forEach((b, i) => pair(b, others[i]!))
    }
  }
  const speaks = (i: Held) => !!i.text || i.tag === 'svg', said = (i: Held) => (i.text ? `${i.tag} ${i.text}` : '')
  byKey(i => (speaks(i) ? i.key : ''), false)
  byKey(said, false)
  // A holder is the one that holds most of what it held.
  for (const item of [...olds.all.values()].filter(i => i.inside.length && open(i)).sort((p, q) => p.depth - q.depth)) {
    const votes = new Map<Held, number>()
    for (const child of item.inside) {
      const now = news.all.get(to.get(child.mark) ?? ''), holder = news.all.get(now?.within ?? '')
      if (holder && free(holder)) votes.set(holder, (votes.get(holder) ?? 0) + 1)
    }
    const [most] = [...votes].sort((p, q) => q[1] - p[1])
    if (most && most[1] * 2 >= Math.min(item.inside.length, most[0].inside.length)) pair(item, most[0])
  }
  // Inside a pair, what is left is matched by its kind and its words, in order.
  // The same kind at the same place is the same one, said otherwise.
  const among = (b: readonly Held[], a: readonly Held[]) => {
    const ours = b.filter(open), theirs = a.filter(free)
    if (!ours.length || !theirs.length) return
    const only = lone(ours), alone = lone(theirs)
    const tries: ((o: Held, t: Held) => boolean)[] = [
      (o, t) => o.key === t.key,
      (o, t) => o.tag === t.tag && alike(o.text, t.text) >= ALIKE,
      (o, t) => !!o.text && o.text === t.text,
      (o, t) => o.tag === t.tag && o.kind === t.kind,
      (o, t) => o.tag === t.tag && only(o) && alone(t),
    ]
    for (const fits of tries) for (const o of ours) {
      const t = open(o) ? theirs.find(one => free(one) && fits(o, one)) : undefined
      if (t) pair(o, t)
    }
  }
  among(olds.tops, news.tops)
  // A pair that is found on the way stands last in the list, and has its turn.
  for (const [m, n] of to) among(olds.all.get(m)!.inside, news.all.get(n)!.inside)
  byKey(said, true)
  return to
}

// Something that came out otherwise in one frame, and how it leads back to what
// its author wrote. Every finding names all that can have made it so. What
// really leads back is what was changed itself, by the shortest way.
import type { Thing } from './laid.ts'

/** In the order in which a reader wants to know them. */
export const KINDS = ['page', 'name', 'wrote', 'rule', 'lost', 'pixels', 'shown', 'words', 'lines', 'letters', 'colour', 'look', 'size', 'place', 'made', 'height'] as const
export type Kind = (typeof KINDS)[number]

/** From where to where, or how far. */
export type Step = readonly [was: number, is: number]
export type What =
  /** One thing that is said, or several, each of which is held against the other frames by itself. `always` is what is the same in every frame. */
  | { readonly text: string | readonly string[]; readonly always?: string; readonly enclosed?: number }
  /** How far it moved to the right and down. */
  | { readonly right: number; readonly down: number }
  | { readonly wide?: Step; readonly high?: Step }

export interface Finding {
  /** What it is about: `e12 size`, `title.size`, `<style>`. Of one thing there can be several. */
  readonly key: string
  readonly kind: Kind
  /** None for a name, a rule and the page. */
  readonly thing?: Thing
  /** What a line without a thing begins with. */
  readonly who?: string
  readonly what: What
  /**
   * All that makes it so as a page is laid out, as far as that came out
   * otherwise: from what is written to letters, widths, lines and heights, and
   * from what is before to what is after.
   */
  readonly hangs: Iterable<string>
  /** What it is the sum of. Each of these counts, however it came about itself. */
  readonly parts?: Iterable<string>
  /** What can make it so against that way, such as a neighbour that needs less room. It counts where nothing else explains it. */
  readonly far?: Iterable<string>
  /** Its author wrote it, so that it needs no cause. */
  readonly root?: boolean
  /** Marks of elements that may have been written instead, so that it hangs on them even if nothing is told of them. */
  readonly or?: readonly string[]
  /** It is told elsewhere or cannot be seen itself, and only leads on. */
  readonly untold?: boolean
  /** The names that it only follows. Their lines tell that they show in it. */
  readonly shows?: readonly string[]
  /** The keys of others that its line tells, too. */
  readonly speaks?: readonly string[]
}

export interface Traced {
  readonly because: ReadonlySet<string>
  /** What was written that all of it leads back to. Empty when nothing explains it. */
  readonly roots: ReadonlySet<string>
}

/** All that is said under one key. */
interface Node {
  root: boolean
  untold: boolean
  readonly near: Set<string>
  readonly parts: Set<string>
  readonly far: Set<string>
  readonly or: Set<string>
}

function nodesOf(findings: readonly Finding[]): Map<string, Node> {
  const all = new Map<string, Node>()
  for (const { key, hangs, parts = [], far = [], root = false, untold = false, or = [] } of findings) {
    const node = all.get(key) ?? { root: false, untold: true, near: new Set<string>(), parts: new Set<string>(), far: new Set<string>(), or: new Set<string>() }
    node.root ||= root || or.length > 0
    node.untold &&= untold
    for (const [said, keys] of [[node.near, hangs], [node.parts, parts], [node.far, far], [node.or, or]] as const) for (const k of keys) said.add(k)
    all.set(key, node)
  }
  // What came out as it was is named, too, and explains nothing.
  for (const [key, { near, parts, far }] of all) for (const keys of [near, parts, far]) for (const k of keys) if (k === key || !all.has(k)) keys.delete(k)
  return all
}

/** The same links from their other ends: by each key, those that hang on it. */
function turned(links: Iterable<readonly [key: string, on: Iterable<string>]>): Map<string, string[]> {
  const found = new Map<string, string[]>()
  for (const [key, on] of links) for (const k of on) {
    const known = found.get(k)
    if (known) known.push(key); else found.set(k, [key])
  }
  return found
}

export function traced(findings: readonly Finding[]): (key: string) => Traced {
  const all = nodesOf(findings)
  const onNear = turned([...all].flatMap(([key, { near, parts }]) => [[key, near] as const, [key, parts] as const])), onFar = turned([...all].map(([key, { far }]) => [key, far] as const))

  // From what was written on, with as few steps against the way as can be.
  const levels = new Map<string, number>()
  let next = [...all].flatMap(([key, { root }]) => (root ? [key] : []))
  for (let level = 0; next.length; level++) {
    const reached = new Set(next)
    for (const key of reached) {
      levels.set(key, level)
      for (const k of onNear.get(key) ?? []) if (!levels.has(k)) reached.add(k)
    }
    next = [...reached].flatMap(key => onFar.get(key) ?? []).filter(k => !levels.has(k))
  }

  /** Of all that each of them names, what really leads back. */
  const causes = new Map([...levels].map(([key, level]): [string, readonly string[]] => {
    const { root, near, parts, far } = all.get(key)!
    return [key, [
      ...[...parts].filter(k => levels.has(k)),
      ...[...near].filter(k => root || levels.get(k) === level),
      ...(root ? [] : [...far].filter(k => levels.get(k) === level - 1)),
    ]]
  }))

  // Each root is carried to all that hangs on it.
  const roots = new Map([...levels.keys()].map(key => [key, new Set<string>()])), leads = turned([...causes].filter(([key]) => !all.get(key)!.root))
  for (const [root, node] of all) {
    if (!node.root) continue
    const reached = new Set([root])
    for (const key of reached) {
      roots.get(key)!.add(root)
      for (const k of leads.get(key) ?? []) reached.add(k)
    }
  }

  return key => {
    const because = new Set(all.get(key)?.or), passed = new Set<string>(causes.get(key))
    for (const k of passed) {
      // What is not told itself is passed by.
      if (!all.get(k)!.untold) { because.add(k); continue }
      for (const more of causes.get(k) ?? []) passed.add(more)
    }
    because.delete(key)
    return { because, roots: roots.get(key) ?? new Set() }
  }
}

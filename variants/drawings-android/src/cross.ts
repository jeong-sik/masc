// Crosses designs by name. A foundation takes whole facets of others: their
// colours, their type, their spacing. What is taken keeps its relations, so a
// size that follows the text follows the text it now stands beside. No model is
// asked. The promises stay those of the design that takes: it is still held to
// all that it said, also where the other had said something else.
import { type Definition, type Facet, FACETS, type Foundation, needsOf } from './foundation.ts'

export interface Taken { readonly facet: Facet; readonly from: Foundation }
export interface Crossed {
  readonly foundation: Foundation
  /** Every name of the design that keeps its value: neither its own line nor any that it is made of was taken. */
  readonly stays: readonly string[]
}

export function cross(name: string, base: Foundation, taken: readonly Taken[]): Crossed {
  const lines = new Map(base.definitions.map(d => [d.name, d]))
  for (const { facet, from } of taken) {
    const theirs = new Map(from.definitions.map(d => [d.name, d]))
    // A name that a taken line is made of comes along when there is none here.
    const bring = (d: Definition) => {
      lines.set(d.name, d)
      for (const wanted of needsOf(d)) { const more = theirs.get(wanted); if (more && !lines.has(wanted)) bring(more) }
    }
    for (const d of from.definitions) if (d.facet === facet) bring(d)
  }
  // What is made of a name that was replaced changes with it, and so on.
  const changed = new Set(base.definitions.filter(d => lines.get(d.name) !== d).map(d => d.name))
  for (let before = -1; before < changed.size;) {
    before = changed.size
    for (const d of base.definitions) if (needsOf(d).some(n => changed.has(n))) changed.add(d.name)
  }
  const stays = base.definitions.filter(d => !changed.has(d.name)).map(d => d.name)
  return { foundation: { name, about: base.about, definitions: [...lines.values()], promises: base.promises, unmeasurable: base.unmeasurable }, stays }
}

const aligned = (rows: readonly (readonly [string, string, string | undefined])[], indent: string) => {
  const name = Math.max(0, ...rows.map(r => r[0].length)), value = Math.max(0, ...rows.filter(r => r[2]).map(r => r[1].length))
  return rows.map(([n, v, why]) => `${indent}${n.padEnd(name)} = ${why ? `${v.padEnd(value)}  because ${why}` : v}`)
}

/** A foundation as it is written: the screen, the facets in their order, then the promises. */
export function write({ name, about, definitions, promises, unmeasurable }: Foundation): string {
  const of = (facet: Facet | undefined) => definitions.filter(d => d.facet === facet).map(d => [d.name, d.text, d.because] as const)
  return [
    `foundation ${name}${about ? ` "${about}"` : ''}`,
    ...aligned(of(undefined), ''),
    ...FACETS.flatMap(facet => { const rows = of(facet); return rows.length ? [facet, ...aligned(rows, '  ')] : [] }),
    ...promises.map(p => `keep ${p.text}${p.because ? `  because ${p.because}` : ''}`),
    ...unmeasurable.map(({ text }) => text),
  ].join('\n') + '\n'
}

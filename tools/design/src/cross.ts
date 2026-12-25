// Crosses designs by name. A foundation takes whole facets of others: their
// colours, their type, their spacing. What is taken keeps its relations, so a
// size that follows the text follows the text it now stands beside. No model is
// asked, and what comes out is drawn and held to its promises like any other.
import type { Definition, Facet, Foundation, Measure, Promise_ } from './foundation.ts'
import { FACETS, needs } from './foundation.ts'

/** The facet whose decisions a promise watches over. */
const WATCHES = {
  contrast: 'colour', area: 'colour', hues: 'colour',
  weights: 'type', faces: 'type', lead: 'type',
  sizes: 'scale', smallest: 'scale', line: 'scale',
  edges: 'space', boxes: 'space', nest: 'space', screens: 'space',
  radius: 'shape', shadows: 'shape', motion: 'motion',
} as const satisfies Record<Measure, Facet>

export interface Taken { readonly facet: Facet; readonly from: Foundation }
export interface Crossed {
  readonly foundation: Foundation
  /** Names that only the first design has and that are made of none it shares: they stay as they were. */
  readonly stays: readonly string[]
}

export function cross(name: string, base: Foundation, taken: readonly Taken[]): Crossed {
  const lines = new Map(base.definitions.map(d => [d.name, d])), stays: string[] = []
  let promises: readonly Promise_[] = base.promises
  for (const { facet, from } of taken) {
    const theirs = new Map(from.definitions.map(d => [d.name, d])), wants = new Map(needs(from).map(n => [n.name, n.needs]))
    // A name that a taken line is made of comes along when there is none here.
    const bring = (d: Definition) => {
      lines.set(d.name, d)
      for (const wanted of wants.get(d.name) ?? []) { const more = theirs.get(wanted); if (more && !lines.has(wanted)) bring(more) }
    }
    for (const d of from.definitions) if (d.facet === facet) bring(d)
    promises = [...promises.filter(p => WATCHES[p.measure] !== facet), ...from.promises.filter(p => WATCHES[p.measure] === facet)]
    const ours = new Map(needs(base).map(n => [n.name, n.needs]))
    const follows = (own: string): boolean => theirs.has(own) || (ours.get(own) ?? []).some(follows)
    for (const d of base.definitions) if (d.facet === facet && !follows(d.name)) stays.push(d.name)
  }
  return { foundation: { name, about: base.about, definitions: [...lines.values()], promises }, stays }
}

const aligned = (rows: readonly (readonly [string, string, string | undefined])[], indent: string) => {
  const name = Math.max(0, ...rows.map(r => r[0].length)), value = Math.max(0, ...rows.filter(r => r[2]).map(r => r[1].length))
  return rows.map(([n, v, why]) => `${indent}${n.padEnd(name)} = ${why ? `${v.padEnd(value)}  because ${why}` : v}`)
}

/** A foundation as it is written: the screen, the facets in their order, then the promises. */
export function write({ name, about, definitions, promises }: Foundation): string {
  const of = (facet: Facet | undefined) => definitions.filter(d => d.facet === facet).map(d => [d.name, d.text, d.because] as const)
  return [
    `foundation ${name}${about ? ` "${about}"` : ''}`,
    ...aligned(of(undefined), ''),
    ...FACETS.flatMap(facet => { const rows = of(facet); return rows.length ? [facet, ...aligned(rows, '  ')] : [] }),
    ...promises.map(p => `keep ${p.text}${p.because ? `  because ${p.because}` : ''}`),
  ].join('\n') + '\n'
}

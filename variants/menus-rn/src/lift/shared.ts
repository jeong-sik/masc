// The names that all foundations share, so that one can take the colours or
// the type of another, and what each of them is for.
import { dashed } from '../foundation.ts'

const ALL = [
  ['paper', 'colour'], ['paper.alt', 'colour'], ['ink', 'colour'], ['ink.soft', 'colour'], ['rule', 'colour'], ['accent', 'colour'], ['accent.ink', 'colour'],
  ['title.face', 'face'], ['text.face', 'face'], ['title.weight', 'weight'], ['head.weight', 'weight'], ['text.weight', 'weight'],
  ['title.lead', 'lead'], ['text.lead', 'lead'], ['title.track', 'track'], ['text.track', 'track'],
  ['title.size', 'size'], ['head.size', 'size'], ['lead.size', 'size'], ['text.size', 'size'], ['note.size', 'size'],
  ['edge', 'space'], ['gap.tight', 'space'], ['gap', 'space'], ['gap.wide', 'space'], ['gap.section', 'space'], ['measure', 'measure'],
  ['radius', 'radius'], ['radius.control', 'radius'], ['rule.width', 'line'], ['quick', 'time'], ['slow', 'time'], ['ease', 'curve'],
] as const
export type Role = (typeof ALL)[number][0]

/** By a name as CSS has it. `at` is its place among them. */
const KNOWN = new Map(ALL.map(([role, sort], at) => [dashed(role), { role, sort, at }] as const))
/** The shared name that is the same word as this one. In CSS a full stop and a hyphen are the same. */
export const sharedAs = (name: string) => KNOWN.get(dashed(name))

// Where DESIGN.md sends somebody who has the files for one kind of code alone.
import assert from 'node:assert/strict'
import { OTHER, WHOLE } from '../src/carry/begin.ts'
import type { Start } from '../src/carry/starts.ts'

/** Whether this names one of the files, or a folder that some of them are in. */
const isIn = (files: readonly string[], name: string): boolean => files.some(file => file === name || file.startsWith(`${name.replace(/\/$/, '')}/`))
/** The files of a release that this section of its guide names. What it says of the whole release is for whoever has that. */
const namedIn = (section: string, all: readonly string[]): readonly string[] =>
  section.split(/(?<=[.:])\s/).filter(sentence => !sentence.includes(WHOLE)).flatMap(sentence => [...sentence.matchAll(/`([^`\n]+)`/g)].map(([, name]) => name!)).filter(name => isIn(all, name))

/** The names on the way to each place in a tree that says one of these words. */
export const waysTo = (words: ReadonlySet<string>, what: unknown, way: readonly string[] = []): readonly (readonly string[])[] =>
  typeof what === 'string' ? (words.has(what) ? [way] : []) : Object.entries(what ?? {}).flatMap(([name, held]) => waysTo(words, held, Array.isArray(what) ? way : [...way, name]))

/** Those that build with the parts by what the guide says of each. An app has its own names for them. */
const SITES: ReadonlySet<Start['kit']> = new Set(['web', 'react'])
/** What the guide tells somebody to open, to copy or to run who has not got it, for each kind of code. */
export function missedIn(guide: string, begin: readonly Start[], all: readonly string[]): readonly string[] {
  const sections = guide.split(/^(?=##+ )/m), called = (heading: string) => sections.filter(section => section.startsWith(`${heading}\n`))
  const missed = begin.flatMap(({ kit, writes, takes }) => {
    const own = kit === 'other' ? called(OTHER) : sections.filter(section => writes.length > 0 && writes.every(({ code }) => section.includes(`\n${code}\n`)))
    const named = [...called('## How to begin'), ...own, ...called('### In another framework'), ...(SITES.has(kit) ? called('## Components') : [])].flatMap(section => namedIn(section, all))
    assert.ok(own.length === 1 && named.length > 0, `the guide says nothing for ${kit}`)
    return named.filter(name => !isIn(takes, name)).map(name => `${name} for ${kit}`)
  })
  // The list of the files says apart which of them no kind of code takes.
  const taken = begin.flatMap(({ takes }) => takes)
  return [...missed, ...called('## Files').flatMap(section => namedIn(section, all)).filter(name => !isIn(taken, name))]
}

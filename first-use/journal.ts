// What happened on the way, in order: the parts, how long each step took, and
// what a person would stumble over. It is written for somebody who was not there.
import { mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { extname, join, resolve } from 'node:path'
import { parseArgs } from 'node:util'

const { values } = parseArgs({ options: { prefix: { type: 'string' }, out: { type: 'string' } } })
if (!values.prefix || !values.out) throw new Error('usage: node walk.ts --prefix FOLDER --out FOLDER')
/** Where masc is installed, and the folder that somebody reads afterwards. */
export const prefix = resolve(values.prefix), out = resolve(values.out)
export const pictures = join(out, 'pictures'), requests = join(out, 'requests')
for (const folder of [pictures, requests]) mkdirSync(folder, { recursive: true })

const SHORTEST_SECRET = 8
const secrets = new Set<string>()
/** Keys, sessions and links with which one signs in. The run is public, and nobody has a use for them there. */
export function hide(text: string): void { const bare = text.trim(); if (bare.length >= SHORTEST_SECRET) secrets.add(bare) }
export const clean = (text: string): string => [...secrets].reduce((said, secret) => said.replaceAll(secret, '***'), text)

const lines: string[] = [], findings: string[] = [], broken: string[] = []
export function say(line: string): void { lines.push(clean(line)); console.log(clean(line)) }

/** Something on the way that a person would stumble over. It does not end the walk. */
export function found(what: string): void { findings.push(clean(what)); say(`  ! ${what}`) }

/** Looks at what should be so. When it is not, that is a finding. */
export function expect(what: string, holds: boolean, seen = ''): void {
  if (holds) say(`  ok  ${what}`)
  else found(`${what}: no${seen === '' ? '' : ` (${seen})`}`)
}

export const seconds = (from: number): string => `${((performance.now() - from) / 1000).toFixed(1)} s`

/** One thing that is done, with its time. */
export async function step<T>(name: string, what: () => Promise<T>): Promise<T> {
  const from = performance.now()
  const got = await what()
  say(`  ${seconds(from).padStart(8)}  ${name}`)
  return got
}

/** The first line of what went wrong. What Playwright adds below it can hold the headers of a request. */
export const reason = (problem: unknown): string => {
  const told = problem instanceof Error ? problem.message : String(problem)
  return told.split('\n').slice(0, 4).join(' | ').slice(0, 600)
}

/** A part of the way. One that breaks off is written down, and the next one is tried all the same. */
export async function part(name: string, what: () => Promise<void>, onBreak: (name: string) => Promise<void>): Promise<boolean> {
  const from = performance.now()
  say(`\n${name}`)
  try {
    await what()
    say(`  = ${seconds(from)}`)
    return true
  } catch (problem) {
    broken.push(name)
    say(`  X breaks off after ${seconds(from)}: ${reason(problem)}`)
    await onBreak(name).catch((other: unknown) => say(`  X and there is no picture of it: ${reason(other)}`))
    return false
  }
}

const READABLE = new Set(['.txt', '.md', '.json', '.log', '.tsv', '.toml', '.html'])

/** Writes all of it down, and takes out of every text what was to be hidden. Says whether the whole way could be walked. */
export function finish(): boolean {
  const told = [
    ...lines,
    `\n${findings.length} things to look at`, ...findings.map((one, i) => `  ${i + 1}. ${one}`),
    `\n${broken.length} parts broke off`, ...broken.map(one => `  - ${one}`), '',
  ]
  writeFileSync(join(out, 'journal.txt'), told.join('\n'))
  for (const entry of readdirSync(out, { recursive: true, withFileTypes: true })) {
    if (!entry.isFile() || !READABLE.has(extname(entry.name))) continue
    const file = join(entry.parentPath, entry.name), text = readFileSync(file, 'utf8'), bare = clean(text)
    if (bare !== text) writeFileSync(file, bare)
  }
  console.log(told.slice(lines.length).join('\n'))
  return broken.length === 0
}

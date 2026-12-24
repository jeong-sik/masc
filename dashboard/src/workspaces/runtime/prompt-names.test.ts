import { readdirSync, readFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { describe, expect, it } from 'vitest'
import { NAMED_PROMPT_KEYS } from './prompt-names'

const PROMPTS = resolve(import.meta.dirname, '../../../../config/prompts')

/** The prompts that ship: a file with front matter is one, and each `### <key> …` section in it is another. */
function shippedKeys(): ReadonlySet<string> {
  const keys = new Set<string>()
  for (const file of readdirSync(PROMPTS).filter((name) => name.endsWith('.md'))) {
    const stem = file.slice(0, -'.md'.length)
    keys.add(stem)
    for (const [, section] of readFileSync(join(PROMPTS, file), 'utf8').matchAll(/^### ([\w.-]+)/gm)) keys.add(`${stem}.${section}`)
  }
  return keys
}

describe('prompt names', () => {
  it('names only prompts that ship, each once', () => {
    const shipped = shippedKeys()
    expect(NAMED_PROMPT_KEYS.filter((key) => !shipped.has(key))).toEqual([])
    expect(new Set(NAMED_PROMPT_KEYS).size).toBe(NAMED_PROMPT_KEYS.length)
  })
})

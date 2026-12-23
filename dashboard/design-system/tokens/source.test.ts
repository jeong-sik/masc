import { describe, it, expect } from 'vitest'
import { source } from './source'

const ALL = [...source.raw, ...source.semantic]

describe('design-system tokens (source.ts)', () => {
  it('every token name is a valid CSS custom-property ident', () => {
    const bad = ALL.filter((t) => !/^[a-z0-9_-]+$/i.test(t.name)).map((t) => t.name)
    expect(bad).toEqual([])
  })

  it('emits zero duplicate token names', () => {
    const counts = new Map<string, number>()
    for (const t of ALL) counts.set(t.name, (counts.get(t.name) ?? 0) + 1)
    const dupes = [...counts.entries()].filter(([, c]) => c > 1).map(([name]) => name)
    expect(dupes).toEqual([])
  })
})

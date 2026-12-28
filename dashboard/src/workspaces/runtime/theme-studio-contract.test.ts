import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { describe, expect, it } from 'vitest'
import { THEMES } from '../../lib/appearance-names'
import { PALETTE_BASES, PALETTE_COLORS, PALETTE_EXAMPLES, paletteSchema, parsePalette } from '../../lib/palette-format'
import { isRecord } from '../../lib/type-guards'
import { THEME_STUDIO_OUTPUT, THEME_STUDIO_PACKAGE } from './theme-studio-contract'

const directory = resolve(import.meta.dirname, '../../../../addons', THEME_STUDIO_PACKAGE)
const read = (path: string): unknown => JSON.parse(readFileSync(resolve(directory, path), 'utf8'))

describe('Exact Output and dashboard palette formats', () => {
  it('asks only for the fields the import parser accepts', () => {
    const schema = read(`schemas/${THEME_STUDIO_OUTPUT}.json`)
    const local = paletteSchema()
    if (!isRecord(schema) || !isRecord(schema.properties)) throw new Error('Missing palette schema')
    expect(schema.additionalProperties).toBe(false)
    expect(schema.required).toEqual(local.required)
    expect(Object.keys(schema.properties).sort()).toEqual([...local.required].sort())
    for (const key of local.required) expect(schema.properties[key]).toMatchObject({ type: 'string' })
    expect(schema.properties.base).toMatchObject({ enum: PALETTE_BASES })
  })

  it('chooses readable ink for each supported base in the worker and in the browser', () => {
    const groups = read('bases.json')
    if (!isRecord(groups)) throw new Error('Missing palette groups')
    for (const scheme of ['light', 'dark'] as const) {
      const bases = groups[scheme]
      if (!Array.isArray(bases)) throw new Error('Missing palette group')
      expect([...bases].sort()).toEqual(PALETTE_BASES.filter(base => THEMES[base].scheme === scheme).sort())
      for (const base of bases) {
        const sample = { ...PALETTE_EXAMPLES[scheme], base }
        expect(parsePalette(sample)).toEqual({ ok: true, value: sample })
        for (const field of PALETTE_COLORS) {
          expect(parsePalette({ ...sample, [field]: 'url(art)' }).ok).toBe(false)
        }
        expect(parsePalette({ ...sample, text: sample.panel }).ok).toBe(false)
        expect(parsePalette({ ...sample, style: {} }).ok).toBe(false)
      }
    }
  })
})

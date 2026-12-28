import { PICTURE_THEMES, THEMES } from './appearance-names'
import { err, ok, type Result } from './result'
import { isRecord } from './type-guards'

export const PALETTE_BASES = ['dark', 'light', ...PICTURE_THEMES] as const
export type PaletteBase = typeof PALETTE_BASES[number]
type Scheme = typeof THEMES[PaletteBase]['scheme']
const SURFACES = ['background', 'panel'] as const
const INKS = ['text', 'accent', 'action'] as const
export const PALETTE_COLORS = [...SURFACES, ...INKS] as const
export type PaletteColor = typeof PALETTE_COLORS[number]
type Ink = typeof INKS[number]
type Surface = typeof SURFACES[number]

/** A palette is data. The base owns artwork, typography and motion. */
export type LocalPalette = Readonly<{
  id: string
  name: string
  base: PaletteBase
} & Record<PaletteColor, string>>

export const PALETTE_EXAMPLES = {
  dark: {
    id: 'lagoon', name: '산호초', base: 'glass', background: '#071d22', panel: '#0d3036',
    text: '#e5fff7', accent: '#7cf6e7', action: '#ffc98a',
  },
  light: {
    id: 'ripple', name: '파문', base: 'quiet', background: '#dcf2ec', panel: '#f3fbf5',
    text: '#143f49', accent: '#116464', action: '#903e50',
  },
} as const satisfies Record<Scheme, LocalPalette>

export const PALETTE_FILE_BYTES = 16 * 1024
export const NAME_LIMIT = 60
export const ID_LIMIT = 40
const SLUG = /^[a-z0-9][a-z0-9-]*$/
const HEX = /^#[0-9a-fA-F]{6}$/
const KEYS = ['id', 'name', 'base', ...PALETTE_COLORS] as const
const MINIMUM = { text: 7, accent: 4.5, action: 4.5 } as const satisfies Record<Ink, number>

// The editor checks the shape. Import also checks the source bytes, duplicate
// members, Unicode controls, and the relationship between colours.
export function paletteSchema() {
  const surfaces = SURFACES.join(' and ')
  const color = { type: 'string', pattern: HEX.source }
  return {
    $schema: 'http://json-schema.org/draft-07/schema#',
    title: 'MASC dashboard palette v1',
    description: `UTF-8 JSON up to ${PALETTE_FILE_BYTES} bytes. Use unique keys. Check contrast in the dashboard before sharing.`,
    type: 'object',
    required: KEYS,
    additionalProperties: false,
    properties: {
      id: { type: 'string', maxLength: ID_LIMIT, pattern: SLUG.source, description: 'Unique ID in this browser.' },
      name: { type: 'string', maxLength: NAME_LIMIT, pattern: '\\S', description: 'Display name without control or format characters.' },
      base: {
        type: 'string',
        oneOf: PALETTE_BASES.map(base => ({
          const: base,
          title: `${THEMES[base].name.ko} · ${THEMES[base].name.en} (${THEMES[base].scheme})`,
          description: THEMES[base].scheme === 'light' ? 'Use dark ink on light surfaces.' : 'Use light ink on dark surfaces.',
        })),
      },
      ...Object.fromEntries(SURFACES.map(key => [key, color])),
      ...Object.fromEntries(INKS.map(key => [key, { ...color, description: `At least ${MINIMUM[key]}:1 on both ${surfaces}.` }])),
    },
    examples: Object.values(PALETTE_EXAMPLES),
  }
}

export function samePalette(a: LocalPalette, b: LocalPalette): boolean {
  return KEYS.every(key => a[key] === b[key])
}

function luminance(hex: string): number {
  const channel = (offset: number) => {
    const srgb = Number.parseInt(hex.slice(offset, offset + 2), 16) / 255
    return srgb <= 0.04045 ? srgb / 12.92 : ((srgb + 0.055) / 1.055) ** 2.4
  }
  return 0.2126 * channel(1) + 0.7152 * channel(3) + 0.0722 * channel(5)
}

export function isPaletteColor(x: unknown): x is string {
  return typeof x === 'string' && HEX.test(x)
}

export type PaletteIssue =
  | 'format' | 'id' | 'name' | 'base'
  | { readonly kind: 'hex'; readonly field: PaletteColor }
  | { readonly kind: 'direction'; readonly ink: Ink; readonly surface: Surface; readonly scheme: Scheme }
  | { readonly kind: 'contrast'; readonly ink: Ink; readonly surface: Surface; readonly ratio: number; readonly minimum: number }

export function parsePalette(raw: unknown): Result<LocalPalette, PaletteIssue> {
  if (!isRecord(raw) || Object.keys(raw).length !== KEYS.length
      || !KEYS.every(key => Object.hasOwn(raw, key))) return err('format')
  const { id, name } = raw
  if (typeof id !== 'string' || id.length > ID_LIMIT || !SLUG.test(id)) return err('id')
  if (typeof name !== 'string' || !name.trim() || Array.from(name).length > NAME_LIMIT || /[\p{Cc}\p{Cf}]/u.test(name)) return err('name')
  const base = PALETTE_BASES.find(candidate => candidate === raw.base)
  if (!base) return err('base')
  const colors = {} as Record<PaletteColor, string>
  for (const field of PALETTE_COLORS) {
    const value = raw[field]
    if (!isPaletteColor(value)) return err<PaletteIssue>({ kind: 'hex', field })
    colors[field] = value
  }
  const scheme = THEMES[base].scheme
  for (const surface of SURFACES) {
    const paper = luminance(colors[surface]) + 0.05
    for (const ink of INKS) {
      const glyph = luminance(colors[ink]) + 0.05
      const ratio = scheme === 'light' ? paper / glyph : glyph / paper
      if (ratio < 1) return err<PaletteIssue>({ kind: 'direction', ink, surface, scheme })
      const minimum = MINIMUM[ink]
      if (ratio < minimum) return err<PaletteIssue>({ kind: 'contrast', ink, surface, ratio, minimum })
    }
  }
  return ok({ id, name: name.trim(), base, ...colors })
}

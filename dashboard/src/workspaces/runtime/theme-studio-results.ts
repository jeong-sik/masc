import { parsePalette, type LocalPalette } from '../../lib/palette-format'
import { isCount, isRecord } from '../../lib/type-guards'
import type { OperatorAddress } from './addon-operator'
import { isLivePaletteStudio, THEME_STUDIO_PACKAGE } from './theme-studio-contract'
import type { LaneAddonsPayload } from './types'

const REASONS = ['invalid_palette', 'duplicate_id', 'duplicate_palette', 'host_refused', 'invalid_result'] as const
export type PaletteRejection = typeof REASONS[number]

export interface PalettePage {
  readonly palettes: readonly LocalPalette[]
  readonly before: string | null
}
interface Collection extends PalettePage {
  readonly total: number
  readonly pending: number
  readonly rejection: PaletteRejection | null
}

export interface Studio {
  readonly installation: string
  readonly address: OperatorAddress
  readonly collection: Collection | null
}

function page(palettes: readonly LocalPalette[], cursor: unknown, total: number): PalettePage | null {
  if (palettes.length > total || (total > 0 && !palettes.length)) return null
  if (new Set(palettes.map(p => p.id)).size !== palettes.length) return null
  if (cursor === null) return palettes.length === total ? { palettes, before: null } : null
  return palettes.length < total && typeof cursor === 'string' && cursor === palettes.at(-1)?.id
    ? { palettes, before: cursor } : null
}

/** The cursor names the oldest palette on the current page. A new result
 * never moves that boundary. Do not append duplicates or a partial tail. */
export function appendOlder(loaded: PalettePage, total: number, response: unknown): PalettePage | null {
  if (loaded.before === null || !isRecord(response) || response.kind !== 'palette_page'
    || !Array.isArray(response.palettes) || !response.palettes.length) return null
  const palettes = [...loaded.palettes]
  for (const value of response.palettes) {
    const parsed = parsePalette(value)
    if (!parsed.ok) return null
    palettes.push(parsed.value)
  }
  return page(palettes, response.next_before, total)
}

function collectionOf(instance: string, rows: LaneAddonsPayload['rows']): Collection | null {
  const statusLane = instance + '/themes/status'
  const paletteLane = instance + '/themes/palettes'
  let summary: Record<string, unknown> | undefined
  const palettes: LocalPalette[] = []
  for (const row of rows) {
    if (row.lane_id === statusLane) {
      if (summary || row.subject_id !== 'studio' || !isRecord(row.fields)) return null
      summary = row.fields
    } else if (row.lane_id === paletteLane) {
      if (!isRecord(row.fields)) return null
      const parsed = parsePalette(row.fields.palette)
      if (!parsed.ok || row.subject_id !== parsed.value.id || row.title !== parsed.value.name) return null
      palettes.push(parsed.value)
    }
  }
  if (!summary) return null
  const { total, pending, reason, state, next_before } = summary
  if (!isCount(total) || !isCount(pending)) return null
  const first = page(palettes, next_before, total)
  if (!first) return null
  if (state === 'rejected') {
    const rejection = REASONS.find(code => code === reason)
    return rejection ? { ...first, total, pending, rejection } : null
  }
  if (reason !== null || !(state === 'published' && total > 0
    || state === 'pending' && pending > 0 || state === 'idle' && total === 0 && pending === 0)) return null
  return { ...first, total, pending, rejection: null }
}

export function paletteStudios({ configuration, instances, rows }: LaneAddonsPayload): readonly Studio[] {
  if (!configuration) return []
  const studios: Studio[] = []
  for (const declaration of configuration.declarations) {
    if (declaration.package?.id !== THEME_STUDIO_PACKAGE || !declaration.enabled) continue
    const matching = instances.filter(instance => instance.instance_id === declaration.instance_id)
    const live = matching[0]
    if (matching.length !== 1 || !live || !isLivePaletteStudio(declaration, live)) continue
    studios.push({
      installation: declaration.id,
      address: { instance_id: live.instance_id, expected_incarnation: live.incarnation },
      collection: collectionOf(live.instance_id, rows),
    })
  }
  return studios
}

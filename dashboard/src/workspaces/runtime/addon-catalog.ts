/**
 * Runtime → Add-ons: Layer 4 package catalog grouping and module-scoped detail card helpers.
 */

import type { RackModule } from './addon-rack'
import type { MachineStreamSource } from './machine-spectator'
import type { LaneAddonAskRow, LaneAddonInstanceRow } from './types'

export interface CatalogPackageGroup<T extends { readonly id: string }> {
  readonly id: string
  readonly primary: T
  readonly older: readonly T[]
}

/**
 * Group ready catalog packages by package `id`, preserving server order.
 * The first entry per `id` is rendered directly (`primary`); additional revisions fold into `older`.
 */
export function groupCatalogPackages<T extends { readonly id: string }>(
  entries: readonly T[],
): readonly CatalogPackageGroup<T>[] {
  const groups = new Map<string, { readonly primary: T; readonly older: T[] }>()
  for (const entry of entries) {
    const existing = groups.get(entry.id)
    if (existing === undefined) {
      groups.set(entry.id, { primary: entry, older: [] })
    } else {
      existing.older.push(entry)
    }
  }
  return Array.from(groups, ([id, group]): CatalogPackageGroup<T> => ({
    id,
    primary: group.primary,
    older: group.older,
  }))
}

/** Whether the picked module or worker record represents a Browser Lane Add-on. */
export function isBrowserAddonSelection(
  module: Pick<RackModule, 'uiCategory' | 'wiring'> | null,
  instance: Pick<LaneAddonInstanceRow, 'addon_id' | 'package'> | null,
): boolean {
  if (module?.uiCategory === 'browser') return true
  if (module?.wiring !== null && module?.wiring !== undefined && module.wiring.ok && module.wiring.value.browserService) {
    return true
  }
  if (instance?.package?.service === 'browser') return true
  const addonId = instance?.addon_id
  return addonId === 'browser-ego' || addonId === 'browser'
}

export interface ScopedAsks {
  readonly visible: readonly LaneAddonAskRow[]
  readonly otherCount: number
}

/** Filter open Lane-Addon asks to the picked declaration when `installationId` is non-null. */
export function scopeAsksForModule(
  asks: readonly LaneAddonAskRow[],
  installationId: string | null,
): ScopedAsks {
  if (installationId === null) return { visible: asks, otherCount: 0 }
  const visible = asks.filter((ask) => ask.declaration_id === installationId)
  return { visible, otherCount: asks.length - visible.length }
}

/** Machine stream buttons shown inside the `Machine 스트림` card for the current selection. */
export function visibleMachineStreamSources(
  hasSelection: boolean,
  allSources: readonly MachineStreamSource[],
  selectedSource: MachineStreamSource | undefined,
  spectator: MachineStreamSource | null,
): readonly MachineStreamSource[] {
  if (!hasSelection) return allSources
  if (selectedSource !== undefined) {
    return spectator !== null && spectator.id !== selectedSource.id
      ? [selectedSource, spectator]
      : [selectedSource]
  }
  return spectator !== null ? [spectator] : []
}

/** Mirrors `Lane_addon_carried.all` / `Lane_addon_carried.name`. */
export const CARRIED_PACKAGES = ['candle-appraiser', 'hitl-auto-judge'] as const
export type CarriedPackageName = (typeof CARRIED_PACKAGES)[number]

export type DeclarationPackageRef =
  | { readonly kind: 'manifest_path'; readonly manifestPath: string }
  | { readonly kind: 'package'; readonly packageName: CarriedPackageName }

export interface InitialDeclarationInput {
  readonly id: string
  readonly runId: string
  readonly source: DeclarationPackageRef
}

const TOML_SUFFIX = '.toml'
const FILENAME_CONTROL_CHAR = /[\u0000-\u001f\u007f]/
const LONE_SURROGATE = /\p{Cs}/gu

function tomlBasicString(value: string): string {
  const safe = value.replace(LONE_SURROGATE, '\uFFFD')
  return JSON.stringify(safe).replace(/\u007f/g, '\\u007f')
}

/** Suggest a unique installation `id` from `baseId`, appending `-2`, `-3`, ... when already taken. */
export function suggestedInstallationId(baseId: string, takenIds: readonly string[]): string {
  const stem = baseId.trim() || 'addon'
  const taken = new Set(takenIds)
  if (!taken.has(stem)) return stem
  let index = 2
  while (taken.has(`${stem}-${index}`)) index += 1
  return `${stem}-${index}`
}

/**
 * Whether `fileName` is a direct-child `.toml` filename with a non-empty stem, no `/`, `\`, or control chars,
 * matching `Lane_addon_declaration.file_name` (plus rejecting blank stems and surrounding whitespace).
 */
export function isValidDeclarationFileName(fileName: string): boolean {
  if (fileName.length <= TOML_SUFFIX.length) return false
  if (fileName !== fileName.trim()) return false
  if (!fileName.endsWith(TOML_SUFFIX)) return false
  if (fileName.includes('/') || fileName.includes('\\') || FILENAME_CONTROL_CHAR.test(fileName)) return false
  return fileName.slice(0, -TOML_SUFFIX.length).trim() !== ''
}

/**
 * Derive a direct-child `.toml` filename from an installation `id`.
 * Returns `''` when no valid non-empty stem remains; every non-empty return satisfies `isValidDeclarationFileName`.
 */
export function declarationFileNameOf(id: string): string {
  const cleaned = id.trim().replace(/[/\\\u0000-\u001f\u007f]+/g, '-').replace(/^[\s-]+|[\s-]+$/g, '')
  if (cleaned === '' || cleaned === '.' || cleaned === '..') return ''
  if (cleaned.endsWith(TOML_SUFFIX)) {
    return cleaned.slice(0, -TOML_SUFFIX.length).trim() === '' ? '' : cleaned
  }
  return `${cleaned}${TOML_SUFFIX}`
}

/**
 * Build a minimal valid declaration TOML for `POST /api/v1/lane-addons/declaration` (`mode: 'create'`).
 * Emits either `manifest_path` or carried `package` (never both), omits `operator_authority` (RFC 6.3),
 * and omits `binding.records` so non-operator-owned declarations remain valid.
 */
export function buildInitialDeclarationToml(input: InitialDeclarationInput): string {
  const id = input.id.trim()
  const runId = input.runId.trim() || 'default'
  const sourceLine = input.source.kind === 'manifest_path'
    ? `manifest_path = ${tomlBasicString(input.source.manifestPath.trim())}`
    : `package = ${tomlBasicString(input.source.packageName)}`
  return [
    `id = ${tomlBasicString(id)}`,
    `run_id = ${tomlBasicString(runId)}`,
    sourceLine,
    '',
    '[binding]',
    'sources = []',
    '',
  ].join('\n')
}

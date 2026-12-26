/**
 * Lanes → Add-ons: Layer 4 package catalog grouping and module-scoped detail card helpers.
 */

import type { MachineStreamSource } from './machine-spectator'
import type { LaneAddonAskRow } from './types'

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

/** The packages in `Lane_addon_carried.all` that this form offers by itself, by `Lane_addon_carried.name`.
 * The list of installed packages opens the form for the others. */
export const CARRIED_PACKAGES = ['candle-appraiser'] as const
export const DEFAULT_RUN_ID = 'default'

export interface PackageRegistration {
  readonly run_id: string
  readonly arguments: readonly string[]
}

/** `runsOnHost`: the operator allowed this file to run directly on this computer. It holds for the named path only. */
export type DeclarationPackageRef =
  | { readonly kind: 'manifest_path'; readonly manifestPath: string; readonly runsOnHost: boolean }
  | { readonly kind: 'package'; readonly packageName: string; readonly arguments?: readonly string[] }

export interface InitialDeclarationInput {
  readonly id: string
  readonly runId: string
  readonly source: DeclarationPackageRef
}

export interface DeclarationChoices {
  readonly id: string
  readonly source: DeclarationPackageRef
  readonly runId: string | null
  readonly inheritedRunId: string
  readonly suggestion: { readonly packageName: string; readonly registration: PackageRegistration } | null
}

// A second worker must not inherit the first worker's song folder. Bind
// suggested arguments to the same address the consumer checks.
export function declarationInput(choices: DeclarationChoices): InitialDeclarationInput & { readonly otherAddress?: PackageRegistration } {
  const { id, source, runId, inheritedRunId, suggestion } = choices
  if (source.kind === 'package' && suggestion && suggestion.packageName === source.packageName) {
    const { registration } = suggestion
    const group = runId ?? registration.run_id
    if (id.trim() !== suggestion.packageName || group.trim() !== registration.run_id) {
      return { id, runId: group, source, otherAddress: registration }
    }
    return { id, runId: group, source: { ...source, arguments: registration.arguments } }
  }
  return { id, runId: runId ?? inheritedRunId, source }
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
 * Emits either `manifest_path` or carried `package` (never both). The server runs a program directly on this
 * computer only with `operator_authority`: a carried package always has the line, a manifest path has it when
 * the operator allowed that file to run here.
 * Neither has `binding.records`, so non-operator-owned declarations remain valid.
 */
export function buildInitialDeclarationToml(input: InitialDeclarationInput): string {
  const id = input.id.trim()
  const runId = input.runId.trim() || DEFAULT_RUN_ID
  const args = input.source.kind === 'package' ? input.source.arguments : undefined
  const runsOnHost = input.source.kind === 'package' || input.source.runsOnHost
  const sourceLine = input.source.kind === 'manifest_path'
    ? `manifest_path = ${tomlBasicString(input.source.manifestPath.trim())}`
    : `package = ${tomlBasicString(input.source.packageName)}`
  return [
    `id = ${tomlBasicString(id)}`,
    `run_id = ${tomlBasicString(runId)}`,
    ...(runsOnHost ? ['operator_authority = true'] : []),
    sourceLine,
    ...(args?.length ? [`arguments = [${args.map(tomlBasicString).join(', ')}]`] : []),
    '',
    '[binding]',
    'sources = []',
    '',
  ].join('\n')
}

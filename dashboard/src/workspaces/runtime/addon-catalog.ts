/**
 * Lanes → Add-ons: Layer 4 package catalog grouping and module-scoped detail card helpers.
 */

import { expectNullableStringField, expectRequiredArrayField, expectRequiredStringField, expectWireRecord } from '../../lib/wire-decode'
import { decodeImageIssue, type PackagePreview } from './addon-attach'
import { isNonBlank, isStringArray } from '../../lib/type-guards'
import { recordFields } from './addon-inputs'
import { QUIZ_PACKAGE, startingRecords, studyZoneOf, type StudyInstall } from './study-install'
import { THEME_STUDIO_PACKAGE } from './theme-studio-contract'
import type { MachineStreamSource } from './machine-spectator'
import type { LaneAddonAskRow } from './types'

export const VST_PHRASE_PACKAGE = 'vst-phrase'

export interface CatalogPackage {
  readonly manifest_path: string
  readonly id: string
  readonly title: string
  readonly revision: string
  readonly description: string | null
  // The server identifies its own installed copy. Another file with the same ID stays a path.
  readonly carried?: string
  readonly registration?: PackageRegistration
  readonly imageIssue: string | null
}
type CatalogIssue = { readonly path: string; readonly message: string }
export interface PackageCatalogPayload {
  readonly packages: readonly CatalogPackage[]
  readonly issues: readonly CatalogIssue[]
}

export function decodePackageCatalogPayload(raw: unknown): PackageCatalogPayload {
  const ctx = '패키지 목록'
  const rows = expectRequiredArrayField(expectWireRecord(raw, ctx), 'entries', ctx)
  const packages: CatalogPackage[] = []
  const issues: CatalogIssue[] = []
  rows.forEach((row, index) => {
    const label = `${ctx}[${index}]`
    const entry = expectWireRecord(row, label)
    const text = (key: string) => expectRequiredStringField(entry, key, label)
    if (entry.kind === 'issue') {
      issues.push({ path: text('path'), message: text('message') })
      return
    }
    if (entry.kind !== 'package') throw new Error(`${label}: 알 수 없는 항목 종류 "${String(entry.kind)}"입니다.`)
    const identifier = (key: string) => {
      const value = text(key)
      if (!value.trim()) throw new Error(`${label}의 ${key} 값이 비어 있습니다.`)
      return value
    }
    const id = identifier('id')
    const carried = entry.carried === undefined ? undefined : identifier('carried')
    let registration: PackageRegistration | undefined
    if (entry.registration !== undefined) {
      const suggestion = expectWireRecord(entry.registration, `${label}.registration`)
      if (carried !== id || !isNonBlank(suggestion.run_id) || !isStringArray(suggestion.arguments)) {
        throw new Error(`${label} 내장 패키지의 등록 정보를 확인할 수 없습니다.`)
      }
      registration = { run_id: suggestion.run_id, arguments: suggestion.arguments }
    }
    packages.push({
      manifest_path: identifier('manifest_path'), id, carried, registration,
      title: text('title'), revision: identifier('revision'), description: expectNullableStringField(entry, 'description', label),
      imageIssue: decodeImageIssue(entry.image, `${label}.image`),
    })
  })
  return { packages, issues }
}

export function matchesPackagePreview(entry: CatalogPackage, preview: PackagePreview): boolean {
  return preview.manifest_path === entry.manifest_path && preview.package.id === entry.id
    && preview.package.revision === entry.revision
}

export interface CatalogPackageGroup<T extends { readonly id: string }> {
  readonly id: string
  readonly primary: T
  readonly older: readonly T[]
}

/** Put the server's own copy first even when an earlier build's directory sorts before it. */
export function groupCatalogPackages<T extends { readonly id: string; readonly carried?: string }>(
  entries: readonly T[],
): readonly CatalogPackageGroup<T>[] {
  const groups = new Map<string, { readonly primary: T; readonly older: T[] }>()
  for (const entry of entries) {
    const existing = groups.get(entry.id)
    if (existing === undefined) {
      groups.set(entry.id, { primary: entry, older: [] })
    } else if (entry.carried !== undefined && existing.primary.carried === undefined) {
      groups.set(entry.id, { primary: entry, older: [existing.primary, ...existing.older] })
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

/** A manual worker has no declaration and cannot own an installation question. */
export function scopeAsksForModule(
  asks: readonly LaneAddonAskRow[],
  scope: { readonly kind: 'rack' } | { readonly kind: 'module'; readonly installationId: string | null },
): ScopedAsks {
  if (scope.kind === 'rack') return { visible: asks, otherCount: 0 }
  const visible = asks.filter((ask) => ask.declaration_id === scope.installationId)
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

export const DEFAULT_RUN_ID = 'default'

export interface PackageRegistration {
  readonly run_id: string
  readonly arguments: readonly string[]
}

export interface InitialSnapshot {
  readonly sourceId: string
  readonly path: string
}

/** An operator's host permission and the input they chose belong to that manifest path alone. */
export type DeclarationPackageRef =
  | { readonly kind: 'manifest_path'; readonly manifestPath: string; readonly runsOnHost: boolean; readonly snapshot?: InitialSnapshot }
  | { readonly kind: 'package'; readonly packageName: string; readonly arguments?: readonly string[] }

export interface InitialDeclarationInput {
  readonly id: string
  readonly runId: string
  readonly source: DeclarationPackageRef
  readonly study?: StudyInstall
  readonly vstSnapshotPath?: string
}

export interface DeclarationChoices {
  readonly study: StudyInstall
  readonly vstSnapshotPath: string
  readonly id: string
  readonly source: DeclarationPackageRef
  readonly runId: string | null
  readonly inheritedRunId: string
  readonly packages: readonly CatalogPackage[]
}

// A second worker must not inherit the first worker's song folder. Bind
// suggested arguments to the same address the consumer checks.
export function declarationInput(choices: DeclarationChoices): InitialDeclarationInput & { readonly otherAddress?: PackageRegistration } {
  const { id, source, study, runId, inheritedRunId, packages } = choices
  const registration = source.kind === 'package'
    ? packages.find(entry => entry.carried === source.packageName)?.registration : undefined
  const group = runId ?? registration?.run_id ?? inheritedRunId
  const input = {
    id, study, source, runId: group,
    // The draft remembers the path across package changes. Only VST uses it.
    ...(source.kind === 'package' && source.packageName === VST_PHRASE_PACKAGE
      ? { vstSnapshotPath: choices.vstSnapshotPath } : {}),
  }
  if (source.kind !== 'package' || !registration) return input
  if (id.trim() !== source.packageName || group.trim() !== registration.run_id) {
    return { ...input, otherAddress: registration }
  }
  return { ...input, source: { ...source, arguments: registration.arguments } }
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
 * Build the declaration draft for `POST /api/v1/lane-addons/declaration` (`mode: 'create'`).
 * VST Phrase needs the operator's snapshot path before submission.
 * Emits either `manifest_path` or carried `package` (never both). The server runs a program directly on this
 * computer only with `operator_authority`: a carried package always has the line, a manifest path has it when
 * the operator allowed that file to run here.
 * Only the built-in quiz template writes the records selected by the operator.
 */
export function buildInitialDeclarationToml(input: InitialDeclarationInput): string {
  const id = input.id.trim()
  const runId = input.runId.trim() || DEFAULT_RUN_ID
  const args = input.source.kind === 'package' ? input.source.arguments : undefined
  const runsOnHost = input.source.kind === 'package' || input.source.runsOnHost
  const snapshot = input.source.kind === 'manifest_path' ? input.source.snapshot : undefined
  const sourceLine = input.source.kind === 'manifest_path'
    ? `manifest_path = ${tomlBasicString(input.source.manifestPath.trim())}`
    : `package = ${tomlBasicString(input.source.packageName)}`
  const study = input.source.kind === 'package' && input.source.packageName === QUIZ_PACKAGE ? input.study : undefined
  // Empty grants make both the model action and its results operator-only.
  const privateStudio = input.source.kind === 'package' && input.source.packageName === THEME_STUDIO_PACKAGE
  const bindingSnapshot = input.source.kind === 'package' && input.source.packageName === VST_PHRASE_PACKAGE
    ? { sourceId: VST_PHRASE_PACKAGE, path: input.vstSnapshotPath ?? '' }
    : snapshot
  const binding = study ? [
    `language = ${tomlBasicString(study.language.trim())}`,
    `timezone = ${tomlBasicString(studyZoneOf(study.timezone) ?? study.timezone.trim())}`,
    ...startingRecords(study).flatMap((spec) => [
      '', '[[binding.records]]', `source_id = ${tomlBasicString(spec.kind)}`,
      ...Object.entries(recordFields(spec)).map(([key, value]) =>
        `${key} = ${Array.isArray(value) ? `[${value.map(tomlBasicString).join(', ')}]` : tomlBasicString(value)}`),
    ]),
  ] : []
  return [
    `id = ${tomlBasicString(id)}`,
    `run_id = ${tomlBasicString(runId)}`,
    ...(snapshot ? ['enabled = false'] : []),
    ...(runsOnHost ? ['operator_authority = true'] : []),
    sourceLine,
    ...(args?.length ? [`arguments = [${args.map(tomlBasicString).join(', ')}]`] : []),
    '',
    '[binding]',
    ...(bindingSnapshot ? [
      '[[binding.sources]]',
      `source_id = ${tomlBasicString(bindingSnapshot.sourceId.trim())}`,
      'kind = "snapshot_file"',
      `path = ${tomlBasicString(bindingSnapshot.path.trim())}`,
    ] : ['sources = []']),
    ...(privateStudio ? ['records = []'] : []),
    ...binding,
    '',
  ].join('\n')
}

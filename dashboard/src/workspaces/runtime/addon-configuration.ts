/**
 * Runtime → Add-ons: the Lane Add-on declaration folder as the last
 * configuration pass read it (`configuration` in `GET /api/v1/lane-addons`).
 *
 * A file the pass refused before it became a declaration (a manifest the
 * server does not load, a package it does not carry, an unreadable file) is
 * only an issue. A declaration that loaded but did not attach carries its
 * reasons in `application`, and the same sentence can also be an issue. The
 * panel shows every declaration with its state and every reason once, so the
 * operator sees why an installation is missing without reading the API (#56653).
 */

import { html } from 'htm/preact'
import {
  describeWireType,
  expectOptionalRecordArrayField,
  expectOptionalStringField,
  expectRequiredArrayField,
  expectRequiredStringField,
  expectStringElements,
  expectWireRecord,
} from '../../lib/wire-decode'
import type {
  LaneAddonApplication,
  LaneAddonConfiguration,
  LaneAddonConfigurationIssue,
  LaneAddonDeclaration,
  LaneAddonInstanceRow,
  LaneAddonsPayload,
} from './types'

function expectBooleanField(record: Record<string, unknown>, field: string, context: string): boolean {
  const value = record[field]
  if (typeof value !== 'boolean') {
    throw new Error(`${context}: "${field}" 필드는 필수 boolean 입니다 (${describeWireType(value)} 수신).`)
  }
  return value
}

/** The server writes these as JSON null, never omits them. */
function expectNullableStringField(record: Record<string, unknown>, field: string, context: string): string | null {
  const value = record[field]
  if (value === null) return null
  if (typeof value !== 'string') {
    throw new Error(`${context}: "${field}" 필드는 문자열이나 null 이어야 합니다 (${describeWireType(value)} 수신).`)
  }
  return value
}

function decodeApplication(raw: unknown, context: string): LaneAddonApplication {
  const record = expectWireRecord(raw, context)
  const kind = expectRequiredStringField(record, 'kind', context)
  const messages = () =>
    expectStringElements(expectRequiredArrayField<unknown>(record, 'messages', context), 'messages', context)
  switch (kind) {
    case 'starting':
      return { kind }
    case 'cleaning':
      return { kind }
    case 'inactive':
      return { kind }
    case 'applied':
      return { kind, instance_id: expectRequiredStringField(record, 'instance_id', context) }
    case 'failed':
      return { kind, messages: messages() }
    case 'unknown':
      return { kind, messages: messages() }
    default:
      throw new Error(`${context}: 모르는 application kind "${kind}" 입니다.`)
  }
}

function decodeIssue(raw: unknown, context: string): LaneAddonConfigurationIssue {
  const record = expectWireRecord(raw, context)
  return {
    source_path: expectRequiredStringField(record, 'source_path', context),
    id: expectNullableStringField(record, 'id', context),
    message: expectRequiredStringField(record, 'message', context),
  }
}

function decodeDeclaration(raw: unknown, context: string): LaneAddonDeclaration {
  const record = expectWireRecord(raw, context)
  return {
    id: expectRequiredStringField(record, 'id', context),
    source_path: expectRequiredStringField(record, 'source_path', context),
    enabled: expectBooleanField(record, 'enabled', context),
    instance_id: expectNullableStringField(record, 'instance_id', context),
    desired_revision: expectOptionalStringField(record, 'desired_revision', context),
    application: decodeApplication(record.application, `${context}.application`),
    title: expectOptionalStringField(record, 'title', context),
    ui_category: expectOptionalStringField(record, 'ui_category', context),
  }
}

/** `null` when the server has not read the folder yet, and when an older fixture omits the field. */
export function decodeLaneAddonConfiguration(raw: unknown, context: string): LaneAddonConfiguration | null {
  if (raw === undefined || raw === null) return null
  const ctx = `${context} configuration`
  const record = expectWireRecord(raw, ctx)
  return {
    directory: expectRequiredStringField(record, 'directory', ctx),
    complete: expectBooleanField(record, 'complete', ctx),
    issues: expectRequiredArrayField<unknown>(record, 'issues', ctx)
      .map((issue, idx) => decodeIssue(issue, `${ctx} issues[${idx}]`)),
    declarations: expectRequiredArrayField<unknown>(record, 'declarations', ctx)
      .map((declaration, idx) => decodeDeclaration(declaration, `${ctx} declarations[${idx}]`)),
  }
}

/** The Add-ons tab reads the shared Lane Add-ons resource with this decoder; the shell's Add-on menu reads the same cache entry. */
export function decodeLaneAddonsPayload(raw: unknown): LaneAddonsPayload {
  const ctx = 'GET /api/v1/lane-addons'
  const rec = expectWireRecord(raw, ctx)
  return {
    ...(rec as unknown as LaneAddonsPayload),
    configuration: decodeLaneAddonConfiguration(rec.configuration, ctx),
    instances: expectOptionalRecordArrayField<LaneAddonInstanceRow>(rec, 'instances', ctx),
    rows: expectOptionalRecordArrayField<Record<string, unknown>>(rec, 'rows', ctx),
    coverage: expectOptionalRecordArrayField<Record<string, unknown>>(rec, 'coverage', ctx),
  }
}

export interface DeclarationLine {
  readonly id: string
  readonly sourcePath: string
  readonly enabled: boolean
  readonly state: LaneAddonApplication['kind']
  readonly reasons: readonly string[]
}

export interface RefusedFileLine {
  readonly sourcePath: string
  readonly id: string | null
  readonly reasons: readonly string[]
}

export interface ConfigurationView {
  readonly declarations: readonly DeclarationLine[]
  readonly refusedFiles: readonly RefusedFileLine[]
}

/** A source file may carry several distinct issues, including a duplicate declaration ID. */
export function configurationView(configuration: LaneAddonConfiguration): ConfigurationView {
  const issuesByPath = new Map<string, { id: string | null; reasons: Set<string> }>()
  for (const issue of configuration.issues) {
    const existing = issuesByPath.get(issue.source_path)
    if (existing === undefined) {
      issuesByPath.set(issue.source_path, { id: issue.id, reasons: new Set([issue.message]) })
    } else {
      existing.id ??= issue.id
      existing.reasons.add(issue.message)
    }
  }
  const declarations = configuration.declarations.map((declaration): DeclarationLine => {
    const application = declaration.application
    const applicationReasons =
      application.kind === 'failed' || application.kind === 'unknown' ? application.messages : []
    const issueReasons = issuesByPath.get(declaration.source_path)?.reasons ?? []
    issuesByPath.delete(declaration.source_path)
    return {
      id: declaration.id,
      sourcePath: declaration.source_path,
      enabled: declaration.enabled,
      state: application.kind,
      reasons: [...new Set([...applicationReasons, ...issueReasons])],
    }
  })
  const refusedFiles = Array.from(issuesByPath, ([sourcePath, issue]): RefusedFileLine => ({
    sourcePath,
    id: issue.id,
    reasons: [...issue.reasons],
  }))
  return { declarations, refusedFiles }
}

const STATE_LABEL: Readonly<Record<LaneAddonApplication['kind'], string>> = {
  applied: '붙음',
  starting: '시작 중',
  cleaning: '정리 중',
  inactive: '꺼짐',
  failed: '실패',
  unknown: '확인 안 됨',
}

function fileName(path: string): string {
  const slash = path.lastIndexOf('/')
  return slash < 0 ? path : path.slice(slash + 1)
}

const reasonStyle = { fontSize: 'var(--fs-11)', color: 'var(--err-fg)', overflowWrap: 'anywhere' }
const rowStyle = {
  display: 'flex', flexDirection: 'column', gap: 'var(--sp-0)', padding: 'var(--sp-1) var(--sp-2)',
  background: 'var(--bg-2)', borderRadius: 'var(--radius-sm)',
}

export function AddonConfigurationPanel({ configuration }: { configuration: LaneAddonConfiguration | null }) {
  if (configuration === null) return null
  const view = configurationView(configuration)
  const attached = view.declarations.filter((line) => line.state === 'applied').length
  const troubled = view.declarations.filter((line) => line.reasons.length > 0).length + view.refusedFiles.length
  return html`
    <section class="wka-card" aria-label="Lane Add-on 선언" data-testid="addon-configuration"
      style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}>
      <div class="wka-h">
        <h3>선언 ${view.declarations.length + view.refusedFiles.length}개 · 붙음 ${attached} · 문제 ${troubled}</h3>
      </div>
      <div style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)', overflowWrap: 'anywhere' }}>${configuration.directory}</div>
      ${!configuration.complete && html`
        <div role="status" style=${reasonStyle}>선언 폴더를 다 읽지 못했습니다. 아래 목록에 빠진 선언이 있습니다.</div>
      `}
      ${view.refusedFiles.map((line) => html`
        <div key=${`refused-${line.sourcePath}`} style=${rowStyle} data-testid="addon-configuration-refused" title=${line.sourcePath}>
          <span style=${{ fontSize: 'var(--fs-12)' }}>${fileName(line.sourcePath)} · 읽히지 않음</span>
          ${line.reasons.map((reason) => html`<span key=${reason} style=${reasonStyle}>${reason}</span>`)}
        </div>
      `)}
      ${view.declarations.map((line) => html`
        <div key=${`declared-${line.id}`} style=${rowStyle} data-testid="addon-configuration-declaration" title=${line.sourcePath}>
          <span style=${{ fontSize: 'var(--fs-12)' }}>${line.id} · ${STATE_LABEL[line.state]}${line.enabled ? '' : ' (enabled = false)'}</span>
          ${line.reasons.map((reason, idx) => html`<span key=${idx} style=${reasonStyle}>${reason}</span>`)}
        </div>
      `)}
    </section>
  `
}

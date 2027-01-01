/**
 * GraphQL Relay reader for `Query.laneAddons(includeRetained: Boolean)`.
 *
 * Maps the typed `LaneAddonsSnapshot` union arm onto `LaneAddonsPayload` so
 * existing Add-on consumers and the shell menu share one Relay-backed snapshot.
 */

import { parseUniqueJson } from '../../lib/json-unique'
import { graphql } from 'relay-runtime'
import type { LaneAddonActionStatusRelayQuery } from '../../__generated__/LaneAddonActionStatusRelayQuery.graphql'
import type { LaneAddonsRelayQuery } from '../../__generated__/LaneAddonsRelayQuery.graphql'
import { fetchRelaySnapshot, type FetchRelayQueryOptions } from '../../core/relay-environment'
import { decodeFailed, type ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { isStringArray } from '../../lib/type-guards'
import { expectWireRecord } from '../../lib/wire-decode'
import type {
  LaneAddonApplication,
  LaneAddonConfiguration,
  LaneAddonDeclaration,
  LaneAddonInstanceRow,
  LaneAddonsPayload,
} from './lane-addons-types'

const laneAddonsRelayQuery = graphql`
  query LaneAddonsRelayQuery($includeRetained: Boolean) {
    laneAddons(includeRetained: $includeRetained) {
      __typename
      ... on LaneAddonsSnapshot {
        configuration {
          directory
          complete
          issues {
            sourcePath
            declarationId
            message
          }
          declarations {
            declarationId
            sourcePath
            enabled
            title
            runId
            sourceRevision
            desiredRevision
            appliedRevision
            instanceId
            uiCategory
            application {
              kind
              instanceId
              messages
            }
            webhookOutputs
            webhookActions
            packageJson
            visibilityJson
            bindingJson
          }
        }
        instances {
          rawJson
        }
        rows {
          rowId
          laneId
          kind
          title
          observedAt
          subjectId
          clock {
            domain
            value
          }
          actor
          fieldsJson
          evidence {
            uri
            sha256
          }
          relatedIds
        }
        coverage {
          sourceId
          incarnation
          cursor
          complete
          detail
        }
      }
      ... on LaneAddonsUnavailable {
        detail
      }
    }
  }
`

function parseJson(raw: string | null | undefined, label: string): unknown {
  if (raw === null || raw === undefined) return undefined
  try {
    return parseUniqueJson(raw)
  } catch {
    throw new Error(`laneAddons: ${label} JSON을 해석할 수 없습니다.`)
  }
}

function mapApplication(app: {
  readonly kind: string
  readonly instanceId: string | null | undefined
  readonly messages: readonly string[]
}): LaneAddonApplication {
  switch (app.kind) {
    case 'STARTING':
      return { kind: 'starting' }
    case 'CLEANING':
      return { kind: 'cleaning' }
    case 'INACTIVE':
      return { kind: 'inactive' }
    case 'APPLIED':
      if (typeof app.instanceId !== 'string' || app.instanceId.trim() === '') {
        throw new Error('laneAddons: APPLIED application의 instanceId가 비어 있습니다.')
      }
      return { kind: 'applied', instance_id: app.instanceId }
    case 'FAILED':
      return { kind: 'failed', messages: [...app.messages] }
    case 'UNKNOWN':
      return { kind: 'unknown', messages: [...app.messages] }
    default:
      throw new Error(`laneAddons: 알 수 없는 application kind: ${app.kind}`)
  }
}

function mapUiCategory(category: string | null | undefined): string | null {
  if (category === null || category === undefined) return null
  switch (category) {
    case 'MEMORY_JUDGMENT':
      return 'memory_judgment'
    case 'BROWSER':
      return 'browser'
    case 'EXTERNAL_COMMUNICATIONS':
      return 'external_communications'
    case 'VOICE_MEDIA':
      return 'voice_media'
    case 'EXECUTION_ENVIRONMENT':
      return 'execution_environment'
    case 'ANALYSIS':
      return 'analysis'
    default:
      throw new Error(`laneAddons: 알 수 없는 uiCategory: ${category}`)
  }
}

function mapRowKind(kind: string): 'event' | 'value' | 'relation' {
  switch (kind) {
    case 'EVENT':
      return 'event'
    case 'VALUE':
      return 'value'
    case 'RELATION':
      return 'relation'
    default:
      throw new Error(`laneAddons: 알 수 없는 row kind: ${kind}`)
  }
}

/** A package as a worker record or a declaration carries it. */
function mapPackage(raw: unknown, context: string): NonNullable<LaneAddonInstanceRow['package']> {
  const pkg = expectWireRecord(raw, context)
  return { ...pkg, exported_tools: isStringArray(pkg.exported_tools) ? pkg.exported_tools : null }
}

function mapConfiguration(
  config: NonNullable<
    Extract<LaneAddonsRelayQuery['response']['laneAddons'], { __typename: 'LaneAddonsSnapshot' }>['configuration']
  >,
): LaneAddonConfiguration {
  const declarations: LaneAddonDeclaration[] = config.declarations.map((d) => {
    const parsedPkg = parseJson(d.packageJson, `declarations.${d.declarationId}.packageJson`)
    const pkg = parsedPkg === undefined
      ? undefined
      : mapPackage(parsedPkg, `laneAddons.declarations.${d.declarationId}.package`)
    const visibility = parseJson(d.visibilityJson, `declarations.${d.declarationId}.visibilityJson`)
    const binding = parseJson(d.bindingJson, `declarations.${d.declarationId}.bindingJson`)
    return {
      id: d.declarationId,
      source_path: d.sourcePath,
      enabled: d.enabled,
      instance_id: d.instanceId ?? null,
      source_revision: d.sourceRevision ?? null,
      desired_revision: d.desiredRevision ?? null,
      applied_revision: d.appliedRevision ?? null,
      application: mapApplication(d.application),
      title: d.title ?? null,
      ui_category: mapUiCategory(d.uiCategory),
      ...(d.runId ? { run_id: d.runId } : {}),
      ...(pkg === undefined ? {} : { package: pkg }),
      ...(visibility === undefined ? {} : { visibility }),
      ...(binding === undefined ? {} : { binding }),
      ...(d.webhookOutputs.length > 0 ? { webhook_outputs: [...d.webhookOutputs] } : {}),
      ...(d.webhookActions.length > 0 ? { webhook_actions: [...d.webhookActions] } : {}),
    }
  })
  return {
    directory: config.directory,
    complete: config.complete,
    issues: config.issues.map((issue) => ({
      source_path: issue.sourcePath,
      id: issue.declarationId ?? null,
      message: issue.message,
    })),
    declarations,
  }
}

export async function fetchLaneAddonsRelay(
  opts: FetchRelayQueryOptions & { readonly includeRetained?: boolean },
): Promise<Result<LaneAddonsPayload, ApiError>> {
  const res = await fetchRelaySnapshot<LaneAddonsRelayQuery>(
    laneAddonsRelayQuery,
    { includeRetained: opts.includeRetained ?? false },
    opts,
  )
  if (!res.ok) return res
  const root = res.value.laneAddons
  if (root.__typename === 'LaneAddonsUnavailable') {
    return err({
      kind: 'server',
      status: 503,
      code: 'lane_addons_unavailable',
      message: root.detail || 'Add-on 상태를 읽을 수 없습니다.',
      retryable: true,
    })
  }
  if (root.__typename !== 'LaneAddonsSnapshot') {
    return err(decodeFailed('Add-on 응답 형식을 확인할 수 없습니다.'))
  }
  try {
    const instances = root.instances.map((item, idx): LaneAddonInstanceRow => {
      const context = `laneAddons.instances[${idx}]`
      const row = expectWireRecord(parseJson(item.rawJson, `instances[${idx}].rawJson`), context)
      return {
        ...(row as unknown as LaneAddonInstanceRow),
        ...(row.package === undefined ? {} : { package: mapPackage(row.package, `${context}.package`) }),
      }
    })
    const rows = root.rows.map((row, idx): Record<string, unknown> => {
      const parsedFields = parseJson(row.fieldsJson, `rows[${idx}].fieldsJson`)
      const fields = parsedFields === undefined || parsedFields === null
        ? {}
        : expectWireRecord(parsedFields, `laneAddons.rows[${idx}].fields`)
      return {
        id: row.rowId,
        lane_id: row.laneId,
        kind: mapRowKind(row.kind),
        title: row.title,
        observed_at: row.observedAt,
        subject_id: row.subjectId,
        clock: row.clock ? { domain: row.clock.domain, value: row.clock.value } : null,
        actor: row.actor ?? null,
        fields,
        evidence: row.evidence.map((ev) => ({ uri: ev.uri, sha256: ev.sha256 ?? null })),
        related_ids: [...row.relatedIds],
      }
    })
    const coverage = root.coverage.map((c): Record<string, unknown> => ({
      source_id: c.sourceId,
      incarnation: c.incarnation,
      cursor: c.cursor ?? null,
      complete: c.complete,
      detail: c.detail ?? null,
    }))
    return ok({
      configuration: root.configuration ? mapConfiguration(root.configuration) : null,
      instances,
      rows,
      coverage,
    })
  } catch (error) {
    return err(decodeFailed(error instanceof Error ? error.message : 'Add-on 응답을 해석할 수 없습니다.'))
  }
}

const laneAddonActionStatusRelayQuery = graphql`
  query LaneAddonActionStatusRelayQuery($instanceId: String!, $requestId: String!) {
    laneAddonActionStatus(instanceId: $instanceId, requestId: $requestId) {
      __typename
      ... on LaneAddonActionReceipt {
        instanceId
        incarnation
        requestId
        state
        actionJson
        resultJson
        detail
      }
      ... on LaneAddonActionStatusUnavailable {
        unavailableDetail: detail
      }
    }
  }
`

export type LaneAddonActionStateWire =
  | 'queued'
  | 'running'
  | 'confirmed'
  | 'failed_before_effect'
  | 'outcome_unknown'

export interface LaneAddonActionStatusPayload {
  readonly instance_id: string
  readonly incarnation: string
  readonly request_id: string
  readonly state: LaneAddonActionStateWire
  readonly action: unknown
  readonly result: unknown
  readonly detail: string | null
}

function mapActionState(state: string): LaneAddonActionStateWire {
  switch (state) {
    case 'QUEUED':
      return 'queued'
    case 'RUNNING':
      return 'running'
    case 'CONFIRMED':
      return 'confirmed'
    case 'FAILED_BEFORE_EFFECT':
      return 'failed_before_effect'
    case 'OUTCOME_UNKNOWN':
      return 'outcome_unknown'
    default:
      throw new Error(`laneAddonActionStatus: 알 수 없는 state: ${state}`)
  }
}

export async function fetchLaneAddonActionStatusRelay(
  args: { readonly instanceId: string; readonly requestId: string },
  opts: Omit<FetchRelayQueryOptions, 'refusal'> = {},
): Promise<Result<LaneAddonActionStatusPayload, ApiError>> {
  const res = await fetchRelaySnapshot<LaneAddonActionStatusRelayQuery>(
    laneAddonActionStatusRelayQuery,
    { instanceId: args.instanceId, requestId: args.requestId },
    { ...opts, noStore: true },
  )
  if (!res.ok) return res
  const root = res.value.laneAddonActionStatus
  if (root.__typename === 'LaneAddonActionStatusUnavailable') {
    return err({
      kind: 'server',
      status: 503,
      code: 'lane_addon_action_status_unavailable',
      message: root.unavailableDetail || 'Add-on 작업 상태를 읽을 수 없습니다.',
      retryable: true,
    })
  }
  if (root.__typename !== 'LaneAddonActionReceipt') {
    return err(decodeFailed('Add-on 작업 상태 응답 형식을 확인할 수 없습니다.'))
  }
  try {
    const action = parseJson(root.actionJson, 'actionJson')
    const result = root.resultJson == null ? null : parseJson(root.resultJson, 'resultJson')
    return ok({
      instance_id: root.instanceId,
      incarnation: root.incarnation,
      request_id: root.requestId,
      state: mapActionState(root.state),
      action,
      result,
      detail: root.detail ?? null,
    })
  } catch (error) {
    return err(decodeFailed(error instanceof Error ? error.message : 'Add-on 작업 상태 응답을 해석할 수 없습니다.'))
  }
}

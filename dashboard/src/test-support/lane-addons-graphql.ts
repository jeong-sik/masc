import { parseGraphqlRequest } from './graphql-request'

export interface LaneAddonFixtureDeclaration {
  readonly id: string
  readonly source_path: string
  readonly enabled: boolean
  readonly title?: string | null
  readonly run_id?: string | null
  readonly source_revision?: string | null
  readonly desired_revision?: string | null
  readonly applied_revision?: string | null
  readonly instance_id?: string | null
  readonly ui_category?: string | null
  readonly application: Record<string, unknown>
  readonly webhook_outputs?: readonly string[]
  readonly webhook_actions?: readonly string[]
  readonly package?: unknown
  readonly visibility?: unknown
  readonly binding?: unknown
}

export interface LaneAddonFixturePayload {
  readonly configuration?: {
    readonly directory: string
    readonly complete: boolean
    readonly issues: readonly { readonly source_path: string; readonly id: string | null; readonly message: string }[]
    readonly declarations: readonly LaneAddonFixtureDeclaration[]
  } | null
  readonly instances?: readonly unknown[]
  readonly rows?: readonly Record<string, unknown>[]
  readonly coverage?: readonly Record<string, unknown>[]
}

export function isLaneAddonsRelayUrl(url: string): boolean {
  return parseGraphqlRequest(url)?.op === 'LaneAddonsRelayQuery'
}

export function laneAddonsIncludeRetainedFromRequest(url: string, init?: RequestInit): boolean | undefined {
  const retained = parseGraphqlRequest(url, init)?.vars.includeRetained
  return typeof retained === 'boolean' ? retained : undefined
}

export function laneAddonsRelayData(
  payload: LaneAddonFixturePayload | Record<string, unknown>,
  opts?: { readonly url?: string; readonly init?: RequestInit },
): { readonly data: unknown } {
  const fixture = payload as LaneAddonFixturePayload
  const configuration = fixture.configuration
    ? {
        directory: fixture.configuration.directory,
        complete: fixture.configuration.complete,
        issues: fixture.configuration.issues.map((issue) => ({
          sourcePath: issue.source_path,
          declarationId: issue.id,
          message: issue.message,
        })),
        declarations: fixture.configuration.declarations.map((d) => {
          const kind = typeof d.application.kind === 'string' ? d.application.kind : 'unknown'
          const appInstanceId =
            typeof d.application.instance_id === 'string' ? d.application.instance_id : null
          const appMessages = Array.isArray(d.application.messages)
            ? d.application.messages.map(String)
            : []
          return {
            declarationId: d.id,
            sourcePath: d.source_path,
            enabled: d.enabled,
            title: d.title ?? null,
            runId: d.run_id ?? null,
            sourceRevision: d.source_revision ?? null,
            desiredRevision: d.desired_revision ?? null,
            appliedRevision: d.applied_revision ?? null,
            instanceId: d.instance_id ?? null,
            uiCategory: d.ui_category ? d.ui_category.toUpperCase() : null,
            application: {
              kind: kind.toUpperCase(),
              instanceId: appInstanceId,
              messages: appMessages,
            },
            webhookOutputs: d.webhook_outputs ? [...d.webhook_outputs] : [],
            webhookActions: d.webhook_actions ? [...d.webhook_actions] : [],
            packageJson: d.package === undefined ? null : JSON.stringify(d.package),
            visibilityJson: d.visibility === undefined ? null : JSON.stringify(d.visibility),
            bindingJson: d.binding === undefined ? null : JSON.stringify(d.binding),
          }
        }),
      }
    : null

  const rawInstances = Array.isArray(fixture.instances) ? fixture.instances : []
  const includeRetained = opts?.url === undefined
    ? undefined
    : laneAddonsIncludeRetainedFromRequest(opts.url, opts.init)
  const instances = includeRetained === false
    ? rawInstances.filter(
        (item) => item !== null && typeof item === 'object'
          && (item as Record<string, unknown>).runtime_presence === 'live',
      )
    : rawInstances
  const rows = Array.isArray(fixture.rows) ? fixture.rows : []
  const coverage = Array.isArray(fixture.coverage) ? fixture.coverage : []

  return {
    data: {
      laneAddons: {
        __typename: 'LaneAddonsSnapshot',
        configuration,
        instances: instances.map((item) => ({
          rawJson: JSON.stringify(item),
        })),
        rows: rows.map((row) => ({
          rowId: typeof row.id === 'string' ? row.id : '',
          laneId: typeof row.lane_id === 'string' ? row.lane_id : '',
          kind: typeof row.kind === 'string' ? row.kind.toUpperCase() : 'VALUE',
          title: typeof row.title === 'string' ? row.title : '',
          observedAt: typeof row.observed_at === 'number' ? row.observed_at : 0,
          subjectId: typeof row.subject_id === 'string' ? row.subject_id : '',
          clock:
            row.clock && typeof row.clock === 'object'
              ? (row.clock as { domain: string; value: string })
              : null,
          actor: typeof row.actor === 'string' ? row.actor : null,
          fieldsJson: JSON.stringify(row.fields ?? {}),
          evidence: Array.isArray(row.evidence)
            ? row.evidence.map((ev: unknown) => ({
                uri: String((ev as Record<string, unknown>).uri ?? ''),
                sha256:
                  typeof (ev as Record<string, unknown>).sha256 === 'string'
                    ? String((ev as Record<string, unknown>).sha256)
                    : null,
              }))
            : [],
          relatedIds: Array.isArray(row.related_ids) ? row.related_ids.map(String) : [],
        })),
        coverage: coverage.map((c) => ({
          sourceId: typeof c.source_id === 'string' ? c.source_id : '',
          incarnation: typeof c.incarnation === 'string' ? c.incarnation : '',
          cursor: typeof c.cursor === 'string' ? c.cursor : null,
          complete: c.complete === true,
          detail: typeof c.detail === 'string' ? c.detail : null,
        })),
      },
    },
  }
}

export function laneAddonsRelayUnavailable(detail: string): { readonly data: unknown } {
  return {
    data: {
      laneAddons: {
        __typename: 'LaneAddonsUnavailable',
        detail,
      },
    },
  }
}

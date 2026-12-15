/**
 * Test fixture builders for `KeeperSandboxLogsReadQuery` (`Query.keeperSandboxLogs`).
 *
 * `keeperSandboxLogsFromLegacy` takes the payload the REST route used to send
 * (`reason_code`, `instance_id`, lowercase `state`) and builds the GraphQL answer,
 * so a test keeps the payload it always wrote.
 */

export const KEEPER_SANDBOX_LOGS_GQL_OP = 'KeeperSandboxLogsReadQuery'

export function isKeeperSandboxLogsGqlUrl(url: string): boolean {
  return url.includes('/graphql') && url.includes(`operationName=${KEEPER_SANDBOX_LOGS_GQL_OP}`)
}

/** The variables a read sent, or `null` when the URL carries none. */
export function keeperSandboxLogsVariables(url: string): Record<string, unknown> | null {
  const raw = new URL(url, 'http://localhost').searchParams.get('variables')
  return raw === null ? null : (JSON.parse(raw) as Record<string, unknown>)
}

export interface SandboxLogInstanceFixture {
  readonly instanceId?: string
  readonly instanceName?: string
  readonly running?: boolean | null
  readonly stdout?: string
  readonly stderr?: string
  readonly error?: string | null
}

export interface SandboxLogsSnapshotFixture {
  readonly keeper?: string
  readonly backend?: string | null
  /** The enum name as the server sends it, for example `AVAILABLE`. */
  readonly state?: string
  readonly reason?: string | null
  readonly reasonCode?: string | null
  readonly instances?: readonly SandboxLogInstanceFixture[]
}

export function keeperSandboxLogsSnapshot(snapshot: SandboxLogsSnapshotFixture = {}): { keeperSandboxLogs: Record<string, unknown> } {
  return {
    keeperSandboxLogs: {
      __typename: 'KeeperSandboxLogsSnapshot',
      keeper: snapshot.keeper ?? 'vm-k',
      backend: snapshot.backend === undefined ? 'docker' : snapshot.backend,
      state: snapshot.state ?? 'AVAILABLE',
      reason: snapshot.reason ?? null,
      reasonCode: snapshot.reasonCode ?? null,
      kataHostEnvironmentAlignment: null,
      tail: 200,
      instances: (snapshot.instances ?? []).map((instance, index) => ({
        instanceId: instance.instanceId ?? `cid-${index + 1}`,
        instanceName: instance.instanceName ?? `masc-instance-${index + 1}`,
        running: instance.running === undefined ? true : instance.running,
        stdout: instance.stdout ?? '',
        stderr: instance.stderr ?? '',
        error: instance.error ?? null,
      })),
    },
  }
}

export type SandboxLogsFailureName =
  | 'KeeperSandboxLogsNotFound'
  | 'KeeperSandboxLogsMetaReadFailed'
  | 'KeeperSandboxLogsBackendFailed'

export function keeperSandboxLogsFailure(
  typename: SandboxLogsFailureName,
  message: string,
  keeper = 'vm-k',
): { keeperSandboxLogs: Record<string, unknown> } {
  return { keeperSandboxLogs: { __typename: typename, keeper, message } }
}

/** The answer envelope for a payload written in the REST route's shape. */
export function keeperSandboxLogsFromLegacy(legacy: Record<string, unknown>): { data: ReturnType<typeof keeperSandboxLogsSnapshot> } {
  const text = (value: unknown): string | null | undefined =>
    typeof value === 'string' ? value : value === null ? null : undefined
  const instances = Array.isArray(legacy.instances) ? legacy.instances : []
  return {
    data: keeperSandboxLogsSnapshot({
      keeper: text(legacy.keeper) ?? undefined,
      backend: text(legacy.backend),
      state: typeof legacy.state === 'string' ? legacy.state.toUpperCase() : undefined,
      reason: text(legacy.reason),
      reasonCode: text(legacy.reason_code),
      instances: instances.map((raw: Record<string, unknown>) => ({
        instanceId: text(raw.instance_id) ?? undefined,
        instanceName: text(raw.instance_name) ?? undefined,
        running: typeof raw.running === 'boolean' ? raw.running : raw.running === null ? null : undefined,
        stdout: text(raw.stdout) ?? undefined,
        stderr: text(raw.stderr) ?? undefined,
        error: text(raw.error),
      })),
    }),
  }
}

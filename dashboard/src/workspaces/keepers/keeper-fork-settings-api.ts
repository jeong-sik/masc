import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { apiGet, apiMutate, type ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { Schema } from '../../lib/wire-schema'

// One Keeper's entry in keeper-forks.toml
// (lib/server/server_dashboard_http_keeper_fork_settings.ml).
const Targets = Schema.Record({ key: Schema.String, value: Schema.Array(Schema.String) })
const Settings = Schema.Struct({ slots: Schema.NonNegativeInt, slack: Targets, discord: Targets, panels: Targets })
const Room = Schema.Struct({
  workspace: Schema.String, workspace_name: Schema.NullOr(Schema.String),
  channel: Schema.String, channel_name: Schema.NullOr(Schema.String),
})
const Rooms = Schema.Union(
  Schema.Struct({
    state: Schema.Literal('read'), slack: Schema.Array(Room), discord: Schema.Array(Room),
    unreadable: Schema.NonNegativeInt,
  }),
  Schema.Struct({ state: Schema.Literal('unavailable'), detail: Schema.String }),
)
const Sha256 = Schema.String.pipe(Schema.pattern(/^[0-9a-f]{64}$/))
const Identity = Schema.Literal('absent', 'bound', 'unbound', 'unreadable')
// The save sends this back, so a read in one workspace never writes another's file.
const Workspace = Schema.Struct({ base_path: Schema.String, masc_root: Schema.String })
const Entry = {
  schema: Schema.Literal('masc.keeper-fork-settings.v1'), keeper: Schema.String, workspace: Workspace,
  sha256: Sha256, identity: Identity, settings: Schema.NullOr(Settings),
}
const Read = Schema.Struct({ ...Entry, rooms: Rooms })
const Saved = Schema.Struct({ ...Entry, changed: Schema.Boolean, snapshot: Schema.NullOr(Schema.String) })
const Refused = Schema.Struct({
  error: Schema.Literal(
    'fork_settings_stale', 'fork_settings_unreadable', 'invalid_fork_settings',
    'fork_keeper_identity_unavailable', 'fork_settings_store_failed', 'fork_settings_read_failed',
    'workspace_precondition_failed'),
  detail: Schema.optional(Schema.String),
  sha256: Schema.optional(Sha256),
})

export type ForkSettings = Schema.Schema.Type<typeof Settings>
export type ForkRoom = Schema.Schema.Type<typeof Room>
export type ForkRooms = Schema.Schema.Type<typeof Rooms>
export type ForkSettingsView = Schema.Schema.Type<typeof Read>
export type ForkSettingsSaved = Schema.Schema.Type<typeof Saved>
export type ForkSettingsRefusal = Schema.Schema.Type<typeof Refused>

/** A file the engine cannot parse is a state to show, not a failed request. */
export type ForkSettingsRead =
  | { readonly kind: 'read'; readonly view: ForkSettingsView }
  | { readonly kind: 'unreadable'; readonly detail: string }

const strict = { onExcessProperty: 'error' } as const
const decodeRead = Schema.decodeUnknownSync(Read, strict)
const decodeSaved = Schema.decodeUnknownSync(Saved, strict)
const decodeRefused = Schema.decodeUnknownResult(Refused, strict)

function path(keeper: string) {
  return `/api/v1/keepers/${encodeURIComponent(keeper)}/forks/settings`
}

function checked<T extends { readonly keeper: string }>(keeper: string, view: T): T {
  if (view.keeper !== keeper) throw new Error('요청한 Keeper와 설정의 Keeper가 다릅니다.')
  return view
}

/** The server's refusal, when its body names one. */
export function forkSettingsRefusal(error: ApiError): ForkSettingsRefusal | null {
  const decoded = decodeRefused(error.body)
  return decoded.ok ? decoded.value : null
}

export async function readKeeperForkSettings(keeper: string, signal: AbortSignal): Promise<Result<ForkSettingsRead, ApiError>> {
  const result = await apiGet(path(keeper), {
    signal, cache: 'no-store', timeoutMs: DEFAULT_GET_TIMEOUT_MS,
    decode: raw => checked(keeper, decodeRead(raw)),
  })
  if (result.ok) return ok({ kind: 'read', view: result.value })
  const refusal = forkSettingsRefusal(result.error)
  return refusal?.error === 'fork_settings_unreadable'
    ? ok({ kind: 'unreadable', detail: refusal.detail ?? result.error.message })
    : err(result.error)
}

export function saveKeeperForkSettings(read: ForkSettingsView, settings: ForkSettings | null) {
  const body = { expected_workspace: read.workspace, expected_sha256: read.sha256, settings }
  return apiMutate('POST', path(read.keeper), body, {
    cache: 'no-store',
    decode: raw => checked(read.keeper, decodeSaved(raw)),
  })
}

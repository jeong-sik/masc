// Bind and unbind of a gate connector: what the form holds and the request
// bodies. Discord binds a channel or a whole server and each row has a stance;
// every other connector with binding rows binds one channel id. Slack keeps no
// rows: each Keeper answers through its own app.

import { isRecord } from '../../lib/type-guards'
import { isDiscordSnowflake } from '../../lib/discord-wire'
import type { GateConnectorBinding, GateConnectorRow, GateConnectorTarget } from '../../api/schemas/gate-connectors'

// Discord's kinds.
export type TargetKind = GateConnectorTarget['target_kind']

// Which body the connector reads: Discord names a kind and a stance, every
// other connector a channel id only.
export type BindShape = 'channel_only' | 'discord'

export type Unmentioned = GateConnectorTarget['unmentioned']

// '' inherits the connector's trigger policy. `user_only` is sent as
// `user_only:<id>`, so the form asks for the id beside it.
export type TriggerChoice = '' | 'mention_only' | 'mention_or_thread' | 'all' | 'user_only'

export interface BindForm {
  readonly connectorId: string
  // Only Discord's form has a kind and a stance.
  readonly shape: BindShape
  readonly targetKind: TargetKind
  readonly targetId: string
  readonly keeperName: string
  readonly trigger: TriggerChoice
  // The Discord user id of `user_only`; unread under any other choice.
  readonly triggerUserId: string
  readonly unmentioned: Unmentioned
}

export function canSubmitBind(form: BindForm): boolean {
  if (form.keeperName.trim() === '') return false
  const id = form.targetId.trim()
  if (form.shape === 'channel_only') return id !== ''
  return isDiscordSnowflake(id)
    && (form.trigger !== 'user_only' || isDiscordSnowflake(form.triggerUserId.trim()))
}

// The trigger as the server reads it, or null when the row inherits the
// connector's policy.
function triggerWire(form: BindForm): string | null {
  switch (form.trigger) {
    case '':
      return null
    case 'user_only':
      return `user_only:${form.triggerUserId.trim()}`
    case 'mention_only':
    case 'mention_or_thread':
    case 'all':
      return form.trigger
  }
}

// Discord's body names the kind and the row's stance.
function discordBindBody(form: BindForm, id: string, keeper_name: string): Record<string, string> {
  const body: Record<string, string> = {
    target_kind: form.targetKind,
    target_id: id,
    keeper_name,
    unmentioned: form.unmentioned,
  }
  const trigger = triggerWire(form)
  if (trigger !== null) body.trigger = trigger
  return body
}

// A channel without a stance takes the channel body every connector reads.
export function bindRequestBody(form: BindForm): Record<string, string> {
  const keeper_name = form.keeperName.trim()
  const id = form.targetId.trim()
  switch (form.shape) {
    case 'channel_only':
      return { channel_id: id, keeper_name }
    case 'discord':
      return discordBindBody(form, id, keeper_name)
  }
}

// The keeper shown on the row goes along, so the server refuses (409) when the
// row has been bound to someone else since the list was read.
export function unbindRequestBody(row: GateConnectorBinding | GateConnectorTarget): Record<string, string> {
  if ('target_kind' in row) return { target_kind: row.target_kind, target_id: row.target_id, keeper_name: row.keeper_name }
  return { channel_id: row.channel_id, keeper_name: row.keeper_name }
}

export type BindingBody = Readonly<Record<string, string>>
export type BindingAction = 'bind' | 'unbind'
export type BindingObservation = 'as-written' | 'different' | 'unavailable'

const hasText = (value: unknown): value is string => typeof value === 'string' && value.trim() !== ''

function latest(raw: Record<string, unknown>, connector: string, action: BindingAction, sent: BindingBody): BindingObservation {
  if (raw.channel !== connector || raw.binding_source !== 'persisted'
    || raw.binding_store_read_ok !== true || raw.binding_store_error !== '') return 'unavailable'
  const rows = connector === 'discord' ? raw.configured_targets : raw.configured_bindings
  return compareBindingRows(rows, connector, action, sent)
}

export function bindingListObservation(
  row: GateConnectorRow | undefined, connector: string, action: BindingAction, sent: BindingBody,
): BindingObservation {
  if (row?.bindings?.kind !== 'read') return 'unavailable'
  return compareBindingRows(
    connector === 'discord' ? row.targets : row.bindings.rows, connector, action, sent,
  )
}

function compareBindingRows(
  rows: unknown, connector: string, action: BindingAction, sent: BindingBody,
): BindingObservation {
  if (!Array.isArray(rows)) return 'unavailable'
  const discord = connector === 'discord'
  let current: Record<string, unknown> | undefined
  for (const row of rows) {
    if (!isRecord(row) || !hasText(row.keeper_name)) return 'unavailable'
    if (discord) {
      if ((row.target_kind !== 'channel' && row.target_kind !== 'server') || !hasText(row.target_id)
        || (row.trigger !== null && !hasText(row.trigger))
        || (row.unmentioned !== 'passive' && row.unmentioned !== 'wake' && row.unmentioned !== 'ignore')) {
        return 'unavailable'
      }
      if (row.target_kind !== sent.target_kind || row.target_id !== sent.target_id) continue
    } else {
      if (!hasText(row.channel_id)) return 'unavailable'
      if (row.channel_id !== sent.channel_id) continue
    }
    if (current) return 'unavailable'
    current = row
  }
  if (action === 'unbind') return current ? 'different' : 'as-written'
  if (!current || current.keeper_name !== sent.keeper_name) return 'different'
  if (discord && (current.trigger !== (sent.trigger ?? null) || current.unmentioned !== sent.unmentioned)) {
    return 'different'
  }
  return 'as-written'
}

/** A connector always returns transport health in the top-level error field.
 * Only the committed change names the write. Its later read can differ. */
export function bindingObservation(
  raw: unknown, connector: string, action: BindingAction, sent: BindingBody,
): BindingObservation | null {
  if (!isRecord(raw) || !isRecord(raw.binding_change) || 'error_code' in raw
    || ('ok' in raw && raw.ok !== true) || ('success' in raw && raw.success !== true)) return null
  const saved = raw.binding_change
  const id = sent.target_id ?? sent.channel_id
  if (saved.state !== 'committed' || saved.connector !== connector || saved.action !== action
    || !hasText(id) || saved.target_id !== id || saved.target_kind !== (sent.target_kind ?? 'channel')
    || !hasText(sent.keeper_name) || saved.keeper_name !== sent.keeper_name) return null
  if (connector === 'discord' && action === 'bind') {
    if (saved.trigger !== (sent.trigger ?? null) || saved.unmentioned !== sent.unmentioned) return null
  } else if ('trigger' in saved || 'unmentioned' in saved) return null
  return latest(raw, connector, action, sent)
}

// Keep otherwise invisible differences visible when choosing a row to remove.
// Only the label is escaped. The request always carries the stored target_id.
export function discordBindingIdLabel(id: string): string {
  if (isDiscordSnowflake(id)) return id
  return JSON.stringify(id).replace(/\s/g, ch => `\\u${ch.charCodeAt(0).toString(16).padStart(4, '0')}`)
}

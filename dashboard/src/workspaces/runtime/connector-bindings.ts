// Bind and unbind of a gate connector: what the form holds and the request
// bodies. Discord binds a channel or a whole server and each row has a stance;
// every other connector with binding rows binds one channel id. Slack keeps no
// rows: each Keeper answers through its own app.

import { isDiscordSnowflake } from '../../lib/discord-wire'
import type { GateConnectorBinding, GateConnectorTarget } from '../../api/schemas/gate-connectors'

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

// Keep otherwise invisible differences visible when choosing a row to remove.
// Only the label is escaped. The request always carries the stored target_id.
export function discordBindingIdLabel(id: string): string {
  if (isDiscordSnowflake(id)) return id
  return JSON.stringify(id).replace(/\s/g, ch => `\\u${ch.charCodeAt(0).toString(16).padStart(4, '0')}`)
}

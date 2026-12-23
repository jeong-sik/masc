// Bind and unbind of a gate connector: what the form holds, the request bodies,
// and the rows with their stance. Discord binds a channel or a whole server and
// each row has a stance; every other connector with binding rows binds one
// channel id. Slack keeps no rows: each Keeper answers through its own app.

import { html } from '../../lib/html'
import { isDiscordSnowflake } from '../../lib/discord-wire'
import { useCallback, useEffect, useRef, useState, type SyntheticEvent } from 'react'
import { fetchGateConnectorNamesPageGql } from '../../api/gate-connectors-read'
import type { GateConnectorNameMapping } from '../../api/schemas/gate-connector-names'
import type {
  GateConnectorBinding,
  GateConnectorBindings,
  GateConnectorRow,
  GateConnectorTarget,
} from '../../api/schemas/gate-connectors'
import { authSession, canAccessAdmin, isEpochCurrent } from '../../core/auth'

// Discord's kinds.
export type TargetKind = GateConnectorTarget['target_kind']

// Which body the connector reads: Discord names a kind and a stance, every
// other connector a channel id only.
export type BindShape = 'channel_only' | 'discord'

export const BIND_BUTTON_LABEL: Readonly<Record<BindShape, string>> = {
  channel_only: '+ 채널 바인딩',
  discord: '+ 채널·서버 바인딩',
}

const KIND_CHOICES: Readonly<Record<BindShape, readonly { readonly value: TargetKind; readonly label: string }[]>> = {
  channel_only: [],
  discord: [{ value: 'channel', label: '채널' }, { value: 'server', label: '서버 전체' }],
}
export type Unmentioned = GateConnectorTarget['unmentioned']

// '' inherits the connector's trigger policy. `user_only` is sent as
// `user_only:<id>`, so the form asks for the id beside it.
export type TriggerChoice = '' | 'mention_only' | 'mention_or_thread' | 'all' | 'user_only'

export const TRIGGER_CHOICES: readonly { readonly value: TriggerChoice; readonly label: string }[] = [
  { value: '', label: '커넥터 설정을 따름' },
  { value: 'mention_only', label: 'mention_only' },
  { value: 'mention_or_thread', label: 'mention_or_thread' },
  { value: 'all', label: 'all' },
  { value: 'user_only', label: 'user_only (한 사람만)' },
]

function triggerChoiceOf(value: string): TriggerChoice | null {
  return TRIGGER_CHOICES.find((choice) => choice.value === value)?.value ?? null
}

// Per value: what the form offers and what a bound row says it does with a
// message that does not mention the Keeper.
export const UNMENTIONED_TEXT: Readonly<Record<Unmentioned, { readonly choice: string; readonly row: string }>> = {
  passive: { choice: '기록만 (부를 때 읽음)', row: '멘션 없는 글은 기록만' },
  wake: { choice: 'Keeper에게 알림', row: '멘션 없는 글도 Keeper에게 알림' },
  ignore: { choice: '버림', row: '멘션 없는 글은 버림' },
}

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

export function bindShapeOf(row: Pick<GateConnectorRow, 'targets'>): BindShape {
  return row.targets !== null ? 'discord' : 'channel_only'
}

export function emptyBindForm(row: Pick<GateConnectorRow, 'connector_id' | 'targets'>): BindForm {
  return {
    connectorId: row.connector_id,
    shape: bindShapeOf(row),
    targetKind: 'channel',
    targetId: '',
    keeperName: '',
    trigger: '',
    triggerUserId: '',
    // The server's default for a new binding.
    unmentioned: 'passive',
  }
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

export function targetLabel(kind: TargetKind, id: string): string {
  switch (kind) {
    case 'channel':
      return `채널 ${id}`
    case 'server':
      return `서버 ${id}`
  }
}

function targetIdPlaceholder(kind: TargetKind): string {
  switch (kind) {
    case 'channel':
      return 'channel_id'
    case 'server':
      return 'server(guild) id'
  }
}

function targetWord(kind: TargetKind): string {
  switch (kind) {
    case 'channel':
      return '채널'
    case 'server':
      return '서버'
  }
}

export function stanceLabel(row: Pick<GateConnectorTarget, 'trigger' | 'unmentioned'>): string {
  const trigger = row.trigger ?? '커넥터 설정'
  return `트리거 ${trigger} · ${UNMENTIONED_TEXT[row.unmentioned].row}`
}

const INPUT_STYLE = {
  padding: 'var(--sp-1) var(--sp-2)',
  background: 'var(--input-bg)',
  border: '1px solid var(--input-border)',
  borderRadius: 'var(--radius-sm)',
}

interface TargetNames {
  readonly mappings: readonly GateConnectorNameMapping[]
  readonly next: string | null
}

type TargetNamesRead =
  | { readonly kind: 'loading'; readonly page: TargetNames | null }
  | { readonly kind: 'failed'; readonly page: TargetNames | null; readonly error: string }
  | { readonly kind: 'ready'; readonly page: TargetNames }

function ConnectorTargetPicker({ connectorId, targetKind, targetId, epoch, label, onSelect }: {
  readonly connectorId: string
  readonly targetKind: TargetKind
  readonly targetId: string
  readonly epoch: number
  readonly label: string
  readonly onSelect: (id: string) => void
}) {
  const [choices, setChoices] = useState<TargetNamesRead>({ kind: 'loading', page: null })
  const request = useRef<AbortController | null>(null)
  const read = useCallback(async (previous: TargetNames | null) => {
    if (request.current || !isEpochCurrent(epoch) || !canAccessAdmin(authSession.peek())) return
    const controller = new AbortController()
    request.current = controller
    setChoices({ kind: 'loading', page: previous })
    const after = previous?.next ?? null
    const result = await fetchGateConnectorNamesPageGql(
      {
        connectorId,
        scope: targetKind,
        afterId: after,
        previousMappings: previous?.mappings,
      },
      { signal: controller.signal },
    )
    if (request.current !== controller || controller.signal.aborted) return
    request.current = null
    if (!isEpochCurrent(epoch) || !canAccessAdmin(authSession.peek())) return
    setChoices(result.ok
      ? { kind: 'ready', page: result.value }
      : { kind: 'failed', page: previous, error: result.error.message })
  }, [connectorId, targetKind, epoch])

  useEffect(() => {
    void read(null)
    return () => {
      request.current?.abort()
      request.current = null
    }
  }, [read])

  const mappings = choices.page?.mappings ?? []
  return html`
    ${mappings.length > 0 && html`
      <select className="ap-select" aria-label=${`${label} 선택`} value=${mappings.some((target) => target.id === targetId.trim()) ? targetId.trim() : ''}
        onChange=${(event: SyntheticEvent) => {
          const id = (event.currentTarget as HTMLSelectElement).value
          if (id !== '') onSelect(id)
        }}>
        <option value="">${label} 고르기…</option>
        ${mappings.map((target) => html`<option key=${target.id} value=${target.id}>${target.name} (${target.id})</option>`)}
      </select>
    `}
    ${choices.kind === 'loading' && html`<span role="status" className="ap-muted">${label} 목록을 읽는 중입니다.</span>`}
    ${choices.kind === 'ready' && choices.page.next !== null && html`
      <button type="button" className="btn-ghost" onClick=${() => void read(choices.page)}>${label} 더 불러오기</button>
    `}
    ${choices.kind === 'ready' && mappings.length === 0 && html`
      <span className="ap-muted">기록된 ${label} 이름이 없습니다. ID를 직접 입력하세요.</span>
    `}
    ${choices.kind === 'failed' && html`
      <span role="alert" className="ap-error">${label} 목록을 읽지 못했습니다. ${choices.error}</span>
      <button type="button" className="btn-ghost" onClick=${() => void read(choices.page)}>${label} 다시 불러오기</button>
    `}
  `
}

export function ConnectorBindForm(
  { form, epoch, submitting, onChange, onSubmit, onCancel }: {
    readonly form: BindForm
    readonly epoch: number
    readonly submitting: boolean
    readonly onChange: (next: BindForm) => void
    readonly onSubmit: (ev: SyntheticEvent) => void
    readonly onCancel: () => void
  },
) {
  const label = targetWord(form.targetKind)
  const kinds = KIND_CHOICES[form.shape]
  const text = (value: string, placeholder: string, label: string, set: (value: string) => BindForm) => html`
    <input
      type="text"
      aria-label=${label}
      placeholder=${placeholder}
      value=${value}
      onInput=${(e: SyntheticEvent) => onChange(set((e.target as HTMLInputElement).value))}
      style=${INPUT_STYLE}
      required
    />
  `
  return html`
    <form className="wka-card" onSubmit=${onSubmit} data-testid="connector-bind-form" style=${{ display: 'flex', gap: 'var(--sp-2)', flexWrap: 'wrap', alignItems: 'flex-end' }}>
      <strong style=${{ fontSize: 'var(--fs-12)' }}>${form.connectorId} 바인딩:</strong>
      ${kinds.length > 0 && html`
        <select
          className="ap-select"
          aria-label="바인딩 대상 종류"
          value=${form.targetKind}
          onChange=${(e: SyntheticEvent) => {
            const value = (e.currentTarget as HTMLSelectElement).value
            const choice = kinds.find((kind) => kind.value === value)
            if (choice === undefined || choice.value === form.targetKind) return
            onChange({ ...form, targetKind: choice.value, targetId: '' })
          }}
        >
          ${kinds.map((kind) => html`<option key=${kind.value} value=${kind.value}>${kind.label}</option>`)}
        </select>
      `}
      ${form.shape === 'discord' && html`
        <${ConnectorTargetPicker} key=${JSON.stringify([epoch, form.connectorId, form.targetKind])}
          connectorId=${form.connectorId} targetKind=${form.targetKind} targetId=${form.targetId} epoch=${epoch}
          label=${label} onSelect=${(targetId: string) => onChange({ ...form, targetId })} />
      `}
      ${text(form.targetId, targetIdPlaceholder(form.targetKind), `${label} ID`, (targetId) => ({ ...form, targetId }))}
      ${text(form.keeperName, 'keeper_name', '연결할 Keeper', (keeperName) => ({ ...form, keeperName }))}
      ${form.shape === 'discord' && html`
        <select
          className="ap-select"
          aria-label="트리거"
          value=${form.trigger}
          onChange=${(e: SyntheticEvent) => {
            const trigger = triggerChoiceOf((e.target as HTMLSelectElement).value)
            if (trigger !== null) onChange({ ...form, trigger })
          }}
        >
          ${TRIGGER_CHOICES.map((choice) => html`<option key=${choice.value} value=${choice.value}>${choice.label}</option>`)}
        </select>
        ${form.trigger === 'user_only' && text(form.triggerUserId, 'Discord user id', 'Discord 사용자 ID', (triggerUserId) => ({ ...form, triggerUserId }))}
        <select
          className="ap-select"
          aria-label="멘션 없는 글"
          value=${form.unmentioned}
          onChange=${(e: SyntheticEvent) => onChange({ ...form, unmentioned: (e.target as HTMLSelectElement).value as Unmentioned })}
        >
          ${(Object.keys(UNMENTIONED_TEXT) as Unmentioned[]).map((value) => html`<option key=${value} value=${value}>${UNMENTIONED_TEXT[value].choice}</option>`)}
        </select>
      `}
      <button type="submit" className="btn-primary" disabled=${submitting || !canSubmitBind(form)}>
        ${submitting ? '바인딩 중…' : '바인딩'}
      </button>
      <button type="button" className="btn-ghost" onClick=${onCancel}>취소</button>
    </form>
  `
}

// The rows of one connector that keeps them: Discord's channel and server
// rows with their stance, or every other connector's channel list.
export function ConnectorBindingRows(
  { bindings, targets, canUnbind, onUnbind }: {
    readonly bindings: GateConnectorBindings
    readonly targets: readonly GateConnectorTarget[] | null
    readonly canUnbind: boolean
    readonly onUnbind: (label: string, body: Record<string, string>) => void
  },
) {
  if (bindings.kind === 'unreadable') {
    return html`<span className="ap-error" role="alert" style=${{ fontSize: 'var(--fs-12)' }}>바인딩 저장소를 읽지 못함: ${bindings.error}</span>`
  }
  const rows: readonly {
    readonly key: string
    readonly label: string
    readonly keeper: string
    readonly stance: string | null
    readonly source: GateConnectorBinding | GateConnectorTarget
  }[] = targets !== null
    ? targets.map((t) => ({
        key: `${t.target_kind}:${t.target_id}`,
        label: targetLabel(t.target_kind, discordBindingIdLabel(t.target_id)),
        keeper: t.keeper_name,
        stance: stanceLabel(t),
        source: t,
      }))
    : bindings.rows.map((b) => ({
        key: `${b.channel_id}:${b.keeper_name}`,
        label: targetLabel('channel', b.channel_id),
        keeper: b.keeper_name,
        stance: null,
        source: b,
      }))
  if (rows.length === 0) return html`<span className="dtable-absent" style=${{ fontSize: 'var(--fs-12)' }}>바인딩 없음</span>`
  return html`${rows.map((r) => html`
    <div key=${r.key} style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-0)', fontSize: 'var(--fs-12)' }}>
      <div style=${{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
        <span className="mono">${r.label} → ${r.keeper}</span>
        ${canUnbind && html`
          <button type="button" className="btn-ghost" style=${{ padding: 'var(--sp-0) var(--sp-1)', fontSize: 'var(--fs-11)' }} onClick=${() => onUnbind(r.label, unbindRequestBody(r.source))}>
            Unbind
          </button>
        `}
      </div>
      ${r.stance && html`<span style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-muted)' }}>${r.stance}</span>`}
    </div>
  `)}`
}

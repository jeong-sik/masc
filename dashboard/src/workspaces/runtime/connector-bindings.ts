// Bind and unbind of a gate connector: what the form holds, the request bodies,
// and the rows with their stance. Discord binds a channel or a whole server and
// each row has a stance; every other connector binds one channel id.

import { html } from 'htm/preact'
import type { GateConnectorNameMapping, GateConnectorNames } from '../../api/schemas/gate-connector-names'
import type { GateConnectorBinding, GateConnectorRow, GateConnectorTarget } from '../../api/schemas/gate-connectors'
import type { Observed } from '../../core/resource-cache'

export type TargetKind = GateConnectorTarget['target_kind']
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
  // Only Discord sends targets, so only its form has a kind and a stance.
  readonly withTargets: boolean
  readonly targetKind: TargetKind
  readonly targetId: string
  readonly keeperName: string
  readonly trigger: TriggerChoice
  // The Discord user id of `user_only`; unread under any other choice.
  readonly triggerUserId: string
  readonly unmentioned: Unmentioned
}

export function emptyBindForm(row: Pick<GateConnectorRow, 'connector_id' | 'targets'>): BindForm {
  return {
    connectorId: row.connector_id,
    withTargets: row.targets !== null,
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
  if (form.trigger === 'user_only' && form.triggerUserId.trim() === '') return false
  return form.targetId.trim() !== '' && form.keeperName.trim() !== ''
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

// A connector without targets takes the channel body it always took.
export function bindRequestBody(form: BindForm): Record<string, string> {
  const keeper_name = form.keeperName.trim()
  const id = form.targetId.trim()
  if (!form.withTargets) return { channel_id: id, keeper_name }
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

// What the server picker offers. `truncated` is the route saying that its page
// did not reach the end of the list.
export type TargetChoices =
  | { readonly kind: 'loading' }
  | { readonly kind: 'read'; readonly mappings: readonly GateConnectorNameMapping[]; readonly truncated: boolean }
  | { readonly kind: 'unreadable'; readonly error: string }

// The largest page the route gives (`min 500` in handle_gate_connector_names).
const TARGET_LIST_LIMIT = 500

export function connectorTargetNamesPath(connectorId: string, targetKind: TargetKind): string {
  return `/api/v1/gate/connector/names?name=${encodeURIComponent(connectorId)}&scope=${targetKind}&limit=${TARGET_LIST_LIMIT}`
}

export function targetChoicesOf(observed: Observed<GateConnectorNames>): TargetChoices {
  switch (observed.kind) {
    case 'loading':
    case 'unreported':
      return { kind: 'loading' }
    case 'value':
      return { kind: 'read', mappings: observed.data.mappings, truncated: observed.data.has_more }
    case 'failed':
      return { kind: 'unreadable', error: observed.error.message }
    case 'absent':
      return { kind: 'unreadable', error: observed.reason ?? '대상 목록 응답이 없음' }
  }
}

// The keeper shown on the row goes along, so the server refuses (409) when the
// row has been bound to someone else since the list was read.
export function unbindRequestBody(row: GateConnectorBinding | GateConnectorTarget): Record<string, string> {
  return 'target_kind' in row
    ? { target_kind: row.target_kind, target_id: row.target_id, keeper_name: row.keeper_name }
    : { channel_id: row.channel_id, keeper_name: row.keeper_name }
}

export function targetLabel(kind: TargetKind, id: string): string {
  return kind === 'server' ? `서버 ${id}` : `채널 ${id}`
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

function TargetListNote({ choices, label }: { readonly choices: TargetChoices; readonly label: string }) {
  const style = { flexBasis: '100%', fontSize: 'var(--fs-11)' }
  switch (choices.kind) {
    case 'loading':
      return html`<span role="status" style=${{ ...style, color: 'var(--fg-muted)' }}>${label} 목록을 읽는 중입니다. ID를 직접 입력할 수 있습니다.</span>`
    case 'unreadable':
      return html`<span class="ap-error" role="alert" style=${style}>${label} 목록을 읽지 못했습니다. ${choices.error} ID를 직접 입력할 수 있습니다.</span>`
    case 'read':
      if (choices.mappings.length === 0) return html`<span style=${{ ...style, color: 'var(--fg-muted)' }}>기록된 ${label} 이름이 없습니다. ID를 직접 입력하세요.</span>`
      if (choices.truncated) return html`<span style=${{ ...style, color: 'var(--fg-muted)' }}>목록에 없으면 ID를 직접 입력하세요.</span>`
      return null
  }
}

export function ConnectorBindForm(
  { form, choices, submitting, onChange, onSubmit, onCancel }: {
    readonly form: BindForm
    readonly choices: TargetChoices | null
    readonly submitting: boolean
    readonly onChange: (next: BindForm) => void
    readonly onSubmit: (ev: Event) => void
    readonly onCancel: () => void
  },
) {
  const label = form.targetKind === 'server' ? '서버' : '채널'
  const text = (value: string, placeholder: string, label: string, set: (value: string) => BindForm) => html`
    <input
      type="text"
      aria-label=${label}
      placeholder=${placeholder}
      value=${value}
      onInput=${(e: Event) => onChange(set((e.target as HTMLInputElement).value))}
      style=${INPUT_STYLE}
      required
    />
  `
  return html`
    <form class="wka-card" onSubmit=${onSubmit} data-testid="connector-bind-form" style=${{ display: 'flex', gap: 'var(--sp-2)', flexWrap: 'wrap', alignItems: 'flex-end' }}>
      <strong style=${{ fontSize: 'var(--fs-12)' }}>${form.connectorId} 바인딩:</strong>
      ${form.withTargets && html`
        <select
          aria-label="바인딩 대상 종류"
          value=${form.targetKind}
          onChange=${(e: Event) => {
            const targetKind = (e.currentTarget as HTMLSelectElement).value
            if ((targetKind === 'channel' || targetKind === 'server') && targetKind !== form.targetKind) {
              onChange({ ...form, targetKind, targetId: '' })
            }
          }}
          style=${INPUT_STYLE}
        >
          <option value="channel">채널</option>
          <option value="server">서버 전체</option>
        </select>
      `}
      ${choices?.kind === 'read' && choices.mappings.length > 0 && html`
        <select
          aria-label=${`${label} 선택`}
          value=${choices.mappings.find((target) => target.id === form.targetId.trim())?.id ?? ''}
          onChange=${(e: Event) => {
            const id = (e.target as HTMLSelectElement).value
            if (id !== '') onChange({ ...form, targetId: id })
          }}
          style=${INPUT_STYLE}
        >
          <option value="">${label} 고르기…</option>
          ${choices.mappings.map((target) => html`<option key=${target.id} value=${target.id}>${target.name} (${target.id})</option>`)}
        </select>
      `}
      ${text(form.targetId, form.targetKind === 'server' ? 'server(guild) id' : 'channel_id', `${label} ID`, (targetId) => ({ ...form, targetId }))}
      ${text(form.keeperName, 'keeper_name', '연결할 Keeper', (keeperName) => ({ ...form, keeperName }))}
      ${form.withTargets && html`
        <select
          aria-label="트리거"
          value=${form.trigger}
          onChange=${(e: Event) => {
            const trigger = triggerChoiceOf((e.target as HTMLSelectElement).value)
            if (trigger !== null) onChange({ ...form, trigger })
          }}
          style=${INPUT_STYLE}
        >
          ${TRIGGER_CHOICES.map((choice) => html`<option key=${choice.value} value=${choice.value}>${choice.label}</option>`)}
        </select>
        ${form.trigger === 'user_only' && text(form.triggerUserId, 'Discord user id', 'Discord 사용자 ID', (triggerUserId) => ({ ...form, triggerUserId }))}
        <select
          aria-label="멘션 없는 글"
          value=${form.unmentioned}
          onChange=${(e: Event) => onChange({ ...form, unmentioned: (e.target as HTMLSelectElement).value as Unmentioned })}
          style=${INPUT_STYLE}
        >
          ${(Object.keys(UNMENTIONED_TEXT) as Unmentioned[]).map((value) => html`<option key=${value} value=${value}>${UNMENTIONED_TEXT[value].choice}</option>`)}
        </select>
      `}
      <button type="submit" class="btn-primary" disabled=${submitting || !canSubmitBind(form)}>
        ${submitting ? '바인딩 중…' : '바인딩'}
      </button>
      <button type="button" class="btn-ghost" onClick=${onCancel}>취소</button>
      ${choices && html`<${TargetListNote} choices=${choices} label=${label} />`}
    </form>
  `
}

// The rows of one connector: Discord's channel and server rows with their
// stance, or every other connector's channel list.
export function ConnectorBindingRows(
  { row, canUnbind, onUnbind }: {
    readonly row: GateConnectorRow
    readonly canUnbind: boolean
    readonly onUnbind: (label: string, body: Record<string, string>) => void
  },
) {
  if (row.bindings.kind === 'unreadable') {
    return html`<span class="ap-error" role="alert" style=${{ fontSize: 'var(--fs-12)' }}>바인딩 저장소를 읽지 못함: ${row.bindings.error}</span>`
  }
  const rows: readonly { readonly key: string; readonly label: string; readonly keeper: string; readonly stance: string | null; readonly source: GateConnectorBinding | GateConnectorTarget }[] =
    row.targets !== null
      ? row.targets.map((t) => ({
          key: `${t.target_kind}:${t.target_id}`,
          label: targetLabel(t.target_kind, t.target_id),
          keeper: t.keeper_name,
          stance: stanceLabel(t),
          source: t,
        }))
      : row.bindings.rows.map((b) => ({
          key: `${b.channel_id}:${b.keeper_name}`,
          label: targetLabel('channel', b.channel_id),
          keeper: b.keeper_name,
          stance: null,
          source: b,
        }))
  if (rows.length === 0) return html`<span class="dtable-absent" style=${{ fontSize: 'var(--fs-12)' }}>바인딩 없음</span>`
  return html`${rows.map((r) => html`
    <div key=${r.key} style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-0)', fontSize: 'var(--fs-12)' }}>
      <div style=${{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
        <span class="mono">${r.label} → ${r.keeper}</span>
        ${canUnbind && html`
          <button type="button" class="btn-ghost" style=${{ padding: 'var(--sp-0) var(--sp-1)', fontSize: 'var(--fs-11)' }} onClick=${() => onUnbind(r.label, unbindRequestBody(r.source))}>
            Unbind
          </button>
        `}
      </div>
      ${r.stance && html`<span style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-muted)' }}>${r.stance}</span>`}
    </div>
  `)}`
}

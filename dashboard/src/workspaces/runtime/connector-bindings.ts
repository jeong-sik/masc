// Bind and unbind of a gate connector: what the form holds, the request bodies,
// and the rows with their stance. Discord binds a channel or a whole server and
// each row has a stance; Slack binds a channel or every direct message of its
// workspace; every other connector binds one channel id.

import { html } from '../../lib/html'
import { useCallback, useEffect, useRef, useState, type SyntheticEvent } from 'react'
import { parseGateConnectorNamesResponse, type GateConnectorNameMapping } from '../../api/schemas/gate-connector-names'
import type {
  GateConnectorBinding,
  GateConnectorDirectMessagesRow,
  GateConnectorRow,
  GateConnectorTarget,
} from '../../api/schemas/gate-connectors'
import { authSession, canAccessAdmin, isEpochCurrent } from '../../core/auth'
import { apiGet } from '../../core/transport'

// Discord's kinds, and Slack's row for every direct message of one workspace.
export type TargetKind = GateConnectorTarget['target_kind'] | 'direct_messages'

// Which body the connector reads: Discord names a kind and a stance, Slack a
// kind, every other connector a channel id only.
export type BindShape = 'channel_only' | 'discord' | 'slack'

export const BIND_BUTTON_LABEL: Readonly<Record<BindShape, string>> = {
  channel_only: '+ 채널 바인딩',
  discord: '+ 채널·서버 바인딩',
  slack: '+ 채널·DM 바인딩',
}

const KIND_CHOICES: Readonly<Record<BindShape, readonly { readonly value: TargetKind; readonly label: string }[]>> = {
  channel_only: [],
  discord: [{ value: 'channel', label: '채널' }, { value: 'server', label: '서버 전체' }],
  slack: [{ value: 'channel', label: '채널' }, { value: 'direct_messages', label: 'DM 전체' }],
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
  // Discord and Slack forms have a kind; only Discord's has a stance.
  readonly shape: BindShape
  // Slack's workspace, offered as the id of a direct-messages row.
  readonly workspaceId: string | null
  readonly targetKind: TargetKind
  readonly targetId: string
  readonly keeperName: string
  readonly trigger: TriggerChoice
  // The Discord user id of `user_only`; unread under any other choice.
  readonly triggerUserId: string
  readonly unmentioned: Unmentioned
}

export function bindShapeOf(row: Pick<GateConnectorRow, 'targets' | 'directMessages'>): BindShape {
  if (row.targets !== null) return 'discord'
  if (row.directMessages !== null) return 'slack'
  return 'channel_only'
}

export function emptyBindForm(row: Pick<GateConnectorRow, 'connector_id' | 'targets' | 'directMessages'>): BindForm {
  return {
    connectorId: row.connector_id,
    shape: bindShapeOf(row),
    workspaceId: row.directMessages?.workspaceId ?? null,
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
    case 'slack':
      return form.targetKind === 'direct_messages'
        ? { target_kind: 'direct_messages', target_id: id, keeper_name }
        : { channel_id: id, keeper_name }
    case 'discord':
      return discordBindBody(form, id, keeper_name)
  }
}

// The keeper shown on the row goes along, so the server refuses (409) when the
// row has been bound to someone else since the list was read.
export function unbindRequestBody(
  row: GateConnectorBinding | GateConnectorTarget | GateConnectorDirectMessagesRow,
): Record<string, string> {
  if ('target_kind' in row) return { target_kind: row.target_kind, target_id: row.target_id, keeper_name: row.keeper_name }
  if ('team_id' in row) return { target_kind: 'direct_messages', target_id: row.team_id, keeper_name: row.keeper_name }
  return { channel_id: row.channel_id, keeper_name: row.keeper_name }
}

export function targetLabel(kind: TargetKind, id: string): string {
  switch (kind) {
    case 'channel':
      return `채널 ${id}`
    case 'server':
      return `서버 ${id}`
    case 'direct_messages':
      return `DM 전체 ${id}`
  }
}

function targetIdPlaceholder(kind: TargetKind): string {
  switch (kind) {
    case 'channel':
      return 'channel_id'
    case 'server':
      return 'server(guild) id'
    case 'direct_messages':
      return 'workspace(team) id'
  }
}

function targetWord(kind: TargetKind): string {
  switch (kind) {
    case 'channel':
      return '채널'
    case 'server':
      return '서버'
    case 'direct_messages':
      return '워크스페이스'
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
    const query = new URLSearchParams({ name: connectorId, scope: targetKind })
    if (after !== null) query.set('after_id', after)
    const result = await apiGet(`/api/v1/gate/connector/names?${query}`, {
      signal: controller.signal,
      cache: 'no-store',
      decode: (raw): TargetNames => {
        const page = parseGateConnectorNamesResponse(raw)
        if (page.connector_id !== connectorId || page.kind !== targetKind || page.after_id !== after) {
          throw new Error('서버가 요청한 범위의 대상 목록을 반환하지 않았습니다.')
        }
        // The directory orders Discord IDs lexically and uses an exclusive after_id.
        let lastId = after
        for (const { id } of page.mappings) {
          if (lastId !== null && id <= lastId) throw new Error('대상 목록의 ID 순서가 올바르지 않습니다.')
          lastId = id
        }
        const next = page.has_more ? page.next_after_id : null
        if (page.has_more && (next === null || next !== page.mappings.at(-1)?.id)) {
          throw new Error('대상 목록의 다음 페이지를 확인할 수 없습니다.')
        }
        return { mappings: [...(previous?.mappings ?? []), ...page.mappings], next }
      },
    })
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
            // A direct-messages row names the workspace the app last saw.
            const targetId = choice.value === 'direct_messages' ? form.workspaceId ?? '' : ''
            onChange({ ...form, targetKind: choice.value, targetId })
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

// The rows of one connector: Discord's channel and server rows with their
// stance, or every other connector's channel list followed by Slack's
// direct-messages rows. A direct-messages file that cannot be read is named
// under the channel rows, which it does not stop.
export function ConnectorBindingRows(
  { row, canUnbind, onUnbind }: {
    readonly row: GateConnectorRow
    readonly canUnbind: boolean
    readonly onUnbind: (label: string, body: Record<string, string>) => void
  },
) {
  if (row.bindings.kind === 'unreadable') {
    return html`<span className="ap-error" role="alert" style=${{ fontSize: 'var(--fs-12)' }}>바인딩 저장소를 읽지 못함: ${row.bindings.error}</span>`
  }
  const directMessages = row.directMessages?.rows ?? null
  const rows: readonly {
    readonly key: string
    readonly label: string
    readonly keeper: string
    readonly stance: string | null
    readonly source: GateConnectorBinding | GateConnectorTarget | GateConnectorDirectMessagesRow
  }[] = [
    ...(row.targets !== null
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
        }))),
    ...(directMessages?.kind === 'read'
      ? directMessages.rows.map((d) => ({
          key: `direct_messages:${d.team_id}`,
          label: targetLabel('direct_messages', d.team_id),
          keeper: d.keeper_name,
          stance: null,
          source: d,
        }))
      : []),
  ]
  const directMessagesError = directMessages?.kind === 'unreadable'
    ? html`<span className="ap-error" role="alert" style=${{ fontSize: 'var(--fs-12)' }}>DM 연결 파일을 읽지 못함: ${directMessages.error}</span>`
    : null
  if (rows.length === 0) return html`${directMessagesError}<span className="dtable-absent" style=${{ fontSize: 'var(--fs-12)' }}>바인딩 없음</span>`
  return html`${directMessagesError}${rows.map((r) => html`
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

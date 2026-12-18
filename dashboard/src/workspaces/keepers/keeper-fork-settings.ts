import { useCallback, useMemo, useState } from 'react'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { authSession, currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import type { ApiError } from '../../core/transport'
import { html } from '../../lib/html'
import { canAdminOperatorKeeper } from './keeper-access'
import {
  forkSettingsRefusal, readKeeperForkSettings, saveKeeperForkSettings,
  type ForkRoom, type ForkRooms, type ForkSettings, type ForkSettingsSaved, type ForkSettingsView,
} from './keeper-fork-settings-api'
import { KeeperReadNotice, useKeeperRead } from './keeper-read'
import type { KeeperOwnership } from './types'
import './keeper-fork-settings.css'

interface Props { keeper: string; ownership?: KeeperOwnership }

/** Operator-only, like the Fork card: the server enrolls operator Keepers only. */
export function KeeperForkSettings({ keeper, ownership }: Props) {
  if (!canAdminOperatorKeeper(ownership, authSession.value)) return null
  return html`<${Card} key=${JSON.stringify([sessionEpoch.value, keeper])} keeper=${keeper} />`
}

type Connector = 'slack' | 'discord' | 'panels'
const CONNECTORS: readonly Connector[] = ['slack', 'discord', 'panels']
type Pick = { readonly scope: string; readonly target: string }
interface Draft { readonly enabled: boolean; readonly slots: number; readonly picks: Readonly<Record<Connector, readonly Pick[]>> }

// The guide's first step: one run beside the Keeper's own turn.
const FIRST_SLOTS = 1

const words = {
  slack: { title: 'Slack 채널', scope: '워크스페이스 ID', target: '채널 ID' },
  discord: { title: 'Discord 채널·스레드', scope: '서버 ID', target: '채널 또는 스레드 ID' },
  panels: { title: '방송 패널', scope: '설치 ID', target: '출력 ID' },
} satisfies Record<Connector, { title: string; scope: string; target: string }>

const identityWords = {
  absent: ['꺼짐', 'warn'], bound: ['켜짐', 'ok'], unbound: ['Keeper ID 바뀜', 'warn'], unreadable: ['확인 불가', 'warn'],
} satisfies Record<ForkSettingsView['identity'], readonly [string, string]>

function picksOf(targets: ForkSettings['slack']): Pick[] {
  return Object.entries(targets).flatMap(([scope, list]) => list.map(target => ({ scope, target })))
}

function draftOf(settings: ForkSettings | null): Draft {
  return settings === null
    ? { enabled: false, slots: FIRST_SLOTS, picks: { slack: [], discord: [], panels: [] } }
    : { enabled: true, slots: settings.slots,
        picks: { slack: picksOf(settings.slack), discord: picksOf(settings.discord), panels: picksOf(settings.panels) } }
}

function grouped(picks: readonly Pick[]): Record<string, string[]> {
  const out: Record<string, string[]> = {}
  for (const { scope, target } of picks) (out[scope] ??= []).push(target)
  return out
}

function settingsOf(draft: Draft): ForkSettings | null {
  if (!draft.enabled) return null
  return { slots: draft.slots, slack: grouped(draft.picks.slack), discord: grouped(draft.picks.discord), panels: grouped(draft.picks.panels) }
}

const samePick = (a: Pick) => (b: Pick) => a.scope === b.scope && a.target === b.target

function refusalWords(error: ApiError): { readonly words: string; readonly stale: boolean } {
  const refusal = forkSettingsRefusal(error)
  const detail = refusal?.detail ?? error.message
  switch (refusal?.error) {
    case 'fork_settings_stale':
      return { words: '다른 곳에서 설정이 바뀌었습니다. 다시 읽은 뒤 저장하세요.', stale: true }
    case 'workspace_precondition_failed':
      return { words: '읽은 뒤 서버의 작업 공간이 바뀌었습니다. 다시 읽은 뒤 저장하세요.', stale: true }
    case 'fork_settings_unreadable':
      return { words: `keeper-forks.toml을 읽지 못해 저장하지 않았습니다: ${detail}`, stale: false }
    case 'invalid_fork_settings':
      return { words: `저장하지 않았습니다: ${detail}`, stale: false }
    case 'fork_keeper_identity_unavailable':
      return { words: '이 Keeper의 ID를 확인할 수 없어 저장하지 않았습니다. Keeper를 한 번 시작한 뒤 저장하세요.', stale: false }
    case 'fork_settings_store_failed':
    case 'fork_settings_read_failed':
      return { words: `파일을 쓰지 못했습니다: ${detail}. 잠시 뒤 다시 저장하세요.`, stale: false }
    case undefined:
      return { words: `저장하지 못했습니다: ${error.message}`, stale: false }
  }
}

function Card({ keeper }: { keeper: string }) {
  const read = useKeeperRead(useCallback((signal: AbortSignal) =>
    readKeeperForkSettings(keeper, signal), [keeper]), false, true, { retainOnError: false })
  const [notice, setNotice] = useState<string | null>(null)
  const data = read.data
  const view = data?.kind === 'read' ? data.view : null
  const saved = (rooms: ForkRooms) => ({ changed, snapshot, ...entry }: ForkSettingsSaved) => {
    read.accept({ kind: 'read', view: { ...entry, rooms } })
    setNotice(changed
      ? `저장했습니다.${snapshot === null ? '' : ` 이전 파일은 config/snapshots/${snapshot}.toml에 남았습니다.`}`
      : '바뀐 것이 없어 파일을 그대로 두었습니다.')
  }
  const tone = view ? identityWords[view.identity] : null
  return html`<section className="kp-card kfs-panel" aria-label="Fork 설정">
    <div className="kp-card-head">
      <div className="kfs-head">
        <h3>Fork 설정</h3>
        ${tone && html`<span className="kp-pill" data-tone=${tone[1]}>${tone[0]}</span>`}
      </div>
      <${RefreshButton} reading=${read.loading} targetLabel="Fork 설정" onRefresh=${() => { setNotice(null); return read.refresh() }} />
    </div>
    ${(!data || read.error !== null) && html`<${KeeperReadNotice} label="Fork 설정" read=${read} />`}
    ${data?.kind === 'unreadable' && html`<p className="kfs-alert" role="alert">
      keeper-forks.toml을 읽지 못해 모든 Keeper의 새 Fork가 멈췄습니다. 파일을 직접 고치세요.
      <code>${data.detail}</code></p>`}
    ${notice && html`<p className="kfs-note" role="status">${notice}</p>`}
    ${view && html`<${Form} key=${view.sha256} view=${view} saved=${saved(view.rooms)}
      reread=${() => { setNotice(null); return read.refresh() }} />`}
  </section>`
}

function Form({ view, saved, reread }: {
  view: ForkSettingsView; saved: (result: ForkSettingsSaved) => void; reread: () => Promise<unknown>
}) {
  const initial = useMemo(() => draftOf(view.settings), [view.settings])
  const [draft, setDraft] = useState(initial)
  const [refusal, setRefusal] = useState<{ readonly words: string; readonly stale: boolean } | null>(null)
  const [saving, setSaving] = useState(false)
  const next = settingsOf(draft)
  const dirty = JSON.stringify(next) !== JSON.stringify(settingsOf(initial))
  const toggle = (connector: Connector, pick: Pick) => setDraft(d => {
    const list = d.picks[connector]
    const picks = list.some(samePick(pick)) ? list.filter(p => !samePick(pick)(p)) : [...list, pick]
    return { ...d, picks: { ...d.picks, [connector]: picks } }
  })
  const save = async () => {
    const epoch = currentSessionEpoch()
    setSaving(true)
    setRefusal(null)
    const result = await saveKeeperForkSettings(view, next)
    if (!isEpochCurrent(epoch)) return
    setSaving(false)
    if (result.ok) saved(result.value)
    else if (result.error.kind !== 'aborted' && result.error.kind !== 'epoch_stale') setRefusal(refusalWords(result.error))
  }
  return html`<div className="kfs-form">
    ${view.identity === 'unbound' && html`<p className="kfs-alert">
      이 항목은 예전 Keeper ID를 가리켜 아무것도 허락하지 않습니다. 저장하면 지금 Keeper ID로 바꿉니다.</p>`}
    <label className="kfs-switch">
      <input type="checkbox" checked=${draft.enabled}
        onChange=${(e: Event) => {
          const enabled = (e.currentTarget as HTMLInputElement).checked
          setDraft(d => ({ ...d, enabled }))
        }} />
      이 Keeper에 Fork를 씁니다
    </label>
    ${!draft.enabled && view.settings !== null && html`<p className="kfs-note">
      끄면 파일에서 이 Keeper 항목을 지웁니다. 끄기 전에 남은 Fork 작업을 마치세요.
      잠시 멈추려면 켠 채로 슬롯을 0으로 두세요. 0이면 조회와 취소는 남습니다.</p>`}
    ${draft.enabled && html`
      <label className="kfs-slots">
        <span>슬롯</span>
        <input className="kp-input" type="number" min="0" step="1" value=${draft.slots} onInput=${(e: Event) => {
          // An emptied field is not a number yet: Number('') would read it as 0 and pause forks.
          const raw = (e.currentTarget as HTMLInputElement).value.trim()
          const slots = Number(raw)
          if (raw !== '' && Number.isInteger(slots) && slots >= 0) setDraft(d => ({ ...d, slots }))
        }} />
        <small>본래 턴과 따로 동시에 돌릴 수 있는 실행 수입니다. 0이면 새 실행만 멈추고 기록과 취소는 남습니다.</small>
      </label>
      ${view.rooms.state === 'unavailable' && html`<p className="kfs-note">
        대화 기록을 읽지 못해 방 후보가 없습니다: ${view.rooms.detail}. ID를 직접 넣으세요.</p>`}
      ${view.rooms.state === 'read' && view.rooms.unreadable > 0 && html`<p className="kfs-note">
        기록 ${view.rooms.unreadable}건은 읽지 못해 후보에서 빠졌습니다.</p>`}
      ${CONNECTORS.map(connector => html`<${Targets} key=${connector} connector=${connector}
        rooms=${view.rooms.state === 'read' && connector !== 'panels' ? view.rooms[connector] : []}
        initial=${initial.picks[connector]} picks=${draft.picks[connector]}
        toggle=${(pick: Pick) => toggle(connector, pick)} />`)}
      <p className="kfs-note">1:1 DM은 Fork하지 않아 후보에 없습니다.
        Slack 그룹 DM과 App Home 메시지는 기록에서 채널과 구분되지 않아 후보에 나올 수 있지만, 거기서는 Fork하지 않습니다.</p>`}
    ${refusal && html`<p className="kfs-alert" role="alert">${refusal.words}
      ${refusal.stale && html` <button type="button" className="btn-ghost" onClick=${reread}>다시 읽기</button>`}</p>`}
    <div className="kfs-foot">
      <small>저장하면 keeper-forks.toml 전체를 다시 씁니다. 주석은 남지 않고 이전 파일은 config/snapshots에 남습니다.</small>
      <button type="button" className="btn-primary" disabled=${!dirty || saving} onClick=${save}>
        ${saving ? '저장 중…' : '저장'}</button>
    </div>
  </div>`
}

function Targets({ connector, rooms, initial, picks, toggle }: {
  connector: Connector; rooms: readonly ForkRoom[]; initial: readonly Pick[]; picks: readonly Pick[]; toggle: (pick: Pick) => void
}) {
  const [scope, setScope] = useState('')
  const [target, setTarget] = useState('')
  const label = words[connector]
  const rows: { pick: Pick; room: ForkRoom | null }[] = rooms.map(room =>
    ({ pick: { scope: room.workspace, target: room.channel }, room }))
  for (const pick of [...initial, ...picks]) {
    if (!rows.some(row => samePick(pick)(row.pick))) rows.push({ pick, room: null })
  }
  const add = () => {
    const pick = { scope: scope.trim(), target: target.trim() }
    if (pick.scope === '' || pick.target === '') return
    if (!picks.some(samePick(pick))) toggle(pick)
    setScope('')
    setTarget('')
  }
  return html`<fieldset className="kfs-targets">
    <legend>${label.title}</legend>
    ${rows.length > 0 && html`<ul>${rows.map(({ pick, room }) => html`<li key=${`${pick.scope}\u0000${pick.target}`}>
      <label>
        <input type="checkbox" checked=${picks.some(samePick(pick))} onChange=${() => toggle(pick)} />
        <span>${room?.channel_name ? (connector === 'slack' ? `#${room.channel_name}` : room.channel_name) : pick.target}</span>
        <small>${room?.workspace_name ?? pick.scope}${room?.channel_name ? ` · ${pick.target}` : ''}</small>
      </label>
    </li>`)}</ul>`}
    <div className="kfs-add">
      <input className="kp-input" aria-label=${label.scope} placeholder=${label.scope} value=${scope}
        onInput=${(e: Event) => setScope((e.currentTarget as HTMLInputElement).value)} />
      <input className="kp-input" aria-label=${label.target} placeholder=${label.target} value=${target}
        onInput=${(e: Event) => setTarget((e.currentTarget as HTMLInputElement).value)} />
      <button type="button" className="btn-ghost" onClick=${add}>추가</button>
    </div>
  </fieldset>`
}

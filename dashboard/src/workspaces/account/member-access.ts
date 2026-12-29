/**
 * What one person may do and what they have here (lib/auth/login_member_routes.mli).
 *
 * - `GET /api/v1/auth/members/:id/access[?tool=<name>]`: anybody's, for an Admin (Account → 구성원).
 * - `GET /api/v1/auth/access`: one's own, for everybody who is signed in (Account → 프로필 · 화면).
 *
 * The server answers from the same authorization state and the same tool check a request meets, so these panels only
 * show the answer; they decide nothing.
 */

import { html } from '../../lib/html'
import { type ReactElement, type ReactNode, useCallback, useEffect, useState, type SyntheticEvent } from 'react'
import { ShortId } from '../../components/common/short-id'
import { apiGet } from '../../core/transport'
import { asCount } from '../../lib/json-coerce'
import { useLatestRead } from '../../lib/use-request'
import { WorldAccessSummary } from './world-access'
import {
  decodeHeld,
  decodeMemberRole,
  decodeMemberStatus,
  decodeWorldAccess,
  safeTimestampMs,
  type HeldChange,
  type MemberRole,
  type MemberStatus,
  type WorldAccess,
} from './wire'
import { isRecord } from '../../lib/type-guards'
import { formatUtcTime } from './words'

// ── wire ────────────────────────────────────────────────────────────────

export type ToolAnswer =
  | 'allowed'
  | 'outside_role'
  | 'outside_permission_set'
  | 'unregistered'
  | 'not_acting'
  | 'unrecognised'

export interface PermissionRow {
  readonly name: string
  /** Whether the person's role and active permission set hold the permission. */
  readonly held: boolean
  /** The catalog tools that need it, sorted. */
  readonly tools: readonly string[]
}

export interface MemberPermissionSet {
  readonly permissionSetId: string
  readonly name: string
  readonly applied: boolean
  readonly narrowedPermissions: readonly string[]
}

/** Who may use a Runtime of the person, and until when. `null` is no end. */
export interface RuntimeLoan {
  readonly grantId: string
  readonly userId: string
  readonly effects: readonly string[]
  readonly expiresAtMs: number | null
}

export interface OwnedRuntime {
  readonly runtimeId: string
  readonly providerAccountId: string
  /** What the person can use it for: their permission set has cut it already. */
  readonly effects: readonly string[]
  /** The permission set of the person leaves the Runtime out. */
  readonly outsidePermissionSet: boolean
  readonly lentTo: readonly RuntimeLoan[]
}

export interface BorrowedRuntime {
  readonly runtimeId: string
  readonly lender: string
  readonly effects: readonly string[]
  readonly outsidePermissionSet: boolean
  readonly expiresAtMs: number | null
}

export interface OwnedKeeper {
  readonly engineName: string
  readonly runtimeId: string | null
}

export type AccountKind = 'login' | 'key' | 'unrecognised'

/** How far the removal of a model account got. All but `begun` leave something of it on the server. */
export type AccountRemoval = 'begun' | 'start_given_up' | 'key_not_removed' | 'home_not_removed' | 'unrecognised'

export interface OwnedAccount {
  readonly providerAccountId: string
  readonly kind: AccountKind
  readonly integrationId: string
  /** `null` for an account nobody is removing. */
  readonly removal: AccountRemoval | null
}

/** How many Slack guests a Keeper lets in now whose registered Slack owner is the person: a Keeper of theirs, or an
 *  Operator Keeper they registered as an Admin. */
export interface KeeperGuests {
  readonly keeper: string
  readonly guests: number
}

/** What a tool asks about the Keeper a call is for, beside the permission. */
export type ToolKeeper =
  | 'none'
  | 'own_keeper'
  | 'own_or_operator_keeper'
  | 'any_keeper'
  | 'operator_keeper_admin_session'
  | 'readable_keeper'
  | 'resolved_keeper'
  | 'unrecognised'

export interface ToolCheck {
  readonly name: string
  readonly answer: ToolAnswer
  readonly permission: string | null
  readonly permissionSetName?: string
  /** `null` when the catalog says nothing of Keepers for the tool. */
  readonly keeper: ToolKeeper | null
}

export interface MemberAccess {
  readonly userId: string
  readonly role: MemberRole
  readonly status: MemberStatus
  readonly held: readonly HeldChange[]
  /** Active and holding no reduction: the only state in which the person acts at all. */
  readonly acts: boolean
  readonly worldAccess: WorldAccess | null
  readonly permissionSet: MemberPermissionSet | null
  readonly permissions: readonly PermissionRow[]
  readonly runtimes: readonly OwnedRuntime[]
  readonly borrowedRuntimes: readonly BorrowedRuntime[]
  readonly accounts: readonly OwnedAccount[]
  readonly keepers: readonly OwnedKeeper[]
  readonly openPats: number
  /** How many Slack accounts act as the person. This, the guests and the invitations say who gets in now, so they are 0
   *  or empty for a person who does not act, whatever comes back when they do. */
  readonly slackAccounts: number
  readonly slackGuests: readonly KeeperGuests[]
  /** How many invitations and allowlist entries of theirs can still let somebody in. */
  readonly openInvitations: number
  readonly openRegistrations: number
  /** The ids of the patches they own; `null` when the server could not read the patches. */
  readonly patches: readonly string[] | null
  readonly tool: ToolCheck | null
}

function stringOf(v: unknown, what: string): string {
  if (typeof v !== 'string' || v.length === 0) throw new Error(`Invalid ${what}`)
  return v
}

function stringsOf(v: unknown, what: string): readonly string[] {
  if (!Array.isArray(v)) throw new Error(`Invalid ${what}`)
  return v.map((item) => stringOf(item, what))
}

function countOf(v: unknown, what: string): number {
  const count = asCount(v)
  if (count === null) throw new Error(`Invalid access ${what}`)
  return count
}

/** The end of a loan, or `null` for one without an end. */
function endOf(v: unknown): number | null {
  if (v === null) return null
  const atMs = safeTimestampMs(v)
  if (atMs === null) throw new Error('Invalid access expires_at_ms')
  return atMs
}

function rowsOf<T>(v: unknown, what: string, decode: (row: Record<string, unknown>) => T): readonly T[] {
  if (!Array.isArray(v)) throw new Error(`Invalid access ${what}`)
  return v.map((row) => {
    if (!isRecord(row)) throw new Error(`Invalid access ${what} row`)
    return decode(row)
  })
}

/** The server says it only of a Runtime that the permission set leaves out. */
function outsideOf(row: Record<string, unknown>): boolean {
  const outside = row.outside_permission_set
  if (outside !== undefined && typeof outside !== 'boolean') throw new Error('Invalid access outside_permission_set')
  return outside === true
}

function decodeRemoval(raw: unknown): AccountRemoval | null {
  if (raw === null) return null
  return raw === 'begun' || raw === 'start_given_up' || raw === 'key_not_removed' || raw === 'home_not_removed'
    ? raw
    : 'unrecognised'
}

function decodeToolKeeper(raw: unknown): ToolKeeper | null {
  return raw === null
    || raw === 'none'
    || raw === 'own_keeper'
    || raw === 'own_or_operator_keeper'
    || raw === 'any_keeper'
    || raw === 'operator_keeper_admin_session'
    || raw === 'readable_keeper'
    || raw === 'resolved_keeper'
    ? raw
    : 'unrecognised'
}

function decodeToolAnswer(raw: unknown): ToolAnswer {
  return raw === 'allowed'
    || raw === 'outside_role'
    || raw === 'outside_permission_set'
    || raw === 'unregistered'
    || raw === 'not_acting'
    ? raw
    : 'unrecognised'
}

export function decodeMemberAccess(raw: unknown): MemberAccess {
  if (!isRecord(raw) || !Array.isArray(raw.held)) throw new Error('Invalid access payload')
  if (typeof raw.acts !== 'boolean') throw new Error('Invalid access acts')
  let permissionSet: MemberPermissionSet | null = null
  if (raw.permission_set !== undefined && raw.permission_set !== null) {
    if (!isRecord(raw.permission_set) || typeof raw.permission_set.applied !== 'boolean') {
      throw new Error('Invalid permission set')
    }
    permissionSet = {
      permissionSetId: stringOf(raw.permission_set.permission_set_id, 'permission set id'),
      name: stringOf(raw.permission_set.name, 'permission set name'),
      applied: raw.permission_set.applied,
      narrowedPermissions: stringsOf(raw.permission_set.narrowed_permissions, 'narrowed permissions'),
    }
  }
  const permissions = rowsOf(raw.permissions, 'permissions', (row): PermissionRow => {
    if (typeof row.held !== 'boolean') throw new Error('Invalid permission row')
    return { name: stringOf(row.name, 'permission name'), held: row.held, tools: stringsOf(row.tools, 'permission tools') }
  })
  const runtimes = rowsOf(raw.runtimes, 'runtimes', (row): OwnedRuntime => ({
    runtimeId: stringOf(row.runtime_id, 'runtime id'),
    providerAccountId: stringOf(row.provider_account_id, 'provider account id'),
    effects: stringsOf(row.effects, 'runtime effects'),
    outsidePermissionSet: outsideOf(row),
    lentTo: rowsOf(row.lent_to, 'lent_to', (loan): RuntimeLoan => ({
      grantId: stringOf(loan.grant_id, 'loan grant id'),
      userId: stringOf(loan.user_id, 'loan user id'),
      effects: stringsOf(loan.effects, 'loan effects'),
      expiresAtMs: endOf(loan.expires_at_ms),
    })),
  }))
  const borrowedRuntimes = rowsOf(raw.borrowed_runtimes, 'borrowed_runtimes', (row): BorrowedRuntime => ({
    runtimeId: stringOf(row.runtime_id, 'borrowed runtime id'),
    lender: stringOf(row.lender, 'runtime lender'),
    effects: stringsOf(row.effects, 'borrowed runtime effects'),
    outsidePermissionSet: outsideOf(row),
    expiresAtMs: endOf(row.expires_at_ms),
  }))
  const accounts = rowsOf(raw.provider_accounts, 'provider_accounts', (row): OwnedAccount => ({
    providerAccountId: stringOf(row.provider_account_id, 'provider account id'),
    kind: row.kind === 'login' || row.kind === 'key' ? row.kind : 'unrecognised',
    integrationId: stringOf(row.integration_id, 'provider account integration'),
    removal: decodeRemoval(row.removal),
  }))
  const keepers = rowsOf(raw.keepers, 'keepers', (row): OwnedKeeper => ({
    engineName: stringOf(row.engine_name, 'keeper name'),
    runtimeId: row.runtime_id === null ? null : stringOf(row.runtime_id, 'keeper runtime'),
  }))
  let tool: ToolCheck | null = null
  if (raw.tool !== undefined) {
    if (!isRecord(raw.tool)) throw new Error('Invalid tool answer')
    const baseTool: ToolCheck = {
      name: stringOf(raw.tool.name, 'tool name'),
      answer: decodeToolAnswer(raw.tool.answer),
      permission: raw.tool.permission === null ? null : stringOf(raw.tool.permission, 'tool permission'),
      keeper: decodeToolKeeper(raw.tool.keeper),
    }
    if (raw.tool.permission_set_name !== undefined && raw.tool.permission_set_name !== null) {
      tool = {
        ...baseTool,
        permissionSetName: stringOf(raw.tool.permission_set_name, 'tool permission set name'),
      }
    } else {
      tool = baseTool
    }
  }
  return {
    userId: stringOf(raw.user_id, 'user id'),
    role: decodeMemberRole(raw.role),
    status: decodeMemberStatus(raw.status),
    held: decodeHeld(raw.held),
    acts: raw.acts,
    worldAccess: decodeWorldAccess(raw.world_access),
    permissionSet,
    permissions,
    runtimes,
    borrowedRuntimes,
    accounts,
    keepers,
    openPats: countOf(raw.open_pats, 'open_pats'),
    slackAccounts: countOf(raw.slack_accounts, 'slack_accounts'),
    slackGuests: rowsOf(raw.slack_guests, 'slack_guests', (row): KeeperGuests => ({
      keeper: stringOf(row.keeper, 'keeper of guests'),
      guests: countOf(row.guests, 'guests'),
    })),
    openInvitations: countOf(raw.open_invitations, 'open_invitations'),
    openRegistrations: countOf(raw.open_registrations, 'open_registrations'),
    patches: raw.patches === null ? null : stringsOf(raw.patches, 'patches'),
    tool,
  }
}

/** One's own access. */
export const OWN_ACCESS_PATH = '/api/v1/auth/access'

export function accessPath(userId: string, tool?: string): string {
  const base = `/api/v1/auth/members/${encodeURIComponent(userId)}/access`
  return tool === undefined ? base : `${base}?tool=${encodeURIComponent(tool)}`
}

export type AccessRead =
  | { readonly kind: 'reading' }
  | { readonly kind: 'failed'; readonly message: string }
  | { readonly kind: 'read'; readonly access: MemberAccess }

/** A tool query returns the complete current access record. Publish the
 * two together, or neither if the subject or the request has changed. */
export function useAccessRead(userId: string, subject: 'self' | 'member' = 'member') {
  const [shown, setShown] = useState<AccessRead>({ kind: 'reading' })
  const { run: read } = useLatestRead()
  const lookup = useCallback((tool?: string) => {
    const path = subject === 'self' ? OWN_ACCESS_PATH : accessPath(userId, tool)
    setShown({ kind: 'reading' })
    void read(async (signal, wanted) => {
      const res = await apiGet<MemberAccess>(path, { signal, cache: 'no-store', decode: decodeMemberAccess })
      if (!wanted()) return
      if (res.ok && (res.value.userId !== userId || res.value.tool?.name !== tool)) {
        setShown({ kind: 'failed', message: '요청한 계정이나 도구의 권한을 확인할 수 없습니다.' })
        return
      }
      setShown(res.ok ? { kind: 'read', access: res.value } : { kind: 'failed', message: res.error.message })
    })
  }, [subject, userId, read])
  useEffect(() => { lookup() }, [lookup])
  return { shown, lookup }
}

// ── words ───────────────────────────────────────────────────────────────

/** A short Korean name for a permission of `Types_auth.permission`. The
    tools listed under it say what it opens. */
const PERMISSION_WORDS: Readonly<Record<string, string>> = Object.freeze({
  CanInit: '초기화',
  CanReset: '리셋',
  CanReadState: '상태 읽기',
  CanAddTask: '작업 추가',
  CanClaimTask: '작업 맡기',
  CanCompleteTask: '작업 완료',
  CanBroadcast: '브로드캐스트',
  CanVote: '투표',
  CanAdmin: '관리',
  CanPlayMachine: '공용 머신 플레이',
})

export function permissionWords(name: string): string {
  return PERMISSION_WORDS[name] ?? name
}

/** What the Keeper of a call has to be, or null for a tool that asks nothing about it. */
function toolKeeperWords(keeper: ToolKeeper | null): string | null {
  switch (keeper) {
    case 'none': return null
    case 'own_keeper': return '자기 Keeper에만 쓸 수 있습니다.'
    case 'own_or_operator_keeper': return '자기 Keeper와 운영 Keeper에만 쓸 수 있습니다.'
    case 'any_keeper': return '어느 Keeper에나 쓸 수 있습니다.'
    case 'operator_keeper_admin_session': return '운영 Keeper에만 쓸 수 있고, 관리자만 쓸 수 있습니다.'
    case 'readable_keeper': return '볼 수 있는 Keeper에만 쓸 수 있습니다.'
    case 'resolved_keeper': return '어느 Keeper에 쓰는지는 부를 때 정해지고, 그 Keeper에 쓸 수 있는지도 그때 확인합니다.'
    case 'unrecognised': return '어느 Keeper에 쓰는지에 따라 다르지만, 알 수 없는 조건입니다. 페이지를 새로고침하세요.'
    case null: return 'Keeper에 거는 조건은 도구 목록(catalog)에 적혀 있지 않습니다.'
  }
}

export function toolAnswerWords(check: ToolCheck): string {
  switch (check.answer) {
    case 'allowed': {
      const condition = toolKeeperWords(check.keeper)
      return condition === null
        ? `사용 가능합니다. 필요한 권한은 ${check.permission ?? '-'}입니다.`
        : `필요한 권한(${check.permission ?? '-'})은 있습니다. ${condition}`
    }
    case 'outside_role':
      return `사용할 수 없습니다. 현재 역할에 ${check.permission ?? '-'} 권한이 없습니다.`
    case 'outside_permission_set': {
      const setLabel = check.permissionSetName ? `권한 묶음(${check.permissionSetName})` : '권한 묶음'
      return `사용할 수 없습니다. ${setLabel}에 ${check.permission ?? '-'} 권한이 없습니다.`
    }
    case 'unregistered':
      return '도구 목록(catalog)에 없는 이름입니다. 이름을 확인하세요.'
    case 'not_acting':
      return '현재 아무 작업도 수행할 수 없습니다. 비활성이거나 보류 중인 변경이 있습니다.'
    case 'unrecognised':
      return '알 수 없는 응답입니다. 페이지를 새로고침하세요.'
  }
}

// ── the panel ───────────────────────────────────────────────────────────

const ACCOUNT_KIND_WORDS: Readonly<Record<AccountKind, string>> = Object.freeze({
  login: '로그인',
  key: 'API 키',
  unrecognised: '알 수 없는 종류',
})

const REMOVAL_WORDS: Readonly<Record<AccountRemoval, string>> = Object.freeze({
  begun: '제거 중',
  start_given_up: '제거가 중간에 멈춤',
  key_not_removed: '제거가 안 끝남 (키가 남음)',
  home_not_removed: '제거가 안 끝남 (계정 파일이 남음)',
  unrecognised: '알 수 없는 제거 상태',
})

/** What a Runtime can be used for. A permission set that leaves it out closes it whole. */
function runtimeUseWords({ effects, outsidePermissionSet }: OwnedRuntime | BorrowedRuntime): string {
  if (outsidePermissionSet) return '권한 묶음 밖이라 닫힘'
  return effects.length === 0 ? '쓸 수 있는 것 없음' : effects.join(', ')
}

function loanEndWords(expiresAtMs: number | null): string {
  return expiresAtMs === null ? '만료 없음' : `만료 ${formatUtcTime(expiresAtMs)}`
}

/** One fact of the grid: its rows, or 없음 when there are none. */
function accessFact(label: string, testId: string, rows: readonly ReactNode[]): ReactElement {
  return html`
    <div>
      <dt>${label}</dt>
      <dd data-testid=${testId}>${rows.length === 0 ? '없음' : rows}</dd>
    </div>
  `
}

function runtimeRow(runtime: OwnedRuntime): ReactElement {
  return html`
    <div key=${runtime.runtimeId} data-outside-permission-set=${runtime.outsidePermissionSet ? 'yes' : 'no'}>
      <span className="mono">${runtime.runtimeId}</span>
      <span className="ap-muted"> · ${runtimeUseWords(runtime)}</span>
      ${runtime.lentTo.map((loan) => html`
        <div key=${loan.grantId} className="ap-muted">
          빌려줌: <${ShortId} value=${loan.userId} what="구성원 ID" /> · ${loan.effects.join(', ')} · ${loanEndWords(loan.expiresAtMs)}
        </div>
      `)}
    </div>
  `
}

function borrowedRow(runtime: BorrowedRuntime): ReactElement {
  return html`
    <div
      key=${`${runtime.lender}/${runtime.runtimeId}`}
      data-outside-permission-set=${runtime.outsidePermissionSet ? 'yes' : 'no'}
    >
      <span className="mono">${runtime.runtimeId}</span>
      <span className="ap-muted"> · ${runtimeUseWords(runtime)} · 주인 </span>
      <${ShortId} value=${runtime.lender} what="구성원 ID" />
      <span className="ap-muted"> · ${loanEndWords(runtime.expiresAtMs)}</span>
    </div>
  `
}

function accountRow(account: OwnedAccount): ReactElement {
  return html`
    <div key=${account.providerAccountId}>
      <span className="mono">${account.integrationId}</span>
      <span className="ap-muted">
        ${` · ${ACCOUNT_KIND_WORDS[account.kind]}`}${account.removal !== null && ` · ${REMOVAL_WORDS[account.removal]}`}
      </span>
    </div>
  `
}

export function MemberAccessPanel({ userId }: { readonly userId: string }): ReactElement {
  const { shown, lookup } = useAccessRead(userId)
  const [toolName, setToolName] = useState('')
  const checking = shown.kind === 'reading'
  const access = shown.kind === 'read' ? shown.access : null
  const check = access?.tool

  const askTool = () => {
    const name = toolName.trim()
    if (name && !checking) lookup(name)
  }

  return html`
    <div className="ap-inline-panel ap-inline-panel--col" data-testid="member-access" aria-busy=${checking}>
      ${checking && html`<p className="ap-muted" role="status">권한을 읽는 중…</p>`}
      ${shown.kind === 'failed' && html`
        <p className="ap-field-error" role="alert">${shown.message}</p>
        <button type="button" className="btn-ghost" onClick=${() => lookup()}>권한 다시 확인</button>
      `}
      ${access && html`<${AccessDetails} access=${access} />`}
      <form
        className="ap-form-row"
        data-testid="member-access-tool-form"
        onSubmit=${(e: SyntheticEvent) => { e.preventDefault(); askTool() }}
      >
        <label className="ap-field ap-field--grow">
          <span>도구 사용 가능 여부 확인</span>
          <input
            className="ap-input mono"
            name="tool"
            placeholder="masc_status"
            autoComplete="off"
            value=${toolName}
            onInput=${(e: SyntheticEvent) => setToolName((e.currentTarget as HTMLInputElement).value)}
          />
        </label>
        <button type="submit" className="btn-ghost" disabled=${checking || toolName.trim() === ''}>확인</button>
      </form>
      ${check && check.name === toolName.trim() && html`
        <p data-testid="member-access-tool-answer" data-answer=${check.answer}>
          <span className="mono">${check.name}</span> · ${toolAnswerWords(check)}
        </p>
      `}
      <p className="ap-muted">토큰(PAT)으로 접속하면 해당 토큰의 범위만큼 추가로 제한됩니다.</p>
    </div>
  `
}

function AccessDetails({ access }: { readonly access: MemberAccess }): ReactElement {
  return html`
    <div className="ap-acct-stack">
      <p data-testid="member-access-acts">
        ${access.acts
          ? '현재 아래 권한으로 행동할 수 있습니다.'
          : '현재 아무 작업도 수행할 수 없습니다. 비활성이거나 보류 중인 변경이 있습니다.'}
      </p>
      ${access.worldAccess && html`<${WorldAccessSummary} access=${access.worldAccess} />`}
      ${access.permissionSet !== null && html`
        <p
          data-testid="member-access-permission-set"
          data-applied=${access.permissionSet.applied ? 'yes' : 'no'}
        >
          권한 묶음: <strong>${access.permissionSet.name}</strong>
          ${access.permissionSet.applied
            ? access.permissionSet.narrowedPermissions.length > 0
              ? ` (${access.permissionSet.narrowedPermissions.join(', ')} 제한됨)`
              : ' (적용 중)'
            : ' — 붙어 있으나 Admin 이라 쓰지 않음'}
        </p>
      `}
      <dl className="ap-kv-grid" data-testid="member-access-permissions">
        ${access.permissions.map((row) => html`
          <div key=${row.name} data-permission=${row.name} data-held=${row.held ? 'yes' : 'no'}>
            <dt>${permissionWords(row.name)} <span className="mono">${row.name}</span></dt>
            <dd>
              ${row.held ? '있음' : '없음'} · 도구 ${row.tools.length}개
              ${row.tools.length > 0 && html`
                <details>
                  <summary>도구 보기</summary>
                  <p className="mono ap-muted">${row.tools.join(', ')}</p>
                </details>
              `}
            </dd>
          </div>
        `)}
      </dl>
      <dl className="ap-kv-grid">
        ${accessFact('모델', 'member-access-runtimes', access.runtimes.map(runtimeRow))}
        ${accessFact('빌린 모델', 'member-access-borrowed', access.borrowedRuntimes.map(borrowedRow))}
        ${accessFact('모델 계정', 'member-access-accounts', access.accounts.map(accountRow))}
        ${accessFact('Keeper', 'member-access-keepers', access.keepers.map((keeper) => html`
          <div key=${keeper.engineName}>
            <span className="mono">${keeper.engineName}</span>
            ${keeper.runtimeId !== null && html`<span className="ap-muted"> · ${keeper.runtimeId}</span>`}
          </div>
        `))}
        ${accessFact('Keeper와 대화할 수 있는 Slack 손님', 'member-access-guests', access.slackGuests.map(({ keeper, guests }) => html`
          <div key=${keeper}><span className="mono">${keeper}</span><span className="ap-muted"> · ${guests}명</span></div>
        `))}
        <div>
          <dt>패치</dt>
          <dd data-testid="member-access-patches">
            ${access.patches === null
              ? '서버가 읽지 못했습니다'
              : access.patches.length === 0
                ? '없음'
                : access.patches.map((id) => html`<div key=${id} className="mono">${id}</div>`)}
          </dd>
        </div>
        <div>
          <dt>연결한 Slack 계정 (사용 가능)</dt>
          <dd data-testid="member-access-slack-accounts">${access.slackAccounts}개</dd>
        </div>
        <div>
          <dt>열린 토큰(PAT)</dt>
          <dd data-testid="member-access-pats">${access.openPats}개</dd>
        </div>
        <div>
          <dt>낸 초대 (사용 가능)</dt>
          <dd data-testid="member-access-invitations">${access.openInvitations}개</dd>
        </div>
        <div>
          <dt>올린 허용 목록 (사용 가능)</dt>
          <dd data-testid="member-access-registrations">${access.openRegistrations}개</dd>
        </div>
      </dl>
    </div>
  `
}

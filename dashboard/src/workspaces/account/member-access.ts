/**
 * What one person may do, as an Admin reads it in Account → Members.
 *
 * `GET /api/v1/auth/members/:id/access[?tool=<name>]`
 * (lib/auth/login_member_routes.mli `access`). The server answers from the
 * same authorization state and the same tool check a request meets, so this
 * panel only shows the answer; it decides nothing.
 */

import { html } from '../../lib/html'
import { type ReactElement, useEffect, useRef, useState, type SyntheticEvent } from 'react'
import { apiGet, type ApiError } from '../../core/transport'
import type { Result } from '../../lib/result'
import {
  decodeHeld,
  decodeMemberRole,
  decodeMemberStatus,
  type HeldChange,
  type MemberRole,
  type MemberStatus,
} from './wire'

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

export interface OwnedRuntime {
  readonly runtimeId: string
  readonly providerAccountId: string
  readonly effects: readonly string[]
}

export interface OwnedKeeper {
  readonly engineName: string
  readonly runtimeId: string | null
}

export interface ToolCheck {
  readonly name: string
  readonly answer: ToolAnswer
  readonly permission: string | null
  readonly permissionSetName?: string
}

export interface MemberAccess {
  readonly userId: string
  readonly role: MemberRole
  readonly status: MemberStatus
  readonly held: readonly HeldChange[]
  /** Active and holding no reduction: the only state in which the person acts at all. */
  readonly acts: boolean
  readonly permissionSet: MemberPermissionSet | null
  readonly permissions: readonly PermissionRow[]
  readonly runtimes: readonly OwnedRuntime[]
  readonly keepers: readonly OwnedKeeper[]
  readonly openPats: number
  readonly tool: ToolCheck | null
}

function isRecord(v: unknown): v is Record<string, unknown> {
  return typeof v === 'object' && v !== null && !Array.isArray(v)
}

function stringOf(v: unknown, what: string): string {
  if (typeof v !== 'string' || v.length === 0) throw new Error(`Invalid ${what}`)
  return v
}

function stringsOf(v: unknown, what: string): readonly string[] {
  if (!Array.isArray(v)) throw new Error(`Invalid ${what}`)
  return v.map((item) => stringOf(item, what))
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
  if (!isRecord(raw)) throw new Error('Invalid access payload')
  if (!Array.isArray(raw.held) || !Array.isArray(raw.permissions) || !Array.isArray(raw.runtimes) || !Array.isArray(raw.keepers)) {
    throw new Error('Invalid access payload')
  }
  if (typeof raw.acts !== 'boolean') throw new Error('Invalid access acts')
  if (typeof raw.open_pats !== 'number' || !Number.isSafeInteger(raw.open_pats) || raw.open_pats < 0) {
    throw new Error('Invalid access open_pats')
  }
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
  const permissions = raw.permissions.map((row): PermissionRow => {
    if (!isRecord(row) || typeof row.held !== 'boolean') throw new Error('Invalid permission row')
    return { name: stringOf(row.name, 'permission name'), held: row.held, tools: stringsOf(row.tools, 'permission tools') }
  })
  const runtimes = raw.runtimes.map((row): OwnedRuntime => {
    if (!isRecord(row)) throw new Error('Invalid runtime row')
    return {
      runtimeId: stringOf(row.runtime_id, 'runtime id'),
      providerAccountId: stringOf(row.provider_account_id, 'provider account id'),
      effects: stringsOf(row.effects, 'runtime effects'),
    }
  })
  const keepers = raw.keepers.map((row): OwnedKeeper => {
    if (!isRecord(row)) throw new Error('Invalid keeper row')
    return {
      engineName: stringOf(row.engine_name, 'keeper name'),
      runtimeId: row.runtime_id === null ? null : stringOf(row.runtime_id, 'keeper runtime'),
    }
  })
  let tool: ToolCheck | null = null
  if (raw.tool !== undefined) {
    if (!isRecord(raw.tool)) throw new Error('Invalid tool answer')
    const baseTool: ToolCheck = {
      name: stringOf(raw.tool.name, 'tool name'),
      answer: decodeToolAnswer(raw.tool.answer),
      permission: raw.tool.permission === null ? null : stringOf(raw.tool.permission, 'tool permission'),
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
    permissionSet,
    permissions,
    runtimes,
    keepers,
    openPats: raw.open_pats,
    tool,
  }
}

export function accessPath(userId: string, tool?: string): string {
  const base = `/api/v1/auth/members/${encodeURIComponent(userId)}/access`
  return tool === undefined ? base : `${base}?tool=${encodeURIComponent(tool)}`
}

export function fetchMemberAccess(
  userId: string,
  tool?: string,
  fetchImpl?: typeof fetch,
  signal?: AbortSignal,
): Promise<Result<MemberAccess, ApiError>> {
  return apiGet<MemberAccess>(accessPath(userId, tool), { fetchImpl, signal, decode: decodeMemberAccess })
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

export function toolAnswerWords(check: ToolCheck): string {
  switch (check.answer) {
    case 'allowed':
      return `쓸 수 있어요. 필요한 권한은 ${check.permission ?? '-'} 이에요.`
    case 'outside_role':
      return `못 써요. 이 사람의 역할에는 ${check.permission ?? '-'} 권한이 없어요.`
    case 'outside_permission_set': {
      const setLabel = check.permissionSetName ? `권한 묶음(${check.permissionSetName})` : '권한 묶음'
      return `못 써요. ${setLabel}에 ${check.permission ?? '-'} 권한이 없어요.`
    }
    case 'unregistered':
      return '도구 목록(catalog)에 없는 이름이에요. 이름을 확인해 주세요.'
    case 'not_acting':
      return '이 사람은 지금 아무것도 할 수 없어요. 비활성이거나 처리되지 않은 변경이 있어요.'
    case 'unrecognised':
      return '이 화면이 모르는 답이에요.'
  }
}

// ── the panel ───────────────────────────────────────────────────────────

type Shown =
  | { readonly kind: 'reading' }
  | { readonly kind: 'failed'; readonly message: string }
  | { readonly kind: 'read'; readonly access: MemberAccess }

export function MemberAccessPanel({ userId }: { readonly userId: string }): ReactElement {
  const [shown, setShown] = useState<Shown>({ kind: 'reading' })
  const [toolName, setToolName] = useState('')
  const [check, setCheck] = useState<ToolCheck | null>(null)
  const [checkError, setCheckError] = useState<string | null>(null)
  const [checking, setChecking] = useState(false)
  const mounted = useRef(true)

  useEffect(() => {
    mounted.current = true
    const ctrl = new AbortController()
    setShown({ kind: 'reading' })
    void fetchMemberAccess(userId, undefined, undefined, ctrl.signal).then((res) => {
      if (!mounted.current || ctrl.signal.aborted) return
      if (res.ok) setShown({ kind: 'read', access: res.value })
      else if (res.error.kind !== 'aborted' && res.error.kind !== 'epoch_stale') setShown({ kind: 'failed', message: res.error.message })
    })
    return () => {
      mounted.current = false
      ctrl.abort()
    }
  }, [userId])

  const askTool = async () => {
    const name = toolName.trim()
    if (name === '') return
    setChecking(true)
    setCheckError(null)
    const res = await fetchMemberAccess(userId, name)
    if (!mounted.current) return
    setChecking(false)
    if (!res.ok) {
      setCheck(null)
      setCheckError(res.error.message)
      return
    }
    setCheck(res.value.tool)
  }

  if (shown.kind === 'reading') {
    return html`<div className="ap-inline-panel" data-testid="member-access"><p className="ap-muted">권한을 읽는 중…</p></div>`
  }
  if (shown.kind === 'failed') {
    return html`<div className="ap-inline-panel ap-inline-panel--err" data-testid="member-access" role="alert">${shown.message}</div>`
  }
  const { access } = shown
  return html`
    <div className="ap-inline-panel ap-inline-panel--col" data-testid="member-access">
      <p data-testid="member-access-acts">
        ${access.acts
          ? '이 사람은 지금 아래 권한으로 행동할 수 있어요.'
          : '이 사람은 지금 아무것도 할 수 없어요. 비활성이거나 처리되지 않은 변경이 있어요.'}
      </p>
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
        <div>
          <dt>모델 계정(runtime)</dt>
          <dd data-testid="member-access-runtimes">
            ${access.runtimes.length === 0
              ? '없음'
              : access.runtimes.map((runtime) => html`
                  <div key=${runtime.runtimeId}>
                    <span className="mono">${runtime.runtimeId}</span>
                    <span className="ap-muted"> · ${runtime.effects.join(', ')}</span>
                  </div>
                `)}
          </dd>
        </div>
        <div>
          <dt>Keeper</dt>
          <dd data-testid="member-access-keepers">
            ${access.keepers.length === 0
              ? '없음'
              : access.keepers.map((keeper) => html`
                  <div key=${keeper.engineName}>
                    <span className="mono">${keeper.engineName}</span>
                    ${keeper.runtimeId !== null && html`<span className="ap-muted"> · ${keeper.runtimeId}</span>`}
                  </div>
                `)}
          </dd>
        </div>
        <div>
          <dt>열린 토큰(PAT)</dt>
          <dd data-testid="member-access-pats">${access.openPats}개</dd>
        </div>
      </dl>
      <form
        className="ap-form-row"
        data-testid="member-access-tool-form"
        onSubmit=${(e: SyntheticEvent) => { e.preventDefault(); void askTool() }}
      >
        <label className="ap-field ap-field--grow">
          <span>이 도구를 쓸 수 있나요?</span>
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
      ${checkError !== null && html`<div className="ap-inline-alert ap-inline-alert--err" role="alert">${checkError}</div>`}
      ${check !== null && html`
        <p data-testid="member-access-tool-answer" data-answer=${check.answer}>
          <span className="mono">${check.name}</span>: ${toolAnswerWords(check)}
        </p>
      `}
      <p className="ap-muted">토큰(PAT)으로 접속하면 그 토큰의 범위가 여기서 더 좁혀질 수 있어요.</p>
    </div>
  `
}

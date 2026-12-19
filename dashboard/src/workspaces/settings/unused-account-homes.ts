/**
 * The operator's Codex and Claude Code account folders that runtime.toml does
 * not declare: a login whose account was never added, or an account whose
 * provider was removed. Each folder can be checked for a signed-in account,
 * added with the models chosen, or removed from disk.
 */

import { useEffect, useRef, useState } from 'react'
import { ChevronRight } from 'lucide-react'
import { authSession, canAccessAdmin, currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core'
import { html } from '../../lib/html'
import { loadHostAccountModels } from '../../api/host-account-add'
import {
  addUnusedAccountHome, checkUnusedAccountHome, loadUnusedAccountHomes, removeUnusedAccountHome,
  type UnusedAccountHome, type UnusedHomeClient,
} from '../../api/host-account-unused'
import { pushShellToast } from '../../shell/shell-state'
import { formatAccountEmailEntry } from '../runtime/quota-rest-groups'
import {
  ADDITION_OUTCOME_UNCERTAIN, HostAccountModels, toggled, type AccountModels, type ModelChoice,
} from './host-account-models'
import './host-provider-rows.css'

type Listing =
  | { readonly kind: 'loading' }
  | { readonly kind: 'failed'; readonly message: string }
  | { readonly kind: 'read'; readonly homes: readonly UnusedAccountHome[] }

type Check =
  | { readonly kind: 'checking' }
  | { readonly kind: 'checked'; readonly authenticated: boolean }
  | { readonly kind: 'failed'; readonly message: string }

interface HomeAddition extends ModelChoice {
  readonly home: UnusedAccountHome
}

export function clientLabel(client: UnusedHomeClient): string {
  switch (client) {
    case 'codex': return 'Codex'
    case 'claude': return 'Claude Code'
  }
}

function keyOf(home: UnusedAccountHome): string {
  return `${home.client}/${home.accountId}`
}

const stamp = new Intl.DateTimeFormat('ko-KR', { dateStyle: 'medium', timeStyle: 'short' })

// A client name is at most 「Claude Code」, so it keeps its width on a phone
// and the folder id, shown whole in the opened row, gives way instead.
const CLIENT_NAME_STYLE = { flex: 'none' } as const

// The check's answer ends the folder's line and never wraps, so a closed row
// still says whether it was checked; a phone hides the account line, and the
// auto margin keeps the answer at the end. A failure's sentence from the
// server takes a line of its own in the opened row.
const badgeStyle = { fontSize: 'var(--fs-11)', whiteSpace: 'nowrap', flexShrink: 0, marginLeft: 'auto' } as const

function checkBadge(check: Check | undefined) {
  if (check === undefined) return null
  switch (check.kind) {
    case 'checking': return html`<span className="mono" style=${{ ...badgeStyle, color: 'var(--fg-3)' }}>확인하는 중…</span>`
    case 'checked':
      return check.authenticated
        ? html`<span className="mono" style=${{ ...badgeStyle, color: 'var(--ok-fg)' }}>로그인됨</span>`
        : html`<span className="mono" style=${{ ...badgeStyle, color: 'var(--fg-3)' }}>로그인 안 됨</span>`
    case 'failed': return html`<span className="mono" style=${{ ...badgeStyle, color: 'var(--err-fg)' }}>확인 실패</span>`
  }
}

function checkFailure(check: Check | undefined) {
  if (check?.kind !== 'failed') return null
  return html`<div className="ap-error" style=${{ fontSize: 'var(--fs-11)' }}>확인 실패: ${check.message}</div>`
}

function useUnusedHomes(epoch: number, revision: number): Listing {
  const [listing, setListing] = useState<Listing>({ kind: 'loading' })
  useEffect(() => {
    const controller = new AbortController()
    const current = () => !controller.signal.aborted && isEpochCurrent(epoch)
    void loadUnusedAccountHomes(controller.signal).then((res) => {
      if (!current()) return
      setListing(res.ok ? { kind: 'read', homes: res.value } : { kind: 'failed', message: res.error.message })
    })
    return () => controller.abort()
  }, [epoch, revision])
  return listing
}

export interface UnusedAccountHomesProps {
  /** Bumped by the panel when a login made a folder or an addition took one. */
  readonly revision: number
  /** The account folder of a login whose models are being chosen above. */
  readonly pendingLoginId: string | null
  /** runtime.toml changed, or may have. */
  readonly onChanged: () => void
}

export function UnusedAccountHomes({ revision, pendingLoginId, onChanged }: UnusedAccountHomesProps) {
  const epoch = sessionEpoch.value
  const [ownRevision, setOwnRevision] = useState(0)
  const listing = useUnusedHomes(epoch, revision + ownRevision)
  const [checks, setChecks] = useState<ReadonlyMap<string, Check>>(new Map())
  const [confirming, setConfirming] = useState<string | null>(null)
  const [removing, setRemoving] = useState<ReadonlySet<string>>(new Set())
  const [addition, setAddition] = useState<HomeAddition | null>(null)
  const [banner, setBanner] = useState<string | null>(null)
  const sessionKind = authSession.value.kind
  const mountedRef = useRef(true)
  const modelsAbortRef = useRef<AbortController | null>(null)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      modelsAbortRef.current?.abort()
    }
  }, [])

  // A sign-out or account switch drops what the last session was doing.
  useEffect(() => {
    modelsAbortRef.current?.abort()
    setChecks(new Map())
    setConfirming(null)
    setRemoving(new Set())
    setAddition(null)
    setBanner(null)
  }, [epoch, sessionKind])

  const reload = () => setOwnRevision((n) => n + 1)
  const setCheck = (key: string, check: Check) => setChecks((cur) => new Map(cur).set(key, check))

  const check = async (home: UnusedAccountHome) => {
    if (!canAccessAdmin(authSession.peek())) return
    const startEpoch = currentSessionEpoch()
    setCheck(keyOf(home), { kind: 'checking' })
    const res = await checkUnusedAccountHome(home)
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    setCheck(keyOf(home), res.ok ? { kind: 'checked', authenticated: res.value } : { kind: 'failed', message: res.error.message })
  }

  const readModels = async (home: UnusedAccountHome, integrationId: string) => {
    modelsAbortRef.current?.abort()
    const ctrl = new AbortController()
    modelsAbortRef.current = ctrl
    const readEpoch = currentSessionEpoch()
    const res = await loadHostAccountModels(integrationId, ctrl.signal)
    if (!mountedRef.current || !isEpochCurrent(readEpoch) || ctrl.signal.aborted) return
    const models: AccountModels = res.ok ? { kind: 'read', models: res.value } : { kind: 'failed', message: res.error.message }
    setAddition((cur) => (cur !== null && keyOf(cur.home) === keyOf(home) ? { ...cur, models } : cur))
  }

  const startAddition = (home: UnusedAccountHome) => {
    if (home.integrationId === null || addition?.saving) return
    setAddition({ home, displayName: clientLabel(home.client), models: { kind: 'reading' }, chosen: new Set(), saving: false })
    void readModels(home, home.integrationId)
  }

  const retry = () => {
    if (addition === null || addition.models.kind !== 'failed' || addition.home.integrationId === null) return
    setAddition({ ...addition, models: { kind: 'reading' } })
    void readModels(addition.home, addition.home.integrationId)
  }

  const close = () => {
    modelsAbortRef.current?.abort()
    setAddition((cur) => (cur?.saving ? cur : null))
  }

  const add = async () => {
    const current = addition
    if (current === null || current.saving || current.models.kind !== 'read' || current.chosen.size === 0) return
    if (!canAccessAdmin(authSession.peek())) return
    const startEpoch = currentSessionEpoch()
    // Catalog order: the first is the provider's wizard default.
    const models = current.models.models.map((model) => model.id).filter((id) => current.chosen.has(id))
    setAddition({ ...current, saving: true })
    setBanner(null)
    const res = await addUnusedAccountHome(current.home, models)
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    if (!res.ok) {
      setAddition((cur) => (cur !== null && keyOf(cur.home) === keyOf(current.home) ? { ...cur, saving: false } : cur))
      setBanner(res.outcomeUncertain ? ADDITION_OUTCOME_UNCERTAIN : `계정 추가 실패: ${res.error.message}`)
      if (res.outcomeUncertain) {
        onChanged()
        reload()
      }
      return
    }
    setAddition((cur) => (cur !== null && keyOf(cur.home) === keyOf(current.home) ? null : cur))
    pushShellToast(`${res.value.providerId} 계정을 추가했습니다. 모델 ${res.value.runtimeIds.length}개`, 'success')
    onChanged()
    reload()
  }

  const remove = async (home: UnusedAccountHome) => {
    const key = keyOf(home)
    if (!canAccessAdmin(authSession.peek()) || removing.has(key)) return
    const startEpoch = currentSessionEpoch()
    setRemoving((cur) => new Set(cur).add(key))
    setBanner(null)
    const res = await removeUnusedAccountHome(home)
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    setRemoving((cur) => {
      const next = new Set(cur)
      next.delete(key)
      return next
    })
    setConfirming((cur) => (cur === key ? null : cur))
    if (res.ok) {
      // A picker open for the removed folder has nothing left to add.
      setAddition((cur) => (cur !== null && !cur.saving && keyOf(cur.home) === key ? null : cur))
      pushShellToast(`${clientLabel(home.client)} 계정 폴더를 지웠습니다.`, 'success')
    } else {
      setBanner(`계정 폴더 삭제 실패: ${res.error.message}`)
    }
    reload()
  }

  if (listing.kind === 'loading') return null
  const homes = listing.kind === 'read' ? listing.homes.filter((home) => home.accountId !== pendingLoginId) : []
  // A warning outlives the folder it was about: an addition whose answer was
  // lost reloads a list that no longer holds that folder.
  if (listing.kind === 'read' && homes.length === 0 && banner === null) return null

  // The same card and one-line rows as the host provider card above it.
  return html`
    <section className="wka-card" data-testid="unused-account-homes" aria-label="쓰이지 않는 계정 폴더"
      style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}>
      <div className="wka-h">
        <h3>쓰이지 않는 계정 폴더${listing.kind === 'read' ? ` ${homes.length}개` : ''}</h3>
      </div>
      <p style=${{ margin: 0, fontSize: 'var(--fs-12)', color: 'var(--fg-2)' }}>
        로그인했지만 runtime.toml 에 없는 Codex·Claude Code 계정입니다. 로그인된 계정은 추가하고, 쓰지 않는 폴더는 지우세요.
      </p>
      ${listing.kind === 'failed' && html`
        <div role="alert" className="ap-error" data-testid="unused-account-homes-failed">쓰이지 않는 계정 폴더를 읽지 못했습니다: ${listing.message}</div>
      `}
      ${banner !== null && html`<div role="alert" className="ap-error">${banner}</div>`}
      ${homes.length > 0 && html`
        <div className="set-providers">
          <ul className="set-provider-list">
            ${homes.map((home) => {
              const key = keyOf(home)
              const busy = removing.has(key) || addition?.saving === true
              const account = formatAccountEmailEntry(home.account)
              // Each button names its folder, as the provider rows' buttons do.
              const named = (action: string) => `${action} · ${clientLabel(home.client)} (${home.accountId})`
              return html`
                <li key=${key}>
                  <details className="set-provider-row" data-testid=${`unused-account-home-${key}`}>
                    <summary>
                      <${ChevronRight} className="set-provider-chevron" aria-hidden="true" />
                      <span className="set-provider-name" style=${CLIENT_NAME_STYLE}>${clientLabel(home.client)}</span>
                      <span className="set-provider-id mono">${home.accountId}</span>
                      <span className="set-provider-account mono" title=${account}>${account}</span>
                      ${checkBadge(checks.get(key))}
                    </summary>
                    <div className="set-provider-body">
                      <div className="mono set-provider-identity" style=${{ display: 'flex', flexWrap: 'wrap', columnGap: 'var(--sp-2)' }}>
                        <span>${home.accountId}</span>
                        <time dateTime=${home.modifiedAt}>${stamp.format(new Date(home.modifiedAt))}</time>
                      </div>
                      <div className="mono set-provider-account-full" data-testid="unused-account-home-account">${account}</div>
                      ${checkFailure(checks.get(key))}
                      <div className="set-provider-actions" style=${{ alignItems: 'center' }}>
                        ${confirming === key
                          ? html`
                            <span style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-2)', flexBasis: '100%' }}>
                              ${home.client === 'claude' ? '폴더만 지웁니다. Claude Code 키체인 항목은 남습니다.' : '폴더를 지웁니다.'}
                            </span>
                            <button type="button" className="btn-primary ap-danger-solid" data-testid="unused-account-home-remove-go"
                              aria-label=${named('정말 삭제')} disabled=${busy} onClick=${() => void remove(home)}>정말 삭제</button>
                            <button type="button" className="btn-ghost" aria-label=${named('삭제 취소')}
                              disabled=${busy} onClick=${() => setConfirming(null)}>취소</button>
                          `
                          : html`
                            <button type="button" className="btn-ghost" data-testid="unused-account-home-check" aria-label=${named('상태 확인')}
                              disabled=${busy || checks.get(key)?.kind === 'checking'} onClick=${() => void check(home)}>상태 확인</button>
                            <button type="button" className="btn-ghost" data-testid="unused-account-home-add" aria-label=${named('추가')}
                              disabled=${busy || home.integrationId === null} title=${home.integrationId === null ? '이 클라이언트의 설정 행이 없습니다.' : undefined}
                              onClick=${() => startAddition(home)}>추가</button>
                            <button type="button" className="btn-ghost" data-testid="unused-account-home-remove" aria-label=${named('삭제')}
                              disabled=${busy} onClick=${() => setConfirming(key)}>삭제</button>
                          `}
                      </div>
                    </div>
                  </details>
                </li>
              `
            })}
          </ul>
        </div>
      `}
      ${addition !== null && html`
        <${HostAccountModels} value=${addition}
          onToggle=${(modelId: string) => setAddition((cur) => (cur !== null && !cur.saving ? { ...cur, chosen: toggled(cur.chosen, modelId) } : cur))}
          onAdd=${() => void add()} onRetry=${retry} onClose=${close} />
      `}
    </section>
  `
}

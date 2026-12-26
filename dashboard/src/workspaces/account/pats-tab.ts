/**
 * Account → Personal Access Tokens (PATs) tab.
 * Wired to `GET/POST/DELETE /api/v1/auth/pats`.
 * Issued raw tokens are held strictly in ephemeral component memory and wiped on `pagehide` / unmount.
 */

import { html } from '../../lib/html'
import {
  type ReactElement,
  useCallback,
  useEffect,
  useRef,
  useState,
  type SyntheticEvent,
} from 'react'
import { copyToClipboard } from '../../components/common/copyable-code'
import { ConfirmButton } from '../../components/primitives/confirm-button'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { useUnnamedReads } from '../../core/followed-reads'
import { pushShellToast } from '../../shell/shell-state'
import { PatFacts, tellEnd } from './credential-rows'
import {
  issuePat,
  listPats,
  revokePat,
  type IssuedPat,
  type PatsList,
  type PatUsePreset,
} from './wire'

type ExpiryChoice = 'never' | '7d' | '30d' | '90d'

function computeExpiresAtMs(choice: ExpiryChoice): number | null {
  const dayMs = 86_400_000
  switch (choice) {
    case 'never': return null
    case '7d': return Date.now() + 7 * dayMs
    case '30d': return Date.now() + 30 * dayMs
    case '90d': return Date.now() + 90 * dayMs
  }
}

const NO_PATS: PatsList = Object.freeze({ recordedSinceMs: null, pats: [] })

export function PatsTab(): ReactElement {
  const epoch = sessionEpoch.value
  const [{ recordedSinceMs, pats }, setList] = useState<PatsList>(NO_PATS)
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [name, setName] = useState('')
  const [preset, setPreset] = useState<PatUsePreset>('read_only')
  const [expiry, setExpiry] = useState<ExpiryChoice>('30d')
  const [issuing, setIssuing] = useState(false)
  const [issued, setIssued] = useState<IssuedPat | null>(null)
  const [revokingId, setRevokingId] = useState<string | null>(null)
  const [loadedOnce, setLoadedOnce] = useState(false)
  const mountedRef = useRef(true)
  const loadAbortRef = useRef<AbortController | null>(null)

  const reload = useCallback(async () => {
    loadAbortRef.current?.abort()
    const ctrl = new AbortController()
    loadAbortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    setLoading(true)
    setError(null)
    const res = await listPats(undefined, ctrl.signal)
    if (!mountedRef.current || ctrl.signal.aborted || !isEpochCurrent(startEpoch)) return
    if (res.ok) {
      setList(res.value)
      setLoadedOnce(true)
    } else if (res.error.kind !== 'epoch_stale' && res.error.kind !== 'aborted') {
      setError(res.error.message)
    }
    setLoading(false)
  }, [])

  useEffect(() => {
    mountedRef.current = true
    setList(NO_PATS)
    setLoadedOnce(false)
    setError(null)
    setIssued(null)
    setRevokingId(null)
    void reload()
    const onPageHide = () => setIssued(null)
    window.addEventListener('pagehide', onPageHide)
    return () => {
      mountedRef.current = false
      loadAbortRef.current?.abort()
      window.removeEventListener('pagehide', onPageHide)
      setIssued(null)
    }
  }, [reload, epoch])
  useUnnamedReads(() => { void reload() })

  const trimmedName = name.trim()

  const handleIssue = async (event: SyntheticEvent) => {
    event.preventDefault()
    if (issuing || trimmedName === '') return
    const startEpoch = currentSessionEpoch()
    setIssuing(true)
    setError(null)
    try {
      const res = await issuePat(trimmedName, preset, computeExpiresAtMs(expiry))
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      if (!res.ok) {
        setError(res.error.message)
        return
      }
      setIssued(res.value)
      setName('')
      pushShellToast('새 개인 액세스 토큰을 발급했습니다.', 'success')
      await reload()
    } finally {
      if (mountedRef.current) setIssuing(false)
    }
  }

  const handleRevoke = async (id: string) => {
    const startEpoch = currentSessionEpoch()
    setRevokingId(id)
    try {
      const res = await revokePat(id)
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      const wrong = tellEnd('pat', res)
      if (wrong !== null) {
        setError(wrong)
        return
      }
      await reload()
    } finally {
      if (mountedRef.current) setRevokingId(null)
    }
  }

  return html`
    <div className="ap-acct-stack" data-testid="account-pats-tab">
      <section className="ap-card">
        <header className="ap-card-head">
          <div>
            <h2 className="ap-card-title">개인 액세스 토큰 발급</h2>
            <p className="ap-card-sub">
              터미널의 <code>masc</code>나 Claude Code 같은 프로그램에 넣으면 그 프로그램이 이 계정으로 접속합니다. 만들면 바로 쓸 수 있고, 토큰은 그때 한 번만 보여 줍니다.
            </p>
          </div>
        </header>

        <form className="ap-form-row" onSubmit=${(e: SyntheticEvent) => { void handleIssue(e) }}>
          <label className="ap-field">
            <span>이름</span>
            <input
              type="text"
              className="ap-input"
              placeholder="예: 노트북 터미널"
              value=${name}
              onInput=${(e: SyntheticEvent) => setName((e.currentTarget as HTMLInputElement).value)}
            />
          </label>

          <label className="ap-field">
            <span>권한 범위</span>
            <select
              className="ap-input"
              value=${preset}
              onChange=${(e: SyntheticEvent) => setPreset((e.currentTarget as HTMLSelectElement).value as PatUsePreset)}
            >
              <option value="read_only">읽기 전용 (내 계정과 서버 상태)</option>
              <option value="mcp">MCP 전체 (Keeper 턴, 도구, 자기 제공자 계정)</option>
            </select>
          </label>

          <label className="ap-field">
            <span>만료</span>
            <select
              className="ap-input"
              value=${expiry}
              onChange=${(e: SyntheticEvent) => setExpiry((e.currentTarget as HTMLSelectElement).value as ExpiryChoice)}
            >
              <option value="7d">7일</option>
              <option value="30d">30일</option>
              <option value="90d">90일</option>
              <option value="never">만료 없음</option>
            </select>
          </label>

          <button type="submit" className="btn-primary" disabled=${issuing || trimmedName === ''}>
            ${issuing ? '발급하는 중…' : '토큰 발급'}
          </button>
        </form>

        ${issued && html`
          <div className="ap-secret-box" role="status" data-testid="issued-pat-secret">
            <div className="ap-secret-head">
              <strong>일회용 토큰을 발급했습니다 (${issued.id}). 지금 복사하세요. 다시 볼 수 없습니다.</strong>
              <button type="button" className="btn-ghost" onClick=${() => setIssued(null)}>닫기</button>
            </div>
            <div className="ap-secret-value">
              <code className="mono">${issued.token}</code>
              <button
                type="button"
                className="btn-primary"
                onClick=${() => {
                  void copyToClipboard(issued.token).then((copied) => {
                    if (copied) {
                      pushShellToast('토큰을 클립보드에 복사했습니다.', 'success')
                    } else {
                      pushShellToast('클립보드 복사에 실패했습니다. 토큰을 직접 선택해 복사하세요.', 'error')
                    }
                  })
                }}
              >
                복사
              </button>
            </div>
          </div>
        `}
      </section>

      <section className="ap-card">
        <header className="ap-card-head">
          <h2 className="ap-card-title">발급한 토큰 (${pats.length})</h2>
          <${RefreshButton} onRefresh=${reload} />
        </header>

        ${error && html`<div className="ap-inline-alert ap-inline-alert--err" role="alert">${error}</div>`}
        ${loading
          ? html`<p className="ap-muted">토큰 목록을 불러오는 중…</p>`
          : pats.length === 0
            ? (error || !loadedOnce ? null : html`<p className="ap-muted">발급한 개인 액세스 토큰이 없습니다.</p>`)
            : html`
                <ul className="ap-acct-list">
                  ${pats.map((pat) => html`
                    <li key=${pat.id} className="ap-acct-row" data-pat-id=${pat.id}>
                      <${PatFacts} pat=${pat} recordedSinceMs=${recordedSinceMs} />
                      ${(pat.status === 'open' || pat.status === 'revocation_pending') && html`
                        <${ConfirmButton}
                          label=${`${pat.name ?? '이름 없는 토큰'} 해지`}
                          question="이 토큰을 쓰는 프로그램이 바로 멈추고, 되살릴 수 없습니다."
                          className="btn-ghost"
                          isWaiting=${revokingId === pat.id}
                          onConfirm=${() => { void handleRevoke(pat.id) }}
                        >${revokingId === pat.id ? '해지하는 중…' : '해지'}<//>
                      `}
                    </li>
                  `)}
                </ul>
              `}
      </section>
    </div>
  `
}

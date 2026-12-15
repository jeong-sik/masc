/**
 * Keeper Config → Webhook 자격 증명 카드.
 *
 * Reads `GET /api/v1/keepers/:keeper/webhooks` (status only, never key bytes)
 * and lets the Keeper's private owner (owner for Person Keepers, Admin session
 * for Operator Keepers) approve or rotate signing keys via
 * `POST /api/v1/keepers/:keeper/webhook-credentials`.
 */

import { html } from '../../lib/html'
import { useCallback, useEffect, useRef, useState, type SyntheticEvent } from 'react'
import { Webhook } from 'lucide-react'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { authSession, canAccessAdmin, canManageWorkspaceContent, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { addonSettingsPath, connectorTimelinePath, patchbayTriggersPath } from '../../routes/paths'
import { pushShellToast } from '../../shell/shell-state'
import {
  fetchKeeperWebhooks,
  fullEndpointUrl,
  generateWebhookKey,
  protocolShortLabel,
  protocolSignatureGuide,
  provisionKeeperWebhookKey,
  validateWebhookKey,
  WEBHOOK_CREDENTIAL_STATUS_INFO,
  webhookGuide,
  webhookKeyPrompt,
  webhookSelectionKey,
  type KeeperWebhookConnection,
  type KeeperWebhooksPayload,
} from '../runtime/addon-webhooks'

export interface KeeperWebhooksCardProps {
  readonly keeperName: string
  readonly canManage: boolean
  readonly canOpenWizard?: boolean
}

async function copyText(label: string, text: string): Promise<void> {
  try {
    if (typeof navigator !== 'undefined' && navigator.clipboard?.writeText) {
      await navigator.clipboard.writeText(text)
      pushShellToast(`${label} 복사됨`, 'success')
      return
    }
  } catch {
    // Fall through to manual copy notice.
  }
  pushShellToast('클립보드에 복사하지 못했습니다. 직접 선택해 복사해 주세요.', 'info')
}

function keyTarget(keeper: string, conn: KeeperWebhookConnection) {
  return JSON.stringify([keeper, webhookSelectionKey(conn), conn.bindingId])
}

export function KeeperWebhooksCard(props: KeeperWebhooksCardProps) {
  const { keeperName, canManage } = props
  const [payload, setPayload] = useState<KeeperWebhooksPayload | null>(null)
  const [state, setState] = useState<'idle' | 'loading' | 'ready' | 'legacy' | 'forbidden' | 'error'>('idle')
  const [errorMsg, setErrorMsg] = useState<string | null>(null)

  const [activeKey, setActiveKey] = useState<string | null>(null)
  const [keyInput, setKeyInput] = useState('')
  const [keyVisible, setKeyVisible] = useState(false)
  const [keyGenerated, setKeyGenerated] = useState(false)
  const [keyBusy, setKeyBusy] = useState(false)
  const [keyError, setKeyError] = useState<string | null>(null)

  const abortRef = useRef<AbortController | null>(null)
  const mountedRef = useRef(true)
  const activeKeeperRef = useRef(keeperName)
  const canManageRef = useRef(canManage)
  const submitGenRef = useRef(0)
  activeKeeperRef.current = keeperName
  canManageRef.current = canManage

  const closeKeyDrawer = useCallback(() => {
    setActiveKey(null)
    setKeyInput('')
    setKeyVisible(false)
    setKeyGenerated(false)
    setKeyError(null)
  }, [])

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      submitGenRef.current += 1
      abortRef.current?.abort()
    }
  }, [])

  const load = useCallback(async (options?: { readonly reset?: boolean }) => {
    if (!canManage) return
    abortRef.current?.abort()
    const ctrl = new AbortController()
    abortRef.current = ctrl
    const targetKeeper = keeperName
    const startEpoch = currentSessionEpoch()
    if (options?.reset) {
      setPayload(null)
      setErrorMsg(null)
      setState('loading')
    } else {
      setState((cur) => cur === 'ready' ? 'ready' : 'loading')
    }
    const res = await fetchKeeperWebhooks(targetKeeper, ctrl.signal)
    if (
      !mountedRef.current
      || ctrl.signal.aborted
      || activeKeeperRef.current !== targetKeeper
      || !canManageRef.current
      || !isEpochCurrent(startEpoch)
    ) return
    if (res.ok) {
      setPayload(res.value)
      setState('ready')
      setErrorMsg(null)
      return
    }
    if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') return
    setPayload(null)
    if (res.error.status === 404) {
      setState('legacy')
      setErrorMsg(null)
    } else if (res.error.status === 403 || res.error.status === 401) {
      setState('forbidden')
      setErrorMsg(null)
    } else {
      setState('error')
      setErrorMsg(res.error.message)
    }
  }, [keeperName, canManage])

  useEffect(() => {
    submitGenRef.current += 1
    abortRef.current?.abort()
    closeKeyDrawer()
    setKeyBusy(false)
    setPayload(null)
    setErrorMsg(null)
    if (!canManage) {
      setState('idle')
      return
    }
    void load({ reset: true })
    return () => {
      abortRef.current?.abort()
    }
  }, [keeperName, canManage, load, closeKeyDrawer])

  useEffect(() => {
    if (activeKey === null) return
    const activeConn = payload?.connections.find((c) => keyTarget(keeperName, c) === activeKey)
    const canApproveActive = activeConn !== undefined
      && activeConn.canProvision
      && activeConn.enabled
      && activeConn.operatorAuthority
    if (!canApproveActive) {
      closeKeyDrawer()
    }
  }, [activeKey, payload, keeperName, closeKeyDrawer])

  if (!canManage) return null

  const canOpenWizard = props.canOpenWizard ?? canManageWorkspaceContent(authSession.value)
  const showQuickConnect = canOpenWizard && state !== 'forbidden' && state !== 'legacy'
  const connections = payload?.connections ?? []
  const unreadyCount = connections.filter((c) => c.credentialStatus !== 'ready').length

  const handleSubmitKey = async (conn: KeeperWebhookConnection, event: SyntheticEvent) => {
    event.preventDefault()
    if (keyBusy || activeKey !== keyTarget(keeperName, conn) || !conn.canProvision || !conn.enabled || !conn.operatorAuthority) return
    const validationErr = validateWebhookKey(conn.protocol, keyInput)
    if (validationErr !== null) {
      setKeyError(validationErr)
      return
    }
    const targetKeeper = keeperName
    const startEpoch = currentSessionEpoch()
    const gen = ++submitGenRef.current
    setKeyBusy(true)
    setKeyError(null)
    const isStillCurrent = () =>
      mountedRef.current
      && activeKeeperRef.current === targetKeeper
      && canManageRef.current
      && submitGenRef.current === gen
      && isEpochCurrent(startEpoch)
    try {
      const res = await provisionKeeperWebhookKey(targetKeeper, {
        installationId: conn.installationId,
        bindingId: conn.bindingId,
        expectedSourceRevision: conn.sourceRevision,
        key: keyInput,
      })
      if (!isStillCurrent()) return
      if (!res.ok) {
        if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') return
        setKeyError(res.error.message)
        if (res.error.kind === 'conflict_cas' || res.error.status === 409) {
          void load()
        }
        return
      }
      closeKeyDrawer()
      pushShellToast(`Keeper ${targetKeeper}의 Webhook "${conn.bindingId}" 서명 키를 승인했습니다.`, 'success')
      void load()
    } finally {
      if (mountedRef.current && submitGenRef.current === gen) setKeyBusy(false)
    }
  }

  return html`
    <section className="kp-card" data-testid="keeper-webhooks-card">
      <div className="kp-card-head">
        <h3 style=${{ display: 'inline-flex', alignItems: 'center', gap: 'var(--sp-1)' }}>
          <${Webhook} size=${16} aria-hidden="true" />
          Webhook 자격 증명
          ${state === 'ready' && connections.length > 0 && (unreadyCount === 0
            ? html`<span className="rack-wh-pill" data-tone="ok">준비됨 ${connections.length}</span>`
            : html`<span className="rack-wh-pill" data-tone="err">승인 필요 ${unreadyCount}</span>`)}
        </h3>
        <div style=${{ display: 'inline-flex', alignItems: 'center', gap: 'var(--sp-1)' }}>
          ${showQuickConnect && html`
            <a
              className="btn-primary"
              data-testid="keeper-webhooks-quick-connect"
              href=${`#${patchbayTriggersPath('wizard', null, keeperName)}`}
            >+ Webhook 연결</a>
          `}
          <${RefreshButton}
            targetLabel="Webhook 자격 증명"
            label="새로고침"
            reading=${state === 'loading'}
            onRefresh=${load}
          />
        </div>
      </div>

      ${state === 'loading' && payload === null && html`
        <div className="kp-empty" role="status">Webhook 연결 확인 중…</div>
      `}

      ${state === 'legacy' && html`
        <p className="kp-roster-sub kp-wrap-text" data-testid="keeper-webhooks-legacy">
          실행 중인 서버가 Keeper Webhook 조회 API를 아직 노출하지 않습니다. 서버 재시작 후 이 Keeper 전용 Webhook 승인 상태를 확인할 수 있습니다.
        </p>
      `}

      ${state === 'forbidden' && html`
        <p className="kp-roster-sub kp-wrap-text" data-testid="keeper-webhooks-forbidden">
          이 Keeper의 Webhook 자격 증명은 소유자만 조회하고 승인할 수 있습니다.
        </p>
      `}

      ${state === 'error' && errorMsg !== null && html`
        <div className="ap-error" role="alert">Webhook 연결 조회 실패: ${errorMsg}</div>
      `}

      ${state === 'ready' && payload !== null && !payload.complete && html`
        <div className="rack-wh-banner" data-tone="warn" role="status">
          일부 Add-on 선언 파일을 읽지 못해 누락된 Webhook 연결이 있을 수 있습니다.
        </div>
      `}

      ${state === 'ready' && connections.length === 0 && html`
        <p className="kp-roster-sub kp-wrap-text" data-testid="keeper-webhooks-empty">
          이 Keeper 전용으로 선언된 Webhook 연결이 아직 없습니다.
          ${showQuickConnect
            ? html`
                <a
                  href=${`#${patchbayTriggersPath('wizard', null, keeperName)}`}
                  style=${{ color: 'var(--info-fg)', textDecoration: 'underline', marginLeft: '4px', marginRight: '4px' }}
                >+ Webhook 연결</a>
                에서 이 Keeper를 수신자로 선택할 수 있습니다. 바로 연결로 만든 Webhook은 설치 모듈에 저장되며 Patchbay에서 관리합니다.
                <a href="#/lanes/addons" style=${{ color: 'var(--info-fg)', textDecoration: 'underline', marginLeft: '4px' }}>Add-ons</a>에서
                <span className="mono"> identity = { kind = "keeper", keeper = "${keeperName}" } </span>
                연결을 선언하면 이 목록에서 서명 키를 승인할 수 있습니다.
              `
            : html`
                관리자가 Add-ons에서
                <span className="mono"> identity = { kind = "keeper", keeper = "${keeperName}" } </span>
                연결을 선언하면 여기서 서명 키를 승인할 수 있습니다.
              `}
        </p>
      `}

      ${state === 'ready' && connections.length > 0 && html`
        <div className="rack-webhooks">
          <ul className="rack-wh-list" aria-label="Keeper Webhook 연결">
            ${connections.map((conn) => {
              const rowKey = `${conn.installationId}:${conn.bindingId}`
              const protoInfo = webhookGuide(conn.protocol, conn.direction)
              const prompt = webhookKeyPrompt(protoInfo.keyMode)
              const statusInfo = WEBHOOK_CREDENTIAL_STATUS_INFO[conn.credentialStatus]
              const isOpen = activeKey === keyTarget(keeperName, conn)
              const canApproveNow = conn.canProvision && conn.enabled && conn.operatorAuthority
              const keyValidation = keyInput !== '' ? validateWebhookKey(conn.protocol, keyInput) : null
              const fullUrl = conn.endpointPath !== null ? fullEndpointUrl(conn.endpointPath) : null
              return html`
                <li key=${rowKey} className="rack-wh-item" data-keeper-webhook=${rowKey} data-credential-status=${conn.credentialStatus}>
                  <div className="rack-wh-row-top">
                    <div className="rack-wh-row-title">
                      <span className="rack-wh-dir" data-direction=${conn.direction}>${conn.direction === 'inbound' ? '수신' : '발신'}</span>
                      <bdi className="mono">${conn.installationId} / ${conn.bindingId}</bdi>
                      <span className="rack-wh-port">${conn.direction === 'inbound' ? '출력' : '동작'} <bdi className="mono">${conn.port}</bdi></span>
                    </div>
                    <div className="rack-wh-row-badges">
                      <span className="rack-wh-chip" title=${protoInfo.providers.join(', ')}>
                        ${protocolShortLabel(conn.protocol)} · <span className="mono">${conn.protocol}</span>
                      </span>
                      <span className="rack-wh-pill" data-tone=${statusInfo.tone} title=${statusInfo.detail}>${statusInfo.label}</span>
                    </div>
                  </div>

                  <div className="rack-wh-meta">
                    ${fullUrl !== null && html`
                      <div className="rack-wh-meta-line">
                        <span className="rack-wh-meta-k">수신 URL</span>
                        <code className="mono rack-wh-code">POST ${fullUrl}</code>
                        <button type="button" className="btn-ghost rack-wh-mini" onClick=${() => void copyText('수신 URL', fullUrl)}>복사</button>
                      </div>
                    `}
                    ${conn.destination !== null && html`
                      <div className="rack-wh-meta-line">
                        <span className="rack-wh-meta-k">발신 대상</span>
                        <code className="mono rack-wh-code">${conn.destination}</code>
                      </div>
                    `}
                    <div className="rack-wh-meta-line">
                      <span className="rack-wh-meta-k">서명 규격</span>
                      <span>${protocolSignatureGuide(conn.protocol, conn.timestampToleranceSeconds, conn.direction)} · secret <bdi className="mono">${conn.secretName}</bdi></span>
                    </div>
                    <div className="rack-wh-meta-line">
                      <span className="rack-wh-meta-k">Patchbay</span>
                      <code className="mono rack-wh-code">${conn.patchbayJack}</code>
                    </div>
                    ${conn.credentialStatus !== 'ready' && html`
                      <div className="rack-wh-status-hint" data-tone=${statusInfo.tone}>${statusInfo.detail}</div>
                    `}
                  </div>

                  <div className="rack-wh-actions">
                    ${canApproveNow && html`
                      <button
                        type="button"
                        className=${conn.credentialStatus === 'ready' ? 'btn-ghost' : 'btn-primary'}
                        data-testid=${`keeper-webhook-approve-${rowKey}`}
                        disabled=${keyBusy}
                        onClick=${() => {
                          if (isOpen) closeKeyDrawer()
                          else {
                            setActiveKey(keyTarget(keeperName, conn))
                            setKeyInput('')
                            setKeyVisible(false)
                            setKeyGenerated(false)
                            setKeyError(null)
                          }
                        }}
                      >${isOpen ? '닫기' : conn.credentialStatus === 'ready' ? '키 교체' : '키 승인 · 설정'}</button>
                    `}
                    <a
                      className="btn-ghost"
                      href=${'#' + addonSettingsPath(conn.installationId)}
                    >선언 보기</a>
                    ${canAccessAdmin(authSession.value) && html`<a className="btn-ghost"
                      href=${'#' + connectorTimelinePath({ kind: 'webhook', installation: conn.installationId, binding: conn.bindingId })}
                      aria-label=${conn.installationId + ' / ' + conn.bindingId + ' 활동'}>활동 보기</a>`}
                  </div>

                  ${isOpen && canApproveNow && html`
                    <form
                      className="rack-wh-key-drawer"
                      data-testid=${`keeper-webhook-form-${rowKey}`}
                      onSubmit=${(event: SyntheticEvent) => void handleSubmitKey(conn, event)}
                    >
                      <div className="rack-wh-key-head">
                        <strong>${conn.bindingId} 서명 키 승인 (Write-only)</strong>
                        <span className="rack-wh-key-note">현재 선언 리비전(${conn.sourceRevision.slice(0, 12)})에 대해 승인됩니다.</span>
                      </div>
                      <div className="rack-wh-key-note">${protoInfo.keyHint}</div>
                      <div className="rack-wh-key-row">
                        <input
                          type=${keyVisible ? 'text' : 'password'}
                          className="mono"
                          autoComplete="off"
                          spellCheck=${false}
                          aria-label=${`${conn.bindingId} 서명 키`}
                          placeholder=${protoInfo.keyPlaceholder}
                          value=${keyInput}
                          disabled=${keyBusy}
                          onInput=${(event: SyntheticEvent) => {
                            setKeyInput((event.currentTarget as HTMLInputElement).value)
                            setKeyGenerated(false)
                            setKeyError(null)
                          }}
                        />
                        <button type="button" className="btn-ghost" disabled=${keyBusy} onClick=${() => setKeyVisible((v) => !v)}>
                          ${keyVisible ? '숨기기' : '보기'}
                        </button>
                        ${prompt.action && html`<button
                          type="button"
                          className="btn-ghost"
                          disabled=${keyBusy}
                          onClick=${() => {
                            const generated = generateWebhookKey(conn.protocol)
                            setKeyInput(generated)
                            setKeyVisible(true)
                            setKeyGenerated(true)
                            setKeyError(null)
                          }}
                        >${prompt.action}</button>`}
                        ${keyInput !== '' && html`
                          <button type="button" className="btn-ghost" disabled=${keyBusy} onClick=${() => void copyText('서명 키', keyInput)}>
                            키 복사
                          </button>
                        `}
                      </div>
                      ${keyGenerated && html`
                        <div className="rack-wh-key-note">${prompt.hint}</div>
                      `}
                      ${keyValidation !== null && html`<div className="rack-reason">${keyValidation}</div>`}
                      ${keyError !== null && html`<div className="ap-error" role="alert">${keyError}</div>`}
                      <div className="rack-wh-key-foot">
                        <button type="button" className="btn-ghost" disabled=${keyBusy} onClick=${closeKeyDrawer}>취소</button>
                        <button
                          type="submit"
                          className="btn-primary"
                          data-testid=${`keeper-webhook-submit-${rowKey}`}
                          disabled=${keyBusy || keyInput === '' || keyValidation !== null}
                        >${keyBusy ? '승인 중...' : '키 저장 및 승인'}</button>
                      </div>
                    </form>
                  `}
                </li>
              `
            })}
          </ul>
        </div>
      `}
    </section>
  `
}

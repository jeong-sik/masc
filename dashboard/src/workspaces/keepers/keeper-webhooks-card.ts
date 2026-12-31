/**
 * Keeper Config → 웹훅 카드.
 *
 * Reads `GET /api/v1/keepers/:keeper/webhooks` (status only, never key bytes)
 * and lets the Keeper's private owner (owner for Person Keepers, Admin session
 * for Operator Keepers) approve or rotate signing keys via
 * `POST /api/v1/keepers/:keeper/webhook-credentials`.
 */

import '../../styles/features/addon-rack.css'
import { html } from '../../lib/html'
import { useCallback, useEffect, useRef, useState } from 'react'
import { Webhook } from 'lucide-react'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { authSession, canAccessAdmin, canManageWorkspaceContent, currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { addonSettingsPath, connectorTimelinePath, patchbayTriggersPath } from '../../routes/paths'
import { copyWithToast } from '../../shell/copy-with-toast'
import { pushShellToast } from '../../shell/shell-state'
import {
  fetchKeeperWebhooks,
  fullEndpointUrl,
  protocolShortLabel,
  protocolSignatureGuide,
  provisionKeeperWebhookKey,
  WEBHOOK_CREDENTIAL_STATUS_INFO,
  webhookGuide,
  webhookSelectionKey,
  type KeeperWebhookConnection,
  type KeeperWebhooksPayload,
  type WebhookKey,
} from '../runtime/addon-webhooks'
import { contextLabel } from '../runtime/webhook-turn-context'
import { WebhookKeyDrawer } from '../runtime/webhook-key-drawer'

export interface KeeperWebhooksCardProps {
  readonly keeperName: string
  readonly canManage: boolean
  readonly canOpenWizard?: boolean
}

function keyTarget(keeper: string, conn: KeeperWebhookConnection) {
  return JSON.stringify([keeper, webhookSelectionKey(conn), conn.bindingId])
}

export function KeeperWebhooksCard(props: KeeperWebhooksCardProps) {
  const { keeperName, canManage } = props
  const epoch = sessionEpoch.value
  const [payload, setPayload] = useState<KeeperWebhooksPayload | null>(null)
  const [state, setState] = useState<'idle' | 'loading' | 'ready' | 'forbidden' | 'error'>('idle')
  const [errorMsg, setErrorMsg] = useState<string | null>(null)

  const [activeKey, setActiveKey] = useState<string | null>(null)
  const [keyBusy, setKeyBusy] = useState(false)

  const abortRef = useRef<AbortController | null>(null)
  const mountedRef = useRef(true)
  const activeKeeperRef = useRef(keeperName)
  const canManageRef = useRef(canManage)
  activeKeeperRef.current = keeperName
  canManageRef.current = canManage

  const closeKeyDrawer = useCallback(() => {
    setActiveKey(null)
  }, [])

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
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
    if (res.error.status === 403 || res.error.status === 401) {
      setState('forbidden')
      setErrorMsg(null)
    } else {
      setState('error')
      setErrorMsg(res.error.message)
    }
  }, [keeperName, canManage])

  useEffect(() => {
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
  }, [keeperName, canManage, epoch, load, closeKeyDrawer])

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
  const showQuickConnect = canOpenWizard && state !== 'forbidden'
  const connections = payload?.connections ?? []
  const unreadyCount = connections.filter((c) => c.credentialStatus !== 'ready').length

  return html`
    <section className="kp-card" data-testid="keeper-webhooks-card">
      <div className="kp-card-head">
        <h3 style=${{ display: 'inline-flex', alignItems: 'center', gap: 'var(--sp-1)' }}>
          <${Webhook} size=${16} aria-hidden="true" />
          웹훅
          ${state === 'ready' && connections.length > 0 && (unreadyCount === 0
            ? html`<span className="rack-wh-pill" data-tone="ok">준비됨 ${connections.length}</span>`
            : html`<span className="rack-wh-pill" data-tone="err">승인 필요 ${unreadyCount}</span>`)}
        </h3>
        <div style=${{ display: 'inline-flex', alignItems: 'center', gap: 'var(--sp-1)' }}>
          ${showQuickConnect && html`
            <a
              className="btn-ghost"
              data-testid="keeper-webhooks-quick-connect"
              href=${`#${patchbayTriggersPath('wizard', null, keeperName)}`}
            >웹훅 연결하기 →</a>
          `}
          <${RefreshButton}
            targetLabel="웹훅"
            label="새로고침"
            reading=${state === 'loading'}
            onRefresh=${load}
          />
        </div>
      </div>

      ${state === 'loading' && payload === null && html`
        <div className="kp-empty" role="status">웹훅 연결 확인 중…</div>
      `}

      ${state === 'forbidden' && html`
        <p className="kp-roster-sub kp-wrap-text" data-testid="keeper-webhooks-forbidden">
          이 Keeper의 웹훅 서명 키는 소유자만 조회하고 승인할 수 있습니다.
        </p>
      `}

      ${state === 'error' && errorMsg !== null && html`
        <div className="ap-error" role="alert">웹훅 연결 조회 실패: ${errorMsg}</div>
      `}

      ${state === 'ready' && payload !== null && !payload.complete && html`
        <div className="rack-wh-banner" data-tone="warn" role="status">
          일부 Add-on 선언 파일을 읽지 못해 누락된 웹훅 연결이 있을 수 있습니다.
        </div>
      `}

      ${state === 'ready' && connections.length === 0 && html`
        <p className="kp-roster-sub kp-wrap-text" data-testid="keeper-webhooks-empty">
          이 Keeper의 키를 쓰는 웹훅이 아직 없습니다.
          ${showQuickConnect
            ? html` 나머지 웹훅은 <a href=${`#${patchbayTriggersPath('webhooks')}`}>웹훅 목록</a>에 있습니다.`
            : ' 관리자가 만들면 여기서 키를 승인합니다.'}
        </p>
      `}

      ${state === 'ready' && connections.length > 0 && html`
        <div className="rack-webhooks">
          <ul className="rack-wh-list" aria-label="Keeper 웹훅 연결">
            ${connections.map((conn) => {
              const rowKey = `${conn.installationId}:${conn.bindingId}`
              const protoInfo = webhookGuide(conn.protocol, conn.direction)
              const statusInfo = WEBHOOK_CREDENTIAL_STATUS_INFO[conn.credentialStatus]
              const target = keyTarget(keeperName, conn)
              const isOpen = activeKey === target
              const canApproveNow = conn.canProvision && conn.enabled && conn.operatorAuthority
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
                        <button type="button" className="btn-ghost rack-wh-mini" onClick=${() => void copyWithToast('수신 URL', fullUrl)}>복사</button>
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
                    ${conn.turnContext && html`
                      <div className="rack-wh-meta-line">
                        <span className="rack-wh-meta-k">Keeper 입력</span>
                        <code className="mono rack-wh-code">${contextLabel(conn.turnContext)}</code>
                      </div>
                    `}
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
                          else setActiveKey(target)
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
                    <${WebhookKeyDrawer}
                      key=${JSON.stringify([epoch, target])}
                      bindingId=${conn.bindingId}
                      protocol=${conn.protocol}
                      direction=${conn.direction}
                      title=${`${conn.bindingId} 서명 키 승인 (Write-only)`}
                      subtitle=${`현재 선언 리비전(${conn.sourceRevision.slice(0, 12)})에 대해 승인됩니다.`}
                      submitLabel="키 저장 및 승인"
                      submittingLabel="승인 중..."
                      testIds=${{
                        form: `keeper-webhook-form-${rowKey}`,
                        generate: `keeper-webhook-generate-${rowKey}`,
                        submit: `keeper-webhook-submit-${rowKey}`,
                      }}
                      onProvision=${(key: WebhookKey) =>
                        provisionKeeperWebhookKey(keeperName, {
                          installationId: conn.installationId,
                          bindingId: conn.bindingId,
                          expectedSourceRevision: conn.sourceRevision,
                          key,
                        })
                      }
                      onProvisioned=${() => {
                        closeKeyDrawer()
                        pushShellToast(`Keeper ${keeperName}의 Webhook "${conn.bindingId}" 서명 키를 승인했습니다.`, 'success')
                        void load()
                      }}
                      onConflict=${() => { void load() }}
                      onBusyChange=${setKeyBusy}
                      onClose=${closeKeyDrawer}
                    />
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

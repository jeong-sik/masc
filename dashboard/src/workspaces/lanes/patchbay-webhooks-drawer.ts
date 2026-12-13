/**
 * Patchbay inline Webhook Connector Drawer (`#/lanes?view=patchbay`).
 *
 * Lets operators inspect, create, edit, and provision all 9 Webhook protocols
 * and multi-port Patchbay jacks directly inside Patchbay without leaving the
 * wiring canvas.
 */

import { html } from '../../lib/html'
import { useCallback, useEffect, useRef, useState, type SyntheticEvent } from 'react'
import { Plus, RefreshCw, Webhook, X } from 'lucide-react'
import { apiGet, apiMutate } from '../../core'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { pushShellToast } from '../../shell/shell-state'
import { expectWireRecord } from '../../lib/wire-decode'
import {
  decodeDeclarationDocument,
  decodeDeclarationReceipt,
  type DeclarationDocument,
  type DeclarationReceipt,
} from '../runtime/addon-declaration'
import {
  requestEditedText,
  type DeclarationEditChange,
} from '../runtime/addon-inputs'
import {
  isSafeWebhookComponent,
  WEBHOOK_PROTOCOL_INFO,
  WEBHOOK_PROTOCOLS,
  type WebhookDeclarationInventory,
} from '../runtime/addon-webhooks'
import { AddonWebhooksPanel } from '../runtime/addon-webhooks-panel'

const DECLARATION_PATH = '/api/v1/lane-addons/declaration'
const CATALOG_PATH = '/api/v1/lane-addons/package-catalog'

export interface PatchbayWebhooksDrawerProps {
  readonly open: boolean
  readonly declarations: readonly WebhookDeclarationInventory[]
  readonly loading: boolean
  readonly error: string | null
  readonly selectedInstallationId: string | null
  readonly onSelectInstallation: (installationId: string) => void
  readonly onClose: () => void
  readonly onRefreshAll: () => void
}

function tomlBasicString(value: string): string {
  return JSON.stringify(value)
}

function buildWebhookDeclarationToml(input: {
  readonly id: string
  readonly runId: string
  readonly manifestPath: string
}): string {
  return [
    `id = ${tomlBasicString(input.id.trim())}`,
    `run_id = ${tomlBasicString(input.runId.trim() || 'default')}`,
    `manifest_path = ${tomlBasicString(input.manifestPath.trim())}`,
    'enabled = true',
    'operator_authority = true',
    '',
    '[binding]',
    'sources = []',
    '',
  ].join('\n')
}

function extractCatalogWebhookManifest(raw: unknown): string | null {
  try {
    const rec = expectWireRecord(raw, `GET ${CATALOG_PATH}`)
    if (!Array.isArray(rec.entries)) return null
    for (const entry of rec.entries) {
      if (
        typeof entry === 'object'
        && entry !== null
        && (entry as Record<string, unknown>).kind === 'package'
        && (entry as Record<string, unknown>).id === 'webhook'
        && typeof (entry as Record<string, unknown>).manifest_path === 'string'
      ) {
        return (entry as Record<string, unknown>).manifest_path as string
      }
    }
    return null
  } catch {
    return null
  }
}

export function PatchbayWebhooksDrawer(props: PatchbayWebhooksDrawerProps) {
  const { open, declarations, selectedInstallationId, onSelectInstallation, onClose, onRefreshAll } = props

  const webhookDecls = declarations.filter((d) => d.packageId === 'webhook' || d.bindings.length > 0)
  const visibleDecls = webhookDecls.length > 0 ? webhookDecls : declarations
  const picked = visibleDecls.find((d) => d.installationId === selectedInstallationId) ?? visibleDecls[0] ?? null

  const [doc, setDoc] = useState<DeclarationDocument | null>(null)
  const [docBusy, setDocBusy] = useState(false)
  const [docError, setDocError] = useState<string | null>(null)
  const [editError, setEditError] = useState<string | null>(null)

  const [createOpen, setCreateOpen] = useState(false)
  const [createId, setCreateId] = useState('')
  const [createRunId, setCreateRunId] = useState('default')
  const [createManifest, setCreateManifest] = useState('')
  const [createBusy, setCreateBusy] = useState(false)
  const [createError, setCreateError] = useState<string | null>(null)

  const mountedRef = useRef(true)
  const docAbortRef = useRef<AbortController | null>(null)
  const activeSourcePathRef = useRef<string | null>(null)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      docAbortRef.current?.abort()
    }
  }, [])

  // Close drawer on Escape when open.
  useEffect(() => {
    if (!open) return
    const onKey = (event: KeyboardEvent) => {
      if (event.key === 'Escape' && !event.isComposing) {
        event.preventDefault()
        onClose()
      }
    }
    document.addEventListener('keydown', onKey)
    return () => document.removeEventListener('keydown', onKey)
  }, [open, onClose])

  // Discover webhook package manifest_path for quick creation.
  useEffect(() => {
    if (!open || !createOpen) return
    const existing = declarations.find((d) => d.packageId === 'webhook' && d.manifestPath !== null)?.manifestPath ?? null
    if (existing !== null) {
      setCreateManifest((cur) => cur || existing)
      return
    }
    const ctrl = new AbortController()
    const startEpoch = currentSessionEpoch()
    void apiGet<string | null>(CATALOG_PATH, {
      signal: ctrl.signal,
      decode: extractCatalogWebhookManifest,
    }).then((res) => {
      if (!mountedRef.current || ctrl.signal.aborted || !isEpochCurrent(startEpoch)) return
      if (res.ok && res.value !== null) {
        setCreateManifest((cur) => cur || res.value!)
      }
    })
    return () => ctrl.abort()
  }, [open, createOpen, declarations])

  const loadDocument = useCallback(async (sourcePath: string) => {
    docAbortRef.current?.abort()
    const ctrl = new AbortController()
    docAbortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    setDocBusy(true)
    setDocError(null)
    const res = await apiGet<DeclarationDocument>(
      `${DECLARATION_PATH}?source_path=${encodeURIComponent(sourcePath)}`,
      {
        signal: ctrl.signal,
        decode: (raw) => decodeDeclarationDocument(raw, `GET ${DECLARATION_PATH}`),
      },
    )
    if (!mountedRef.current || ctrl.signal.aborted || !isEpochCurrent(startEpoch)) return
    setDocBusy(false)
    if (res.ok) {
      setDoc(res.value)
      setDocError(null)
    } else if (res.error.kind !== 'aborted' && res.error.kind !== 'epoch_stale') {
      setDoc(null)
      setDocError(res.error.message)
    }
  }, [])

  const pickedSourcePath = picked?.sourcePath ?? null
  const pickedRevision = picked?.sourceRevision ?? null
  activeSourcePathRef.current = pickedSourcePath

  useEffect(() => {
    setEditError(null)
    if (!open || pickedSourcePath === null) {
      setDoc(null)
      setDocError(null)
      return
    }
    void loadDocument(pickedSourcePath)
  }, [open, pickedSourcePath, pickedRevision, loadDocument])

  if (!open) return null

  const handleEditDeclaration = async (change: DeclarationEditChange): Promise<boolean> => {
    if (picked === null) return false
    const targetPath = picked.sourcePath
    const startEpoch = currentSessionEpoch()
    const stillActive = () =>
      mountedRef.current && isEpochCurrent(startEpoch) && activeSourcePathRef.current === targetPath
    setEditError(null)
    let current = doc
    if (current === null || current.sourcePath !== targetPath) {
      const readRes = await apiGet<DeclarationDocument>(
        `${DECLARATION_PATH}?source_path=${encodeURIComponent(targetPath)}`,
        { decode: (raw) => decodeDeclarationDocument(raw, `GET ${DECLARATION_PATH}`) },
      )
      if (!stillActive()) return false
      if (!readRes.ok) {
        setDocError(readRes.error.message)
        return false
      }
      current = readRes.value
      setDoc(current)
      setDocError(null)
    }
    const edited = await requestEditedText(current.sourceText, change)
    if (!stillActive()) return false
    if (!edited.ok) {
      if (!edited.error.stale) setEditError(edited.error.message)
      return false
    }
    const saved = await apiMutate<DeclarationReceipt>('POST', DECLARATION_PATH, {
      mode: 'save',
      file_name: current.fileName,
      source_text: edited.value,
      expected_source_revision: current.sourceRevision,
    }, { decode: decodeDeclarationReceipt })
    if (!stillActive()) return false
    if (!saved.ok) {
      setEditError(saved.error.message)
      return false
    }
    setDoc(saved.value.document)
    setDocError(null)
    setEditError(null)
    pushShellToast('Webhook 선언을 저장했습니다. Patchbay 잭을 동기화합니다.', 'success')
    onRefreshAll()
    return true
  }

  const handleCreateInstallation = async (event: SyntheticEvent) => {
    event.preventDefault()
    if (createBusy) return
    const id = createId.trim()
    const runId = createRunId.trim() || 'default'
    const manifestPath = createManifest.trim()
    if (!isSafeWebhookComponent(id) || id.includes('.')) {
      setCreateError('설치 ID는 영문·숫자·_- 만 사용할 수 있습니다 (예: webhook-ops).')
      return
    }
    if (!isSafeWebhookComponent(runId) || runId.includes('.')) {
      setCreateError('run_id는 영문·숫자·_- 만 사용할 수 있습니다 (예: default).')
      return
    }
    if (manifestPath === '') {
      setCreateError('webhook 패키지의 manifest_path (lane.toml 경로)를 입력해 주세요.')
      return
    }
    setCreateBusy(true)
    setCreateError(null)
    try {
      const startEpoch = currentSessionEpoch()
      const fileName = `${id}.toml`
      const sourceText = buildWebhookDeclarationToml({ id, runId, manifestPath })
      const res = await apiMutate<DeclarationReceipt>('POST', DECLARATION_PATH, {
        mode: 'create',
        file_name: fileName,
        source_text: sourceText,
      }, { decode: decodeDeclarationReceipt })
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      if (!res.ok) {
        setCreateError(res.error.message)
        return
      }
      setCreateOpen(false)
      setCreateId('')
      setCreateError(null)
      onSelectInstallation(id)
      pushShellToast(`새 Webhook 설치 "${id}" 를 만들었습니다.`, 'success')
      onRefreshAll()
    } finally {
      setCreateBusy(false)
    }
  }

  const lockedReason = docBusy
    ? '선언 문서를 읽는 중입니다...'
    : docError !== null
      ? `선언 읽기 실패: ${docError}`
      : null

  return html`
    <section
      className="pb-wh-drawer"
      role="region"
      aria-label="Patchbay Webhook 커넥터 관리"
      data-testid="patchbay-webhooks-drawer"
    >
      <div className="pb-wh-drawer-head">
        <div className="pb-wh-drawer-title-group">
          <${Webhook} size=${18} aria-hidden="true" />
          <h3>Patchbay Webhook 커넥터</h3>
          <span className="pb-wh-drawer-sub">
            모든 외부 Webhook 수신 → Patchbay 잭 연결 → Keeper·그룹·외부 발신까지 한 화면에서 구성
          </span>
        </div>
        <div className="pb-wh-drawer-head-actions">
          <a className="pb-btn pb-btn--sm pb-btn--quiet" href="#/keepers?view=connectors">
            수발신 로그 보기
          </a>
          <button
            type="button"
            className="pb-btn pb-btn--sm pb-btn--quiet"
            disabled=${props.loading}
            onClick=${onRefreshAll}
            title="Webhook 목록과 Patchbay 잭 새로고침"
          >
            <${RefreshCw} size=${14} aria-hidden="true" /> 새로고침
          </button>
          <button
            type="button"
            className="pb-btn pb-btn--sm pb-btn--quiet"
            data-testid="pb-webhooks-drawer-close"
            onClick=${onClose}
            aria-label="Webhook 서랍 닫기"
          >
            <${X} size=${15} aria-hidden="true" /> 닫기
          </button>
        </div>
      </div>

      <div className="pb-wh-protocol-strip" aria-label="지원 Webhook 프로토콜">
        <span className="pb-wh-strip-label">지원 프로토콜 9종</span>
        ${WEBHOOK_PROTOCOLS.map((proto) => {
          const info = WEBHOOK_PROTOCOL_INFO[proto]
          return html`
            <span
              key=${proto}
              className="pb-wh-proto-chip"
              title=${`${info.optionLabel} · ${info.headerSpec}`}
            >
              ${info.shortLabel}
            </span>
          `
        })}
      </div>

      <div className="pb-wh-tabs-bar">
        <div className="pb-wh-tabs" role="tablist" aria-label="설치된 Webhook 모듈">
          ${visibleDecls.map((decl) => {
            const active = picked?.installationId === decl.installationId
            const unready = decl.bindings.filter((b) => b.credentialStatus !== 'ready').length
            const tone = !decl.operatorAuthority ? 'warn' : unready > 0 ? 'err' : decl.bindings.length > 0 ? 'ok' : 'idle'
            return html`
              <button
                key=${decl.installationId}
                type="button"
                role="tab"
                aria-selected=${active}
                className="pb-wh-tab"
                data-active=${active ? 'true' : 'false'}
                data-testid=${`pb-wh-tab-${decl.installationId}`}
                onClick=${() => {
                  setCreateOpen(false)
                  onSelectInstallation(decl.installationId)
                }}
              >
                <span className="pb-wh-tab-dot" data-tone=${tone} aria-hidden="true"></span>
                <span className="mono">${decl.installationId}</span>
                <small>${decl.runId} · ${decl.bindings.length}개</small>
              </button>
            `
          })}
        </div>
        <button
          type="button"
          className="pb-btn pb-btn--sm pb-btn--quiet"
          data-testid="pb-wh-create-open"
          onClick=${() => {
            setCreateOpen((v) => !v)
            setCreateError(null)
          }}
        >
          <${Plus} size=${14} aria-hidden="true" />
          ${createOpen ? '생성 취소' : '새 Webhook 설치'}
        </button>
      </div>

      ${createOpen && html`
        <form
          className="pb-wh-create-form"
          data-testid="pb-wh-create-form"
          onSubmit=${(event: SyntheticEvent) => void handleCreateInstallation(event)}
        >
          <div className="pb-wh-create-grid">
            <label>
              <span>설치 ID (파일명 & Patchbay 이름)</span>
              <input
                type="text"
                className="mono"
                value=${createId}
                placeholder="예: webhooks-main"
                disabled=${createBusy}
                onInput=${(event: SyntheticEvent) => setCreateId((event.currentTarget as HTMLInputElement).value)}
              />
            </label>
            <label>
              <span>Run ID</span>
              <input
                type="text"
                className="mono"
                value=${createRunId}
                placeholder="예: default"
                disabled=${createBusy}
                onInput=${(event: SyntheticEvent) => setCreateRunId((event.currentTarget as HTMLInputElement).value)}
              />
            </label>
            <label className="pb-wh-create-wide">
              <span>Webhook 패키지 매니페스트 경로 (manifest_path)</span>
              <input
                type="text"
                className="mono"
                value=${createManifest}
                placeholder="예: ../../packages/webhook-0.1.0/lane.toml"
                disabled=${createBusy}
                onInput=${(event: SyntheticEvent) => setCreateManifest((event.currentTarget as HTMLInputElement).value)}
              />
            </label>
          </div>
          ${createError !== null && html`<div className="ap-error" role="alert">${createError}</div>`}
          <div className="pb-wh-create-foot">
            <span className="rack-wh-key-note">
              <code className="mono">operator_authority = true</code> 가 자동 설정되어 바로 프로토콜 연결과 키 저장이 가능합니다.
            </span>
            <button type="submit" className="pb-btn pb-btn--sm pb-btn--primary" data-testid="pb-wh-create-submit" disabled=${createBusy}>
              ${createBusy ? '생성 중...' : '설치 만들기'}
            </button>
          </div>
        </form>
      `}

      ${props.error !== null && html`
        <div className="ap-error" role="alert">Webhook 목록을 불러오지 못했습니다: ${props.error}</div>
      `}

      ${!props.loading && visibleDecls.length === 0 && !createOpen && html`
        <div className="pb-wh-empty" data-testid="pb-wh-drawer-empty">
          설치된 Webhook 모듈이 없습니다. 오른쪽 위 <strong>+ 새 Webhook 설치</strong>를 눌러 첫 Webhook 모듈을 만들면 즉시 Patchbay 잭이 열립니다.
        </div>
      `}

      ${picked !== null && html`
        <div className="pb-wh-drawer-body">
          ${docError !== null && html`<div className="ap-error" role="alert">${docError}</div>`}
          ${editError !== null && html`<div className="ap-error" role="alert">${editError}</div>`}
          <${AddonWebhooksPanel}
            key=${picked.installationId}
            fileName=${picked.fileName}
            installationId=${picked.installationId}
            runId=${picked.runId}
            ports=${doc?.webhookPorts ?? null}
            inventory=${picked}
            inventoryState=${props.error !== null ? 'error' : 'ready'}
            inventoryError=${props.error}
            lockedReason=${lockedReason}
            hidePatchbayLink=${true}
            onEditDeclaration=${handleEditDeclaration}
            onRefreshInventory=${onRefreshAll}
            onCredentialProvisioned=${onRefreshAll}
          />
        </div>
      `}
    </section>
  `
}

import { useId, useLayoutEffect, useState } from 'react'
import { authSession, canManageWorkspaceContent } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { isJsonRecord } from '../../lib/wire-decode'
import { callOperator, currentAdmin } from './addon-operator'
import {
  buildModelIdentityIndex, buildModelLabelIndex, type ModelIdentityIndex, type ModelLabelIndex,
} from './addon-role-plan'
import { readFrame, type ReadFrame } from './addon-workshop-frames'
import { DraftComparison } from './addon-workshop-comparison'
import { decodeEvidence, type CheckPointer, type Evidence } from './addon-workshop-evidence'
import type { QuestionTarget } from './addon-workshop-request'
import { ModelVotes } from './addon-workshop-votes'
import {
  isServingWorker, loadRuntimeResolved, RUNTIME_RESOLVED_KEY, RUNTIME_RESOLVED_NOTICES,
  RUNTIME_RESOLVED_TTL_MS, type RuntimeResolvedPayload,
} from './types'
import './addon-workshop-checks.css'

interface Props {
  readonly target: QuestionTarget
  readonly run: string
  readonly checks: CheckPointer
}

interface LoadedEvidence {
  readonly evidence: Evidence
  readonly identities: ModelIdentityIndex
  readonly labels: ModelLabelIndex
}

type Failure = 'stale' | 'invalid' | 'large' | 'unavailable'
const messages: Record<Failure, string> = {
  stale: '새 검사 결과가 도착했어요. 진행 상황을 새로 읽어 주세요.',
  invalid: '결과와 검수 대상을 대조하지 못했어요. 최신 기록을 확인해 주세요.',
  large: '한 번에 읽을 수 있는 분량을 넘었습니다. 담당자에게 작업 기록을 요청하세요.',
  unavailable: '상세 기록을 불러오지 못했습니다. 플러그인 연결과 관리자 권한을 확인하세요.',
}

async function load(
  { target, run, checks }: Props,
  signal: AbortSignal,
  reason: 'mount' | 'manual',
): Promise<LoadedEvidence | Failure> {
  const { instance, epoch } = target
  const address = { instance_id: instance.instance_id, expected_incarnation: instance.incarnation }
  const [response, resolved] = await Promise.all([
    callOperator(epoch, signal, address, { mode: 'invoke', arguments: {
      tool: 'workshop_checks_v1', arguments: { operation: 'inspect', run, expected_revision: checks.revision },
    } }),
    resourceCache.fetch<RuntimeResolvedPayload>(RUNTIME_RESOLVED_KEY, loadRuntimeResolved, {
      ttlMs: RUNTIME_RESOLVED_TTL_MS,
      topics: RUNTIME_RESOLVED_NOTICES,
      reason,
    }),
  ])
  if (!response || !isJsonRecord(response.result)) return 'unavailable'
  if (response.status === 'failed_before_effect') {
    if (response.result.code === 'stale_checks') return 'stale'
    if (response.result.code === 'checks_too_large') return 'large'
  }
  if (response.status !== 'confirmed') return 'unavailable'
  if (resolved.kind !== 'value' || !resolved.data.review_model_catalog) return 'unavailable'
  const identities = buildModelIdentityIndex(resolved.data.review_model_catalog.families, resolved.data.runtimes)
  const labels = buildModelLabelIndex(resolved.data.runtimes)
  const evidence = decodeEvidence(response.result, run, checks, identities)
  return evidence ? { evidence, identities, labels } : 'invalid'
}

type Page = 'draft' | 'models'
function useSelections() {
  const [scene, selectScene] = useState<string | null>(null)
  const [panel, selectPanel] = useState<string | null>(null)
  return { scene, selectScene, panel, selectPanel }
}
type Selections = ReturnType<typeof useSelections>

export function WorkshopResults({ result, page, choose, selections, frames, identities, labels }: {
  frames?: ReadFrame
  result: Evidence; page: Page; choose: (p: Page) => void; selections?: Selections
  identities?: ModelIdentityIndex; labels?: ModelLabelIndex
}) {
  const local = useSelections()
  const { scene, selectScene, panel, selectPanel } = selections ?? local
  const draft = result.phase !== 'history' || !!result.scan
  const models = result.panels.length > 0 || result.panels_unavailable
  const showingDraft = draft && (!models || page === 'draft')
  return html`
    <div className="wc-results">
      ${draft && models && html`<div className="lw-switch" role="group" aria-label="검사 종류">
        <button type="button" aria-pressed=${showingDraft} onClick=${() => choose('draft')}>
          ${result.scan?.previous ? '수정 전후' : '사전 검사'}
        </button>
        <button type="button" aria-pressed=${!showingDraft} onClick=${() => choose('models')}>모델별 판정</button>
      </div>`}
      ${showingDraft
        ? html`<${DraftComparison} frames=${frames} result=${result} selected=${scene} select=${selectScene} />`
        : html`<${ModelVotes} result=${result} selected=${panel} select=${selectPanel} identities=${identities} labels=${labels} />`}
    </div>
  `
}

function Read(props: Props & { page: Page; choose: (p: Page) => void; selections: Selections }) {
  const [result, setResult] = useState<LoadedEvidence | Failure | null>(null)
  const [retry, setRetry] = useState(0)
  const { epoch } = props.target
  // The parent key includes the complete target and evidence version. A slow
  // response can never replace a newer inspection or another account's view.
  useLayoutEffect(() => {
    const controller = new AbortController()
    const finish = (value: LoadedEvidence | Failure) => {
      if (!controller.signal.aborted && currentAdmin(epoch)) setResult(value)
    }
    void load(props, controller.signal, retry > 0 ? 'manual' : 'mount').then(finish, () => finish('unavailable'))
    return () => controller.abort()
  }, [epoch, retry])
  if (!result) return html`<p role="status">검사 기록을 읽고 있어요…</p>`
  if (typeof result === 'string') return html`<div className="wc-error">
    <p role="alert" className="lw-warning">${messages[result]}</p>
    <button type="button" className="btn-ghost" onClick=${() => {
      if (!currentAdmin(epoch)) return
      if (result === 'stale' || result === 'invalid') props.target.refresh()
      setResult(null)
      setRetry(n => n + 1)
    }}>다시 읽기</button>
  </div>`
  return html`<${WorkshopResults} result=${result.evidence} page=${props.page} choose=${props.choose} selections=${props.selections}
    frames=${readFrame(props.target, props.run, props.checks)} identities=${result.identities} labels=${result.labels} />`
}

function Disclosure(props: Props) {
  const [open, setOpen] = useState(false)
  const [page, choose] = useState<Page>(props.checks.draft ? 'draft' : 'models')
  // Only the run's chosen IDs survive a refresh. The data stays in the versioned read below.
  const selections = useSelections()
  const id = useId()
  const { checks } = props
  const title = checks.draft && checks.models ? '사전 검사와 모델별 판정' : checks.draft ? '사전 검사 결과' : '모델별 판정'
  return html`<div className="wc-shell">
    <button type="button" className="wc-toggle" aria-expanded=${open} aria-controls=${id} onClick=${() => setOpen(!open)}>
      <b>${title}</b><span aria-hidden="true">${open ? '접기 ↑' : '보기 ↓'}</span>
    </button>
    <div id=${id} hidden=${!open}>
      ${open && html`<${Read} key=${JSON.stringify([checks.revision, checks.draft, checks.models])}
        ...${props} page=${page} choose=${choose} selections=${selections} />`}
    </div>
  </div>`
}

export function WorkshopChecks(props: Props) {
  const { epoch, instance } = props.target
  if (!isServingWorker(instance) || !canManageWorkspaceContent(authSession.value) || !currentAdmin(epoch)) return null
  const key = JSON.stringify([epoch, instance.instance_id, instance.incarnation, instance.run_id, props.run])
  return html`<${Disclosure} key=${key} ...${props} />`
}

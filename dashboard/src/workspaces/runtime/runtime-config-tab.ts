import { html } from '../../lib/html'
import { useEffect, useRef, useState, type SyntheticEvent } from 'react'
import {
  fetchRuntimeTomlConfig,
  previewRuntimeTomlConfig,
  RuntimeTomlRevisionConflict,
  RuntimeTomlSaveRejected,
  saveRuntimeTomlConfig,
  type RuntimeConfigPreview,
  type RuntimeTomlCurrentSource,
} from '../../api/dashboard-runtime'
import { languageTagOfPath } from '../../components/common/source-payload'
import { UnifiedDiffView } from '../../components/common/unified-diff'
import { SegmentedControl } from '../../components/primitives/segmented-control'
import { authSession, canAccessAdmin, isEpochCurrent, sessionEpoch } from '../../core'
import { announceRuntimeTomlWriteUncertain, runtimeTomlSourceGeneration } from '../../lib/runtime-toml-source-generation'
import { navigate, type ResolvedRoute } from '../../routes/router'
import { pushShellToast } from '../../shell/shell-state'
import { buildLaneUnifiedDiff } from './lane-toml-editor'
import { idleJobsNotice } from './runtime-info-format'
import { RuntimeParamsPanel } from './runtime-params-panel'
import { ROUTE } from '../../routes/paths'

interface RuntimeSource extends RuntimeTomlCurrentSource {
  generation: number
}

type Operation = 'read' | 'preview' | 'save'
type Feedback = { kind: 'error' | 'status'; lines: string[] }

function canEditRuntime() {
  return canAccessAdmin(authSession.peek())
}

/** `route` is the address the workspace is drawn for. */
export function RuntimeConfigTab({ route }: { readonly route: ResolvedRoute }) {
  const session = authSession.value
  const epoch = sessionEpoch.value
  return canAccessAdmin(session)
    ? html`<${RuntimeConfiguration} key=${epoch} route=${route} epoch=${epoch} />`
    : html`<p className="ap-muted">워크스페이스 관리자 권한으로 런타임 설정을 열 수 있습니다.</p>`
}

type ConfigSection = 'toml' | 'params'

function RuntimeConfiguration({ route, epoch }: { readonly route: ResolvedRoute; readonly epoch: number }) {
  const inObservabilityConfig = route.workspace === 'observability' && route.subroute === 'config'
  const inSettings = route.workspace === 'settings'
    && (route.query.section === 'toml' || route.query.section === 'params')
  const configIsActive = inObservabilityConfig || inSettings
  const openParams = configIsActive && route.query.section === 'params'
  const [section, setSection] = useState<ConfigSection>(openParams ? 'params' : 'toml')
  const [opened, setOpened] = useState({ toml: !openParams, params: openParams })
  useEffect(() => {
    if (!configIsActive) return
    const next = openParams ? 'params' : 'toml'
    setSection(next)
    setOpened((previous) => previous[next] ? previous : { ...previous, [next]: true })
  }, [configIsActive, openParams])

  return html`
    <div className="px-4 pt-4 sm:px-6">
      <${SegmentedControl}
        ariaLabel="런타임 설정"
        value=${section}
        options=${[{ value: 'toml', label: 'runtime.toml' }, { value: 'params', label: '실시간 파라미터' }]}
        onChange=${(next: ConfigSection) => {
          setSection(next)
          setOpened((previous) => previous[next] ? previous : { ...previous, [next]: true })
          if (inSettings) {
            navigate(next === 'params' ? `${ROUTE.settings}?section=params` : `${ROUTE.settings}?section=toml`)
          } else if (inObservabilityConfig) {
            navigate(next === 'params' ? `${ROUTE.runtimeConfig}?section=params` : ROUTE.runtimeConfig)
          }
        }} />
    </div>
    ${opened.toml && html`
      <div hidden=${section !== 'toml'}><${RuntimeTomlEditor} epoch=${epoch} /></div>
    `}
    ${opened.params && html`
      <div hidden=${section !== 'params'}><${RuntimeParamsPanel} epoch=${epoch} /></div>
    `}
  `
}

function RuntimeTomlEditor({ epoch }: { epoch: number }) {
  const generation = runtimeTomlSourceGeneration.value
  const lifetime = useRef<AbortController | null>(null)
  const operation = useRef<Operation | null>(null)
  const [busy, setBusy] = useState<Operation | null>(null)
  const [base, setBase] = useState<RuntimeSource | null>(null)
  const [incoming, setIncoming] = useState<RuntimeSource | null>(null)
  const [draft, setDraft] = useState('')
  const [preview, setPreview] = useState<RuntimeConfigPreview | null>(null)
  const [feedback, setFeedback] = useState<Feedback | null>(null)
  const fresh = base !== null && base.generation === generation
  const dirty = base !== null && base.source_text !== draft

  const run = async (kind: Operation, work: (signal: AbortSignal) => Promise<void>) => {
    const signal = lifetime.current?.signal
    if (!signal || signal.aborted || operation.current !== null) return
    operation.current = kind
    setBusy(kind)
    setFeedback(null)
    try {
      await work(signal)
    } catch (error) {
      if (!signal.aborted && isEpochCurrent(epoch)) {
        setFeedback({ kind: 'error', lines: [error instanceof Error ? error.message : String(error)] })
      }
    } finally {
      operation.current = null
      if (!signal.aborted) setBusy(null)
    }
  }

  const assertCurrent = (signal: AbortSignal, expectedGeneration: number) => {
    if (signal.aborted || !isEpochCurrent(epoch) || !canEditRuntime()) {
      throw new Error('편집을 연 워크스페이스와 권한을 다시 확인하세요.')
    }
    if (expectedGeneration !== runtimeTomlSourceGeneration.peek()) {
      throw new Error('런타임 설정이 갱신됐습니다. 최신 원문을 읽으세요.')
    }
  }

  const load = () => run('read', async (signal) => {
    const readGeneration = runtimeTomlSourceGeneration.peek()
    const check = () => assertCurrent(signal, readGeneration)
    const source = await fetchRuntimeTomlConfig({ signal, beforeDispatch: check })
    check()
    if (!source.ok || !source.path) throw new Error('런타임 설정 경로를 읽지 못했습니다.')
    const read = { source_path: source.path, source_revision: source.source_revision,
      source_text: source.source_text, generation: readGeneration }
    setPreview(null)
    if (dirty && base && (read.source_path !== base.source_path || read.source_revision !== base.source_revision)) {
      setIncoming(read)
    } else {
      setIncoming(null)
      setBase(read)
      if (!dirty) setDraft(read.source_text)
    }
  })

  useEffect(() => {
    const controller = new AbortController()
    lifetime.current = controller
    void load()
    return () => controller.abort()
  }, [])

  const validate = () => {
    if (!base || !fresh || !dirty || incoming) return
    setPreview(null)
    void run('preview', async (signal) => {
      const check = () => assertCurrent(signal, base.generation)
      const result = await previewRuntimeTomlConfig(draft, { beforeDispatch: check })
      check()
      setPreview(result)
    })
  }

  const save = () => {
    if (!base || !fresh || incoming || !preview?.ok || !preview.can_save) return
    void run('save', async (signal) => {
      let dispatched = false
      let savedGeneration = base.generation
      setPreview(null)
      const report = (kind: Feedback['kind'], lines: string[]) => {
        if (!isEpochCurrent(epoch)) return
        if (signal.aborted) pushShellToast(lines[0] ?? '', kind === 'error' ? 'error' : 'success')
        else setFeedback({ kind, lines })
      }
      try {
        const result = await saveRuntimeTomlConfig(draft, base.source_revision, {
          expectedSourcePath: base.source_path,
          beforeDispatch: () => {
            assertCurrent(signal, base.generation)
            dispatched = true
          },
          onCommitted: () => { savedGeneration = runtimeTomlSourceGeneration.peek() },
        })
        if (!isEpochCurrent(epoch)) return
        const warnings = result.commit.warnings.map(warning => warning.detail)
        if (result.commit.durability === 'unconfirmed') {
          report('error', ['서버가 변경을 반영했습니다. 디스크 기록을 확인하려면 최신 원문을 읽으세요.', result.commit.durability_detail, ...warnings])
          return
        }
        const exactOutput = result.application.exact_output_registry
        if (exactOutput.status === 'kept') warnings.push(exactOutput.reason)
        const idleJobs = idleJobsNotice(exactOutput)
        if (idleJobs !== null) warnings.push(idleJobs)
        if (result.application.routing.requires_restart) warnings.push('라우팅 변경은 서버를 다시 시작해야 적용됩니다.')
        if (!signal.aborted) {
          setBase({ source_path: result.path, source_revision: result.source_revision,
            source_text: result.source_text, generation: savedGeneration })
          setDraft(result.source_text)
        }
        report('status', ['런타임 설정을 저장했습니다.', ...warnings])
      } catch (error) {
        if (!dispatched) throw error
        if (error instanceof RuntimeTomlSaveRejected) {
          report('error', [signal.aborted ? '런타임 설정 저장이 거절됐습니다.' : error.message])
          return
        }
        if (!isEpochCurrent(epoch)) return
        announceRuntimeTomlWriteUncertain()
        if (error instanceof RuntimeTomlRevisionConflict) {
          report('error', ['다른 변경이 먼저 저장됐습니다. 최신 원문을 읽고 초안과 비교하세요.'])
        } else {
          report('error', ['저장 결과를 확인하지 못했습니다. 최신 원문을 읽어 반영 여부를 확인하세요.'])
        }
      }
    })
  }

  const adoptSource = (source: RuntimeSource) => {
    setBase(source)
    setIncoming(null)
    setPreview(null)
  }

  return html`
    <section className="flex min-w-0 flex-col gap-2 px-4 py-4 sm:px-6" aria-labelledby="runtime-config-title">
      <h2 className="text-base font-semibold" id="runtime-config-title">런타임 추가 · 편집</h2>
      <p className="ap-muted">runtime.toml에서 프로바이더와 모델을 선언하고 모델을 프로바이더에 연결합니다.</p>
      <div className="flex flex-wrap items-center gap-2">
        <button type="button" className="btn-ghost" disabled=${busy !== null} onClick=${() => void load()}>
          최신 원문 읽기
        </button>
        ${base && html`<code className="min-w-0">${base.source_path}</code>`}
      </div>
      ${busy && html`<p role="status">${{ read: '원문 읽는 중…', preview: '변경 검증 중…', save: '설정 저장 중…' }[busy]}</p>`}
      ${feedback && html`<div role=${feedback.kind === 'error' ? 'alert' : 'status'}>${feedback.lines.map((line, index) => html`<p key=${index}>${line}</p>`)}</div>`}
      ${base && !fresh && !incoming && html`<p role="status">최신 원문을 읽어 저장 기준을 다시 확인하세요.</p>`}
      ${base && incoming && html`
        <section aria-label="원문 변경 비교">
          <p>편집을 시작한 뒤 저장된 변경입니다. 초안에 반영한 뒤 최신 원문을 저장 기준으로 선택하세요.</p>
          <${UnifiedDiffView} diffText=${buildLaneUnifiedDiff(base.source_text, incoming.source_text, incoming.source_path)} language=${languageTagOfPath(incoming.source_path) ?? undefined} />
          <button type="button" className="btn-ghost" disabled=${busy !== null || incoming.generation !== generation}
            onClick=${() => adoptSource(incoming)}>최신 원문을 저장 기준으로 사용</button>
        </section>
      `}
      ${base && html`
        <label htmlFor="runtime-config-source">runtime.toml 원문</label>
        <textarea id="runtime-config-source" className="ap-textarea mono w-full" rows="18" wrap="off" spellCheck=${false}
          value=${draft} readOnly=${busy !== null} onInput=${(event: SyntheticEvent) => {
            setDraft((event.currentTarget as HTMLTextAreaElement).value)
            setPreview(null)
          }} />
        <div className="flex flex-wrap gap-2">
          <button type="button" className="btn-ghost" disabled=${busy !== null || !fresh || !dirty || incoming !== null} onClick=${validate}>변경 미리보기</button>
          <button type="button" className="btn-primary" disabled=${busy !== null || !fresh || incoming !== null || !preview?.ok || !preview.can_save} onClick=${save}>런타임 설정 저장</button>
        </div>
      `}
      ${base && fresh && preview && html`
        <section aria-label="저장 미리보기">
          ${preview.runtime_validation && html`<p role="alert">${preview.runtime_validation}</p>`}
          ${preview.validation.issues.map((issue, index) => html`<p key=${index}><code>${issue.key}</code> ${issue.detail}</p>`)}
          ${preview.exact_output_warnings.map((warning, index) => html`<p key=${index}>${warning}</p>`)}
          <${UnifiedDiffView} diffText=${buildLaneUnifiedDiff(base.source_text, draft, base.source_path)} language=${languageTagOfPath(base.source_path) ?? undefined} />
        </section>
      `}
    </section>
  `
}

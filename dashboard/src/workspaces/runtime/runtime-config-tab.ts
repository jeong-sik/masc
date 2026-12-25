import { createTwoFilesPatch } from 'diff'
import { html } from '../../lib/html'
import { useEffect, useRef, useState, type SyntheticEvent } from 'react'
import {
  fetchRuntimeTomlConfig,
  previewRuntimeTomlConfig,
  RuntimeTomlRevisionConflict,
  RuntimeTomlSaveRejected,
  saveRuntimeTomlConfig,
  type RuntimeConfigPreview,
} from '../../api/dashboard-runtime'
import { languageTagOfPath } from '../../components/common/source-payload'
import { UnifiedDiffView } from '../../components/common/unified-diff'
import { authSession, canAccessAdmin, isEpochCurrent, sessionEpoch } from '../../core'
import { announceRuntimeTomlWriteUncertain, runtimeTomlSourceGeneration } from '../../lib/runtime-toml-source-generation'
import { pushShellToast } from '../../shell/shell-state'
import { idleJobsNotice } from './runtime-info-format'
import { isUnsaved, runtimeTomlDraft, type RuntimeSource } from './runtime-toml-draft'

type Operation = 'read' | 'preview' | 'save'
type Feedback = { kind: 'error' | 'status'; lines: string[] }

function canEditRuntime() {
  return canAccessAdmin(authSession.peek())
}

function textDiff(before: string, after: string, file: string): string {
  return createTwoFilesPatch(`a/${file}`, `b/${file}`, before, after, 'current', 'proposed', { context: 3 })
}

export function RuntimeConfigTab() {
  const session = authSession.value
  const epoch = sessionEpoch.value
  return canAccessAdmin(session)
    ? html`<${RuntimeTomlEditor} key=${epoch} epoch=${epoch} />`
    : html`<p className="ap-muted">워크스페이스 관리자만 설정 원문을 열 수 있습니다.</p>`
}

function RuntimeTomlEditor({ epoch }: { epoch: number }) {
  const generation = runtimeTomlSourceGeneration.value
  const lifetime = useRef<AbortController | null>(null)
  const operation = useRef<Operation | null>(null)
  const [busy, setBusy] = useState<Operation | null>(null)
  const [incoming, setIncoming] = useState<RuntimeSource | null>(null)
  const [preview, setPreview] = useState<RuntimeConfigPreview | null>(null)
  const [feedback, setFeedback] = useState<Feedback | null>(null)
  const held = runtimeTomlDraft.value
  const base = held?.base ?? null
  const draft = held?.text ?? ''
  const fresh = base !== null && base.generation === generation
  const dirty = isUnsaved(held)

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
      throw new Error('설정이 그사이 바뀌었습니다. 파일을 다시 읽으세요.')
    }
  }

  const load = () => run('read', async (signal) => {
    const readGeneration = runtimeTomlSourceGeneration.peek()
    const check = () => assertCurrent(signal, readGeneration)
    const source = await fetchRuntimeTomlConfig({ signal, beforeDispatch: check })
    check()
    if (!source.ok || !source.path) throw new Error('설정 파일의 경로를 읽지 못했습니다.')
    const read = { source_path: source.path, source_revision: source.source_revision,
      source_text: source.source_text, generation: readGeneration }
    setPreview(null)
    const now = runtimeTomlDraft.peek()
    // The file can hold the text already: it was saved while the editor was away, and the answer is not here yet.
    const unsaved = isUnsaved(now) && now?.text !== read.source_text ? now : null
    if (unsaved && (read.source_path !== unsaved.base.source_path || read.source_revision !== unsaved.base.source_revision)) {
      setIncoming(read)
    } else {
      setIncoming(null)
      runtimeTomlDraft.value = { base: read, text: unsaved?.text ?? read.source_text }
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
          report('error', ['서버가 변경을 반영했습니다. 디스크에 적혔는지 보려면 파일을 다시 읽으세요.', result.commit.durability_detail, ...warnings])
          return
        }
        const exactOutput = result.application.exact_output_registry
        if (exactOutput.status === 'kept') warnings.push(exactOutput.reason)
        const idleJobs = idleJobsNotice(exactOutput)
        if (idleJobs !== null) warnings.push(idleJobs)
        if (result.application.routing.requires_restart) warnings.push('모델 순서 변경은 서버를 다시 시작해야 적용됩니다.')
        // The editor may have been left meanwhile, and opened and written in again.
        const now = runtimeTomlDraft.peek()
        if (now !== null) {
          runtimeTomlDraft.value = {
            base: { source_path: result.path, source_revision: result.source_revision,
              source_text: result.source_text, generation: savedGeneration },
            text: now.text === draft ? result.source_text : now.text,
          }
        }
        report('status', ['설정을 저장했습니다.', ...warnings])
      } catch (error) {
        if (!dispatched) throw error
        if (error instanceof RuntimeTomlSaveRejected) {
          report('error', [signal.aborted ? '설정 저장이 거절됐습니다.' : error.message])
          return
        }
        if (!isEpochCurrent(epoch)) return
        announceRuntimeTomlWriteUncertain()
        if (error instanceof RuntimeTomlRevisionConflict) {
          report('error', ['다른 변경이 먼저 저장됐습니다. 파일을 다시 읽고 고치던 글과 비교하세요.'])
        } else {
          report('error', ['저장됐는지 확인하지 못했습니다. 파일을 다시 읽어 확인하세요.'])
        }
      }
    })
  }

  const adoptSource = (source: RuntimeSource) => {
    runtimeTomlDraft.value = { base: source, text: draft }
    setIncoming(null)
    setPreview(null)
  }

  return html`
    <section className="flex min-w-0 flex-col gap-2 px-4 py-4 sm:px-6" aria-labelledby="runtime-config-title">
      <h2 className="text-base font-semibold" id="runtime-config-title">runtime.toml</h2>
      <p className="ap-muted">설정 화면의 값이 적힌 파일입니다. 글로 고치고 「변경 미리보기」로 확인한 뒤 저장합니다. 저장한 값은 대부분 <code>masc restart</code> 뒤에 적용됩니다. 모델 순서도 이 파일에 있지만, 모델 화면에서 고치면 다음 턴부터 바로 씁니다.</p>
      <div className="flex flex-wrap items-center gap-2">
        <button type="button" className="btn-ghost" disabled=${busy !== null} onClick=${() => void load()}>
          파일 다시 읽기
        </button>
        ${base && html`<code className="min-w-0">${base.source_path}</code>`}
        ${dirty && html`<span className="ap-muted">다시 읽어도 고치던 글은 남습니다.</span>`}
      </div>
      ${busy && html`<p role="status">${{ read: '원문 읽는 중…', preview: '변경 검증 중…', save: '설정 저장 중…' }[busy]}</p>`}
      ${feedback && html`<div role=${feedback.kind === 'error' ? 'alert' : 'status'}>${feedback.lines.map((line, index) => html`<p key=${index}>${line}</p>`)}</div>`}
      ${base && !fresh && !incoming && html`<p role="status">고치는 동안 설정이 바뀌었을 수 있습니다. 파일을 다시 읽으세요.</p>`}
      ${base && incoming && html`
        <section aria-label="원문 변경 비교">
          <p>고치는 동안 파일에 저장된 변경입니다. 아래 글에 옮겨 적은 뒤 누르세요. 누르고 저장하면 아래 글이 파일을 덮어씁니다.</p>
          <${UnifiedDiffView} diffText=${textDiff(base.source_text, incoming.source_text, incoming.source_path)} language=${languageTagOfPath(incoming.source_path) ?? undefined} />
          <button type="button" className="btn-ghost" disabled=${busy !== null || incoming.generation !== generation}
            onClick=${() => adoptSource(incoming)}>옮겨 적었습니다</button>
        </section>
      `}
      ${base && html`
        <label className="sr-only" htmlFor="runtime-config-source">runtime.toml 원문</label>
        <textarea id="runtime-config-source" className="ap-textarea mono w-full" rows="18" wrap="off" spellCheck=${false}
          value=${draft} readOnly=${busy !== null} onInput=${(event: SyntheticEvent) => {
            runtimeTomlDraft.value = { base, text: (event.currentTarget as HTMLTextAreaElement).value }
            setPreview(null)
          }} />
        <div className="flex flex-wrap gap-2">
          <button type="button" className="btn-ghost" disabled=${busy !== null || !fresh || !dirty || incoming !== null} onClick=${validate}>변경 미리보기</button>
          <button type="button" className="btn-primary" disabled=${busy !== null || !fresh || incoming !== null || !preview?.ok || !preview.can_save} onClick=${save}>설정 저장</button>
        </div>
      `}
      ${base && fresh && preview && html`
        <section aria-label="저장 미리보기">
          ${preview.runtime_validation && html`<p role="alert">${preview.runtime_validation}</p>`}
          ${preview.validation.issues.map((issue, index) => html`<p key=${index}><code>${issue.key}</code> ${issue.detail}</p>`)}
          ${preview.exact_output_warnings.map((warning, index) => html`<p key=${index}>${warning}</p>`)}
          <${UnifiedDiffView} diffText=${textDiff(base.source_text, draft, base.source_path)} language=${languageTagOfPath(base.source_path) ?? undefined} />
        </section>
      `}
    </section>
  `
}

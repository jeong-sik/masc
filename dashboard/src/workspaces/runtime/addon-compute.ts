import { useEffect, useRef, useState, type ChangeEvent, type FormEvent, type KeyboardEvent as ReactKeyboardEvent } from 'react'
import { canRestoreFocus, deepestActiveElement } from '../../lib/focus-scope'
import { html } from '../../lib/html'
import { isDismissEscape, preventRepeatedEnter } from '../../lib/keyboard'
import { isRecord } from '../../lib/type-guards'
import { askOperator, operatorResult } from './addon-operator'
import type { LaneAddonInstanceRow } from './types'
import './addon-compute.css'

const phases = { queued: '대기', running: '실행 중', releasing: '반납 중', finished: '종료' }
const outcomes = { succeeded: '성공', failed: '실패', cancelled: '취소', outcome_unknown: '결과 미확인' }
const capacity = { max_cpus: '총 vCPU', max_memory_mib: '총 메모리 (MiB)', max_queued: '대기열 한도' }
const profileNumbers = { cpus: 'vCPU', memory_mib: '메모리 (MiB)', timeout_sec: '실행 제한 (초)' }

interface Profile { image: string; cpus: number; memory_mib: number; work_size: string; timeout_sec: number }
interface Settings {
  max_cpus: number
  max_memory_mib: number
  max_queued: number
  profiles: Record<string, Profile>
}
interface Configuration { revision: number; settings: Settings; ceilings: Settings }
interface Job {
  job_id: string
  owner: string
  request_id: string
  profile: string
  phase: keyof typeof phases
  outcome: keyof typeof outcomes | null
  cancel_requested: boolean
}
interface Detail {
  job: Job
  guest: string | null
  files: readonly { name: string; bytes: number }[]
  result: Record<string, unknown> | null
  cleanupError: string | null
  workRetained: boolean
  completionRetained: boolean
}
type Operation = 'jobs' | 'settings' | 'status' | 'file' | 'cancel' | 'save_settings'
type Read = (operation: Operation, args?: Record<string, unknown>) => Promise<Record<string, unknown>>
type Action = (read: Read) => Promise<void>

function requireRecord(value: unknown) {
  if (!isRecord(value)) throw new Error('실행기의 응답 형식을 확인할 수 없습니다.')
  return value
}

function integer(value: unknown, min = 1): value is number {
  return typeof value === 'number' && Number.isSafeInteger(value) && value >= min
}

function hasKey<T extends object>(value: unknown, labels: T): value is keyof T {
  return typeof value === 'string' && Object.hasOwn(labels, value)
}

function readSettings(value: unknown): Settings {
  const { max_cpus, max_memory_mib, max_queued, profiles } = requireRecord(value)
  if (!integer(max_cpus) || !integer(max_memory_mib) || !integer(max_queued)) {
    throw new Error('실행기 자원 한도 응답이 올바르지 않습니다.')
  }
  const parsed = Object.fromEntries(Object.entries(requireRecord(profiles)).map(([name, value]) => {
    const { image, cpus, memory_mib, work_size, timeout_sec } = requireRecord(value)
    if (typeof image !== 'string' || typeof work_size !== 'string'
        || !integer(cpus) || !integer(memory_mib) || !integer(timeout_sec)) throw new Error('프로필 응답이 올바르지 않습니다.')
    return [name, { image, cpus, memory_mib, work_size, timeout_sec }]
  }))
  return { max_cpus, max_memory_mib, max_queued, profiles: parsed }
}

function configuration(value: Record<string, unknown>): Configuration {
  if (!integer(value.revision)) throw new Error('설정 버전을 읽을 수 없습니다.')
  return { revision: value.revision, settings: readSettings(value.settings), ceilings: readSettings(value.ceilings) }
}

function readJob(value: unknown): Job {
  const { job_id, owner, request_id, profile, phase, outcome, cancel_requested } = requireRecord(value)
  if (typeof job_id !== 'string' || typeof owner !== 'string' || typeof request_id !== 'string'
      || typeof profile !== 'string' || !hasKey(phase, phases) || (outcome !== null && !hasKey(outcome, outcomes))
      || typeof cancel_requested !== 'boolean') throw new Error('작업 상태 응답이 올바르지 않습니다.')
  return { job_id, owner, request_id, profile, phase, outcome, cancel_requested }
}

function readDetail(value: Record<string, unknown>, original: Job): Detail {
  if (value.job_id !== original.job_id || !Array.isArray(value.files)) throw new Error('다른 작업의 응답입니다.')
  return {
    job: readJob({ ...value, owner: original.owner }),
    guest: typeof value.guest === 'string' ? value.guest : null,
    files: value.files.map(file => {
      const { name, bytes } = requireRecord(file)
      if (typeof name !== 'string' || !integer(bytes, 0)) throw new Error('결과 파일 응답이 올바르지 않습니다.')
      return { name, bytes }
    }),
    result: value.result === null ? null : requireRecord(value.result),
    cleanupError: typeof value.cleanup_error === 'string' ? value.cleanup_error : null,
    workRetained: value.work_retained === true,
    completionRetained: value.completion_retained === true,
  }
}

function download(result: Record<string, unknown>, name: string, bytes: number) {
  if (typeof result.data !== 'string' || result.name !== name) throw new Error('다른 결과 파일의 응답입니다.')
  const data = Uint8Array.from(atob(result.data), char => char.charCodeAt(0))
  if (data.length !== bytes) throw new Error('결과 파일의 크기가 달라졌습니다.')
  const url = URL.createObjectURL(new Blob([data], { type: 'application/octet-stream' }))
  const anchor = document.createElement('a')
  anchor.href = url
  anchor.download = name.split('/').at(-1) ?? name
  anchor.click()
  setTimeout(() => URL.revokeObjectURL(url), 1000)
}

function SettingsForm({ loaded, busy, onSave }: {
  loaded: Configuration; busy: boolean; onSave: (settings: Settings) => void
}) {
  const [draft, setDraft] = useState(loaded.settings)
  const images = [...new Set(Object.values(loaded.ceilings.profiles).map(profile => profile.image))]
  function numberInput(key: string, label: string, value: number, max: number, change: (value: number) => void) {
    return html`<label key=${key}>${label}
      <input type="number" required min="1" max=${integer(max) ? max : undefined} value=${Number.isNaN(value) ? '' : value}
        onChange=${(e: ChangeEvent<HTMLInputElement>) => change(e.currentTarget.valueAsNumber)} />
    </label>`
  }
  function update(name: string, change: Partial<Profile>) {
    setDraft(previous => ({ ...previous, profiles: {
      ...previous.profiles, [name]: { ...previous.profiles[name]!, ...change },
    } }))
  }
  return html`<form className="compute-settings" onSubmit=${(e: FormEvent) => { e.preventDefault(); onSave(draft) }}>
    <fieldset disabled=${busy}>
      <legend>실행기 한도</legend>
      <div className="compute-fields">
        ${Object.entries(capacity).map(([field, label]) => {
          const key = field as keyof typeof capacity
          return numberInput(key, label, draft[key], loaded.ceilings[key],
            value => setDraft(previous => ({ ...previous, [key]: value })))
        })}
      </div>
    </fieldset>
    ${Object.entries(draft.profiles).map(([name, profile]) => html`
      <fieldset key=${name} disabled=${busy}>
        <legend>${name}</legend>
        <div className="compute-fields">
          <label>이미지 <select value=${profile.image}
            onChange=${(e: ChangeEvent<HTMLSelectElement>) => update(name, { image: e.currentTarget.value })}>
            ${images.map(image => html`<option key=${image} value=${image}>${image}</option>`)}
          </select></label>
          ${Object.entries(profileNumbers).map(([field, label]) => {
            const key = field as keyof typeof profileNumbers
            const max = key === 'cpus' ? draft.max_cpus : key === 'memory_mib' ? draft.max_memory_mib
              : loaded.ceilings.profiles[name]?.timeout_sec ?? profile.timeout_sec
            return numberInput(key, label, profile[key], max, value => update(name, { [key]: value }))
          })}
          <label>작업 디스크 <input type="text" required pattern="[1-9][0-9]*[mMgG]" value=${profile.work_size}
            onChange=${(e: ChangeEvent<HTMLInputElement>) => update(name, { work_size: e.currentTarget.value })} /></label>
        </div>
      </fieldset>`)}
    <button type="submit" className="btn-secondary" disabled=${busy || draft === loaded.settings}>설정 저장</button>
  </form>`
}

export function AddonCompute({ instance, epoch }: { instance: LaneAddonInstanceRow; epoch: number }) {
  const [jobs, setJobs] = useState<readonly Job[]>([])
  const [cursor, setCursor] = useState<number | null>(null)
  const [detail, setDetail] = useState<Detail | null>(null)
  const [settings, setSettings] = useState<Configuration | null>(null)
  const [error, setError] = useState('')
  const [notice, setNotice] = useState('')
  const [busy, setBusy] = useState(false)
  const [confirmCancel, setConfirmCancel] = useState(false)
  const active = useRef<AbortController | null>(null)
  const reload = useRef(0)
  const cancelBtnRef = useRef<HTMLButtonElement>(null)
  const cancelConfirmRef = useRef<HTMLDivElement>(null)
  const restoreCancelFocusRef = useRef(false)

  const dismissCancelConfirm = () => {
    const activeEl = deepestActiveElement()
    restoreCancelFocusRef.current =
      canRestoreFocus(cancelBtnRef.current) || (cancelConfirmRef.current?.contains(activeEl) ?? false)
    setConfirmCancel(false)
  }

  useEffect(() => {
    if (confirmCancel || !restoreCancelFocusRef.current) return
    restoreCancelFocusRef.current = false
    const btn = cancelBtnRef.current
    if (!btn?.isConnected || btn.disabled) return
    const detailPane = btn.closest('.md-detail')
    if (canRestoreFocus(btn) || (detailPane !== null && deepestActiveElement() === detailPane)) {
      btn.focus()
    }
  }, [confirmCancel])

  async function run(action: Action, discover = false) {
    if (active.current) return
    const controller = new AbortController()
    active.current = controller
    const { signal } = controller
    setBusy(true)
    setError('')
    setNotice('')
    const address = { instance_id: instance.instance_id, expected_incarnation: instance.incarnation }
    const read: Read = async (operation, args = {}) => {
      const body = { mode: 'invoke', arguments: { tool: operation, arguments: args } }
      const response = operation === 'cancel' || operation === 'save_settings'
        ? await operatorResult(epoch, signal, address, body)
        : await askOperator(epoch, address, body, signal)
      if (!response?.ok) throw new Error(response?.error.message ?? '관리 권한 또는 실행기 연결을 확인하세요.')
      const reply = requireRecord(response.value)
      const result = requireRecord(reply.result)
      if (reply.status !== 'confirmed') throw new Error(
        typeof result.message === 'string' ? result.message : '실행기가 작업을 확인하지 못했습니다.')
      return result
    }
    try {
      if (discover) {
        const response = await askOperator(epoch, address, { mode: 'describe' }, signal)
        if (!response?.ok) throw new Error(response?.error.message ?? '관리 권한 또는 실행기 연결을 확인하세요.')
        if (requireRecord(response.value).schema === null) {
          throw new Error('Add-on 설치 선언에 전용 관리 키(--operator-identity)를 연결하세요.')
        }
      }
      await action(read)
    }
    catch (cause) {
      if (!signal.aborted) setError(cause instanceof Error ? cause.message : '실행기 요청에 실패했습니다.')
    } finally {
      if (active.current === controller) {
        active.current = null
        setBusy(false)
      }
    }
  }

  async function loadJobs(read: Read, before: number | null = null) {
    const page = await read('jobs', before === null ? {} : { before })
    if (!Array.isArray(page.jobs) || (page.next_before !== null && !integer(page.next_before))) {
      throw new Error('작업 목록 응답이 올바르지 않습니다.')
    }
    const parsed = page.jobs.map(readJob)
    setJobs(previous => before === null ? parsed : [...previous, ...parsed])
    setCursor(page.next_before)
  }

  async function loadSettings(read: Read) {
    const result = configuration(await read('settings'))
    reload.current += 1
    setSettings(result)
  }

  async function loadDetail(read: Read, job: Job) {
    setDetail(readDetail(await read('status', { job_id: job.job_id }), job))
    setConfirmCancel(false)
  }

  useEffect(() => {
    setJobs([])
    setCursor(null)
    setDetail(null)
    setSettings(null)
    setError('')
    setNotice('')
    setConfirmCancel(false)
    void run(async read => { await loadJobs(read); await loadSettings(read) }, true)
    return () => { active.current?.abort(); active.current = null }
  }, [epoch, instance.incarnation, instance.instance_id])

  return html`<section className="wka-card compute-panel" aria-label="Compute 작업">
    <header className="compute-panel-heading">
      <h2>Compute 작업</h2>
      <button type="button" className="btn-ghost" disabled=${busy} onClick=${() => void run(async read => {
        await loadJobs(read)
        if (detail) await loadDetail(read, detail.job)
      })}>작업 새로고침</button>
    </header>
    ${error && html`<p role="alert" className="ap-error">${error}</p>`}
    ${notice && html`<p role="status">${notice}</p>`}
    ${busy && html`<p role="status">실행기에 요청 중…</p>`}
    ${!jobs.length && !busy && !error && html`<p>아직 제출된 작업이 없습니다.</p>`}
    ${jobs.length > 0 && html`<div className="compute-scroll" tabIndex=${0} role="group" aria-label="Compute 작업 목록"><table>
      <thead><tr><th scope="col">작업</th><th scope="col">Keeper</th><th scope="col">프로필</th><th scope="col">상태</th></tr></thead>
      <tbody>${jobs.map(job => html`<tr key=${job.job_id}>
        <td><button type="button" className="btn-ghost" aria-pressed=${detail?.job.job_id === job.job_id}
          disabled=${busy} onClick=${() => void run(read => loadDetail(read, job))}>${job.request_id}</button></td>
        <td>${job.owner}</td><td>${job.profile}</td>
        <td>${job.cancel_requested && job.phase !== 'finished' ? '취소 요청됨' : job.outcome ? outcomes[job.outcome] : phases[job.phase]}</td>
      </tr>`)}</tbody>
    </table></div>`}
    ${cursor !== null && html`<button type="button" className="btn-ghost" disabled=${busy}
      onClick=${() => void run(read => loadJobs(read, cursor))}>이전 작업 더 보기</button>`}
    ${detail && html`<section aria-label="작업 상세" className="compute-detail">
      <h3>${detail.job.request_id}</h3>
      <p>${phases[detail.job.phase]}${detail.job.outcome && ` · ${outcomes[detail.job.outcome]}`}</p>
      <dl><dt>작업 ID</dt><dd>${detail.job.job_id}</dd>${detail.guest && html`<dt>VM 세대</dt><dd>${detail.guest}</dd>`}</dl>
      ${detail.cleanupError && html`<p role="alert">${detail.cleanupError}</p>`}
      ${detail.workRetained && html`<p>실행기에 작업 디스크가 보존되어 있습니다.</p>`}
      ${detail.completionRetained && html`<p>완료 알림을 MASC가 접수했습니다.</p>`}
      ${detail.result && html`<details><summary>실행 기록</summary><pre tabIndex=${0} role="group" aria-label="실행 기록">${JSON.stringify(detail.result, null, 2)}</pre></details>`}
      ${detail.files.length > 0 && html`<ul className="compute-files">${detail.files.map(file => html`
        <li key=${file.name}><button type="button" className="btn-ghost" disabled=${busy}
          onClick=${() => void run(async read => download(await read('file',
            { job_id: detail.job.job_id, name: file.name }), file.name, file.bytes))}>${file.name} 다운로드</button>
          <span>${file.bytes.toLocaleString()} B</span></li>`)}</ul>`}
      ${(detail.job.phase === 'queued' || detail.job.phase === 'running') && !detail.job.cancel_requested
        && (confirmCancel ? html`<div
          ref=${cancelConfirmRef}
          role="group"
          aria-label="작업 취소 확인"
          onKeyDown=${(e: ReactKeyboardEvent) => {
            if (!isDismissEscape(e)) return
            e.preventDefault()
            e.stopPropagation()
            e.nativeEvent.stopPropagation()
            if (busy) return
            dismissCancelConfirm()
          }}
        >
          <button type="button" className="btn-secondary" disabled=${busy} onKeyDown=${preventRepeatedEnter} onClick=${() => void run(async read => {
            const result = await read('cancel', { job_id: detail.job.job_id })
            setDetail(readDetail(result, detail.job))
            setConfirmCancel(false)
            setNotice(result.cancel_requested === true ? '취소 요청을 접수했습니다.' : '작업이 이미 종료되었습니다.')
            await loadJobs(read)
          })}>취소 요청 보내기</button>
          <button type="button" className="btn-ghost" disabled=${busy} onClick=${dismissCancelConfirm}>계속 실행</button>
        </div>` : html`<button ref=${cancelBtnRef} type="button" className="btn-ghost" disabled=${busy}
          onClick=${() => setConfirmCancel(true)}>작업 취소</button>`)}
    </section>`}
    <details className="compute-profile-settings">
      <summary>프로필과 자원 한도</summary>
      <button type="button" className="btn-ghost" disabled=${busy} onClick=${() => void run(loadSettings)}>설정 다시 읽기</button>
      ${settings && html`<${SettingsForm} key=${reload.current} loaded=${settings} busy=${busy} onSave=${(value: Settings) => void run(async read => {
        setSettings(configuration(await read('save_settings', { revision: settings.revision, settings: value })))
        reload.current += 1
        setNotice('실행기 설정을 저장했습니다.')
      })} />`}
    </details>
  </section>`
}

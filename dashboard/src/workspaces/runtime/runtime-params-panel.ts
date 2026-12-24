import { signal } from '@preact/signals-react'
import { html } from '../../lib/html'
import { useEffect, useId, useRef, useState, type SyntheticEvent } from 'react'
import { clearRuntimeParam, fetchRuntimeParams, setRuntimeParam, type RuntimeParam } from '../../api/dashboard-runtime'
import { authSession, canAccessAdmin, isEpochCurrent } from '../../core'
import { LIVE_VALUES_TITLE } from './live-values-title'

type ParamValue = string | number | boolean
type ParamEdit = { kind: 'set'; key: string; value: ParamValue } | { kind: 'clear'; key: string }
type ParamWrite =
  | { readonly kind: 'pending'; readonly epoch: number }
  | { readonly kind: 'settled'; readonly epoch: number; readonly error: string | null }

// A write can finish after the operator leaves this workspace view. A panel
// opened during that write waits for the reply before reading the active value.
const currentWrite = signal<ParamWrite | null>(null)

function canAccessParams(epoch: number): boolean {
  return isEpochCurrent(epoch) && canAccessAdmin(authSession.peek())
}

async function writeParam(epoch: number, edit: ParamEdit): Promise<void> {
  const running = currentWrite.peek()
  if (!canAccessParams(epoch) || (running?.epoch === epoch && running.kind === 'pending')) return
  const owner: ParamWrite = { kind: 'pending', epoch }
  currentWrite.value = owner
  let failure: string | null = null
  try {
    if (edit.kind === 'set') await setRuntimeParam(edit.key, edit.value)
    else await clearRuntimeParam(edit.key)
  } catch (error) {
    failure = error instanceof Error ? error.message : String(error)
  }
  if (currentWrite.peek() === owner) currentWrite.value = { kind: 'settled', epoch, error: failure }
}

function displayValue(value: unknown): string {
  if (typeof value === 'string') return value
  return JSON.stringify(value) ?? '—'
}

function parseValue(param: RuntimeParam, draft: string): ParamValue | undefined {
  const type = param.meta?.value_type ?? typeof param.current
  switch (type) {
    case 'bool':
    case 'boolean':
      if (draft === 'true') return true
      if (draft === 'false') return false
      return undefined
    case 'enum':
    case 'string':
      return draft
    case 'int':
    case 'float':
    case 'number': {
      if (draft.trim() === '') return undefined
      const value = Number(draft)
      if (!Number.isFinite(value) || (type === 'int' && !Number.isSafeInteger(value))) return undefined
      const min = param.meta?.min_value
      const max = param.meta?.max_value
      if ((min !== undefined && value < min) || (max !== undefined && value > max)) return undefined
      return value
    }
    default:
      return undefined
  }
}

export function RuntimeParamsPanel({ epoch }: { epoch: number }) {
  const id = useId()
  const request = useRef<AbortController | null>(null)
  const activeWrite = currentWrite.value
  const write = activeWrite?.epoch === epoch ? activeWrite : null
  const seenWrite = useRef(write)
  const [observation, setObservation] = useState<{ write: ParamWrite | null; rows: readonly RuntimeParam[] } | null>(null)
  const [key, setKey] = useState('')
  const [draft, setDraft] = useState<string | null>(null)
  const [reading, setReading] = useState(false)
  const [feedback, setFeedback] = useState<{ kind: 'error' | 'status'; text: string } | null>(null)
  const busy = reading || write?.kind === 'pending'
  const rows = observation?.write === write ? observation.rows : null
  const selected = rows?.find((param) => param.key === key) ?? rows?.[0]
  const draftText = draft ?? displayValue(selected?.current)
  const draftedValue = selected ? parseValue(selected, draftText) : undefined

  const read = async (report?: Extract<ParamWrite, { kind: 'settled' }>) => {
    if (!canAccessParams(epoch) || write?.kind === 'pending') return
    request.current?.abort()
    const controller = new AbortController()
    request.current = controller
    const { signal } = controller
    setReading(true)
    setFeedback(null)
    try {
      const current = await fetchRuntimeParams(signal)
      if (signal.aborted || !canAccessParams(epoch)) return
      setObservation({ write, rows: current })
      setDraft(null)
      if (report) {
        setFeedback(report.error === null
          ? { kind: 'status', text: '서버에서 현재값을 다시 읽었습니다.' }
          : { kind: 'error', text: `현재값을 다시 읽었습니다. ${report.error}` })
      }
    } catch (error) {
      if (signal.aborted || !canAccessParams(epoch)) return
      const detail = error instanceof Error ? error.message : String(error)
      setFeedback({
        kind: 'error',
        text: report ? `변경 요청 뒤 현재값을 읽지 못했습니다. ${report.error ?? ''} ${detail}`.trim() : detail,
      })
    } finally {
      if (!signal.aborted && canAccessParams(epoch)) setReading(false)
    }
  }

  useEffect(() => {
    const report = write !== seenWrite.current && write?.kind === 'settled' ? write : undefined
    seenWrite.current = write
    if (write?.kind === 'pending') {
      setFeedback(null)
      setReading(false)
    } else {
      void read(report)
    }
    return () => request.current?.abort()
  }, [epoch, write])

  const type = selected?.meta?.value_type ?? typeof selected?.current
  const isNumber = type === 'int' || type === 'float' || type === 'number'
  const isBool = type === 'bool' || type === 'boolean'
  const choices = selected?.meta?.choices
  const editable = isBool || isNumber || type === 'enum' || type === 'string'
  const changed = draft !== null && draftedValue !== undefined && draftedValue !== selected?.current
  const invalid = draft !== null && draftedValue === undefined

  return html`
    <section className="flex min-w-0 flex-col gap-3 px-4 py-4 sm:px-6" aria-labelledby=${`${id}-title`}>
      <div className="flex flex-wrap items-center gap-2">
        <h2 id=${`${id}-title`} className="text-base font-semibold">${LIVE_VALUES_TITLE}</h2>
        <button type="button" className="btn-ghost" disabled=${busy} onClick=${() => void read()}>현재값 새로고침</button>
      </div>
      ${feedback && html`<p role=${feedback.kind === 'error' ? 'alert' : 'status'}>${feedback.text}</p>`}
      ${busy && html`<p role="status">서버 응답을 기다리는 중입니다.</p>`}
      ${rows?.length === 0 && html`<p className="ap-muted">바꿀 수 있는 값이 없습니다.</p>`}
      ${selected && html`
        <div className="flex flex-col gap-2">
          <label htmlFor=${`${id}-key`}>바꿀 값</label>
          <select id=${`${id}-key`} className="ap-select mono" disabled=${busy} value=${selected.key}
            onChange=${(event: SyntheticEvent) => {
              setKey((event.currentTarget as HTMLSelectElement).value)
              setDraft(null)
              setFeedback(null)
            }}>
            ${rows?.map((param) => html`<option key=${param.key} value=${param.key}>${param.key}</option>`)}
          </select>
          ${selected.meta?.description && html`<p className="ap-muted">${selected.meta.description}</p>`}
          <dl className="flex flex-wrap gap-4">
            <div><dt>현재값</dt><dd className="mono">${displayValue(selected.current)}</dd></div>
            <div><dt>설정된 기본값</dt><dd className="mono">${displayValue(selected.default)}</dd></div>
            ${selected.has_override && html`<div><dt>적용 중</dt><dd>여기서 바꾼 값</dd></div>`}
          </dl>
        </div>
        <form className="flex flex-col gap-2" onSubmit=${(event: SyntheticEvent) => {
          event.preventDefault()
          if (!busy && changed && draftedValue !== undefined) {
            void writeParam(epoch, { kind: 'set', key: selected.key, value: draftedValue })
          }
        }}>
          ${editable && html`
            <label htmlFor=${`${id}-value`}>새 값</label>
            ${isBool ? html`
              <select id=${`${id}-value`} className="ap-select" disabled=${busy} value=${draftText}
                onChange=${(event: SyntheticEvent) => setDraft((event.currentTarget as HTMLSelectElement).value)}>
                <option value="true">true</option>
                <option value="false">false</option>
              </select>
            ` : html`
              <input id=${`${id}-value`} className="ap-input mono" disabled=${busy}
                type=${isNumber ? 'number' : 'text'} value=${draftText}
                aria-invalid=${invalid ? 'true' : undefined}
                aria-describedby=${invalid ? `${id}-invalid` : undefined}
                min=${selected.meta?.min_value} max=${selected.meta?.max_value}
                step=${isNumber ? (type === 'int' ? 1 : 'any') : undefined}
                list=${choices?.length ? `${id}-choices` : undefined}
                onInput=${(event: SyntheticEvent) => setDraft((event.currentTarget as HTMLInputElement).value)} />
              ${invalid && html`<p id=${`${id}-invalid`} className="ap-field-error">허용 범위의 ${type === 'int' ? '정수' : '숫자'}를 입력하세요.</p>`}
              ${choices && choices.length > 0 && html`
                <datalist id=${`${id}-choices`}>
                  ${choices.map((choice) => html`<option key=${choice} value=${choice} />`)}
                </datalist>
              `}
            `}
          `}
          <div className="flex flex-wrap gap-2">
            ${editable && html`<button type="submit" className="btn-primary" disabled=${busy || !changed}>저장</button>`}
            ${selected.has_override && html`
              <button type="button" className="btn-ghost" disabled=${busy}
                onClick=${() => void writeParam(epoch, { kind: 'clear', key: selected.key })}>기본값 복원</button>
            `}
          </div>
        </form>
      `}
    </section>
  `
}

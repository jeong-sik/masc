import { useId, useRef, useState, type ChangeEvent, type FormEvent } from 'react'
import { createPortal } from 'react-dom'
import { DialogOverlay } from '../../components/common/dialog'
import { html } from '../../lib/html'
import { preventRepeatedEnter } from '../../lib/keyboard'
import type { ElementSources, SourceSnapshot } from './design-answers'
import { MAX_LINK, publicLink } from './design-implementation'
import type { Line, Readings } from './design-line'
import './design-sources.css'

type Props = {
  line: Line
  fields: Readings['elements']
  mark: string
  name: string
}

type Edit = {
  readonly kind: 'edit'
  readonly previous: SourceSnapshot
  readonly view: string
  readonly behavior: string
  readonly status: 'idle' | 'saving' | 'saved' | { error: string }
}

type Panel = { kind: 'reading' } | { kind: 'failed'; say: string } | Edit

function editor(previous: SourceSnapshot, status: Edit['status']): Edit {
  return { kind: 'edit', previous, view: previous.view ?? '', behavior: previous.behavior ?? '', status }
}

function address(raw: string) {
  const value = raw.trim()
  return value === '' ? undefined : publicLink(value)?.href ?? null
}

function changes({ previous, view, behavior }: Edit): ElementSources | null {
  const a = address(view)
  const b = address(behavior)
  if (a === null || b === null || (a === previous.view && b === previous.behavior)) return null
  return { view: a, behavior: b }
}

const roles = [
  { field: 'view', label: '화면 코드' },
  { field: 'behavior', label: '동작 코드' },
] as const

// Only the current measured selection owns this dialog. It never fetches a
// product URL. An operator must open the saved address deliberately.
export function SourceButton({ line, fields, mark, name }: Props) {
  const [panel, set] = useState<Panel | null>(null)
  const title = useId()
  const current = useRef(0)
  const submitting = useRef(false)
  const close = () => {
    if (submitting.current) return
    current.current++
    set(null)
  }
  const read = async () => {
    const request = ++current.current
    const owns = () => current.current === request
    set({ kind: 'reading' })
    const result = await line.readIfCurrent('element_sources', { design: fields.design, draft: fields.draft, mark }, owns)
    if (result && owns()) set(result.ok ? editor(result.value, 'idle') : { kind: 'failed', say: result.error })
  }
  const save = async (editing: Edit, next: ElementSources) => {
    if (submitting.current) return
    submitting.current = true
    set({ ...editing, status: 'saving' })
    try {
      const result = await line.act('set_element_sources', { ...fields, mark, revision: editing.previous.revision, next })
      if (result.kind === 'done') set(editor(result.value, 'saved'))
      else set({ ...editing, status: { error: result.say } })
    } finally {
      submitting.current = false
    }
  }

  const busy = panel?.kind === 'edit' && panel.status === 'saving'
  const form = (editing: Edit) => {
    const next = changes(editing)
    const invalid = [editing.view, editing.behavior].some(raw => address(raw) === null)
    const clears = next && !next.view && !next.behavior
    return html`
      <form onSubmit=${(event: FormEvent) => {
        event.preventDefault()
        if (next) void save(editing, next)
      }}>
        ${roles.map(({ field, label }) => {
          const saved = editing.previous[field]
          const link = saved && publicLink(saved)
          return html`
            <div className="db-source-field" key=${field}>
              <label htmlFor=${title + field}>${label}</label>
              ${link && html`<a href=${link.href} target="_blank" rel="noopener noreferrer"
                title=${link.href} aria-label=${label + ' 열기 · ' + link.host}>${link.host} ↗</a>`}
              <input type="url" autoComplete="off" spellCheck=${false} id=${title + field}
                aria-invalid=${address(editing[field]) === null} disabled=${busy}
                placeholder="https://" value=${editing[field]}
                onInput=${({ currentTarget }: ChangeEvent<HTMLInputElement>) => {
                  set({ ...editing, [field]: currentTarget.value, status: 'idle' })
                }} />
            </div>`
        })}
        ${invalid && html`<p role="alert">사용자 정보가 없는 HTTP 또는 HTTPS 주소를 입력하세요. 최대 ${MAX_LINK}자입니다.</p>`}
        ${typeof editing.status === 'object' && html`
          <p><span role="alert">${editing.status.error}</span>
            <button type="button" onClick=${read}>저장된 주소 다시 읽기</button>
          </p>`}
        ${editing.status === 'saved' && html`<p role="status">${editing.view || editing.behavior ? '연결을 저장했습니다.' : '연결을 해제했습니다.'}</p>`}
        <div className="db-source-actions">
          ${(editing.previous.view || editing.previous.behavior) && !clears && html`
            <button type="button" disabled=${busy}
              onClick=${() => set({ ...editing, view: '', behavior: '', status: 'idle' })}>모두 비우기</button>`}
          <button type="submit" disabled=${busy || !next}>${busy ? '저장 중' : clears ? '연결 해제' : '연결 저장'}</button>
        </div>
      </form>`
  }

  return html`
    <button type="button" className="db-source-button" aria-haspopup="dialog"
      onKeyDown=${preventRepeatedEnter} onClick=${read}>코드 연결</button>
    ${panel && createPortal(html`
      <${DialogOverlay} labelledBy=${title} onClose=${close} overlayClass="db-source-overlay" panelClass="db-source-panel">
        <header><h2 id=${title}>코드 연결</h2><button type="button" disabled=${busy} onClick=${close}>닫기</button></header>
        <strong>시안 ${fields.draft} · ${name}</strong>
        <p>이 시안을 볼 수 있는 Keeper와 공유합니다. 내보내는 파일에는 주소가 들어가지 않습니다.</p>
        ${panel.kind === 'reading' ? html`<p role="status">연결을 읽고 있습니다.</p>`
          : panel.kind === 'failed' ? html`<p><span role="alert">${panel.say}</span> <button type="button" onClick=${read}>다시 읽기</button></p>`
          : form(panel)}
      <//>`, document.body)}
  `
}

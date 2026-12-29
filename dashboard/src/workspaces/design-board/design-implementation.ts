/** An operator shares a link with this draft's readers. The board never
 *  fetches the destination or includes it in a request to a Keeper. */
import { useId, useRef, useState, type ChangeEvent, type FormEvent } from 'react'
import { isHttpUrl } from '../../api/link-previews'
import { html } from '../../lib/html'
import { parseUrl } from '../../lib/parse-url'
import type { Draft } from './design-answers'
import type { Board } from './design-board'
import { troubleIn } from './design-store'

export const MAX_LINK = 2048

export function publicLink(value: string) {
  if (!isHttpUrl(value) || value.includes('\\')) return null
  const link = parseUrl(value)
  if (!link || link.username || link.password || !link.hostname || link.href.length > MAX_LINK) return null
  return link
}

export function ImplementationLink({ value }: { value: string }) {
  const link = publicLink(value)
  if (!link) return html`<span role="alert">구현 주소를 열 수 없습니다.</span>`
  return html`<a href=${link.href} title=${link.href} aria-label=${`구현 화면 · ${link.host}`}
    target="_blank" rel="noopener noreferrer">
    구현 화면<span className="db-link-host"> · ${link.host}</span> ↗
  </a>`
}

export function ImplementationEditor({ board, design, draft, hidden, onClose }: {
  board: Board; design: string; draft: Draft; hidden: boolean; onClose(): void
}) {
  const [previous] = useState(draft.implementation)
  const [input, setInput] = useState(previous ?? '')
  const [error, setError] = useState<{ target: string | null; say: string } | null>(null)
  const [saving, setSaving] = useState(false)
  const invalidId = useId()
  const errId = useId()
  const form = useRef<HTMLFormElement>(null)
  const pending = useRef(false)
  const changed = previous !== draft.implementation
  const link = publicLink(input.trim())
  const invalidUrl = !changed && input.trim() !== '' && !link
  const describedBy = [invalidUrl ? invalidId : null, !changed && error ? errId : null].filter(Boolean).join(' ') || undefined
  const disabled = saving || changed
  const canSave = !disabled && link !== null && link.href !== previous

  const update = async (target: string | null, mode: 'save' | 'reread') => {
    if (pending.current || changed) return
    pending.current = true
    setSaving(true)
    setError(null)
    try {
      let say = '현재 링크를 확인하지 못했습니다. 다시 읽어 주세요.'
      if (mode === 'save') {
        const id = { design, draft: draft.n }
        const result = target !== null
          ? await board.line.act('implementation', { ...id, previous, url: target })
          : previous && await board.line.act('unlink_implementation', { ...id, previous })
        if (!result) return
        if (result.kind !== 'done') say = result.say
      }
      // The write may have arrived even if its reply was lost. Do not show
      // a link as saved or removed until the next read confirms its value.
      await board.store.readDesign(design)
      // The board needs the new link even if this form has closed. A later
      // editor for the same draft owns its own input and close action.
      if (form.current === null) return
      const read = board.store.design(design).peek()
      const current = read.kind === 'known' && !troubleIn(read) && read.whole
        ? read.value.drafts.find(item => item.n === draft.n) : undefined
      if (current && (current.implementation ?? null) === target) onClose()
      else setError({ target, say })
    } finally {
      pending.current = false
      setSaving(false)
    }
  }

  return html`
    <form ref=${form} hidden=${hidden} className="db-hand db-reference" aria-label="구현 링크 편집" onSubmit=${(event: FormEvent) => {
      event.preventDefault()
      if (canSave) void update(link.href, 'save')
    }}>
      <strong>시안 ${draft.n} · 구현 링크</strong>
      <p>보드와 이 시안을 읽을 수 있는 Keeper에게 공유됩니다. 공개해도 되는 주소만 입력하세요.</p>
      <input type="url" aria-label="구현 화면 주소" placeholder="https://" autoFocus autoComplete="off"
        spellCheck=${false} autoCapitalize="off"
        aria-invalid=${invalidUrl || (!changed && error !== null)}
        aria-describedby=${describedBy}
        value=${input} disabled=${disabled} onInput=${({ currentTarget }: ChangeEvent<HTMLInputElement>) => {
          setInput(currentTarget.value)
          setError(null)
        }} />
      ${!saving && changed && html`<p role="alert">구현 링크가 바뀌었습니다. 편집을 닫고 최신 주소를 확인해 주세요.</p>`}
      ${invalidUrl && html`
        <p id=${invalidId} role="alert">사용자 정보가 없는 HTTP 또는 HTTPS 주소를 입력하세요. 최대 ${MAX_LINK}자입니다.</p>`}
      ${!changed && error && html`<p><span id=${errId} role="alert">${error.say}</span>
        ${' '}<button type="button" disabled=${saving} onClick=${() => { void update(error.target, 'reread') }}>다시 읽기</button>
      </p>`}
      <div className="db-reference-row">
        <button type="submit" className="db-key" disabled=${!canSave}>${saving ? '확인 중' : '링크 저장'}</button>
        ${previous && html`<button type="button" className="db-key db-soft" disabled=${disabled}
          onClick=${() => { void update(null, 'save') }}>연결 해제</button>`}
        <button type="button" className="db-key db-soft" disabled=${saving} onClick=${onClose}>닫기</button>
      </div>
    </form>`
}

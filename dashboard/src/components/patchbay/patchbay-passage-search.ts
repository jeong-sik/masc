import { useState, type FormEvent } from 'react'
import type { PatchbayPassagePageInput } from '../../__generated__/PatchbayCablePassagesQuery.graphql'
import { html } from '../../lib/html'

export type PassagePage = {
  readonly filters: Omit<PatchbayPassagePageInput, 'cursor'>
  readonly cursors: readonly string[]
}
export const newestPage: PassagePage = { filters: {}, cursors: [] }

function dateInput(at?: number | null) {
  if (at == null) return ''
  const date = new Date(at * 1000)
  return new Date(date.getTime() - date.getTimezoneOffset() * 60000).toISOString().slice(0, 16)
}

// Date controls use the reader's clock. The wire always carries Unix seconds.
export function PassageSearch({ page, open }: {
  readonly page: PassagePage
  readonly open: (next: PassagePage) => void
}) {
  const { filters } = page
  const [revision, reset] = useState(0)
  const submit = (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault()
    const form = event.currentTarget
    const fields = new FormData(form)
    const value = (key: string) => String(fields.get(key) ?? '').trim()
    const date = (key: string) => value(key) ? Date.parse(value(key)) / 1000 : null
    const since = date('since')
    const until = date('until')
    const end = form.querySelector<HTMLInputElement>('[name="until"]')
    if (since !== null && until !== null && since >= until) {
      end?.setCustomValidity('끝은 시작보다 늦어야 합니다.')
      end?.reportValidity()
      return
    }
    const kind = value('outcome')
    const outcome = kind === 'DELIVERED' || kind === 'UNDELIVERED' || kind === 'ALREADY_HELD' ? kind : null
    const search = value('search') || null
    open(search || since !== null || until !== null || outcome
      ? { filters: { since, until, outcome, search }, cursors: [] } : newestPage)
  }
  return html`
    <form key=${revision} className="pb-history-search" aria-label="실행 이력 검색" onSubmit=${submit}
      onInput=${(e: FormEvent<HTMLFormElement>) => e.currentTarget.querySelector<HTMLInputElement>('[name="until"]')?.setCustomValidity('')}>
      <label>기록 검색
        <input name="search" type="search" enterKeyHint="search" autoComplete="off" defaultValue=${filters.search ?? ''}
          placeholder="Keeper, 채널 ID, 대상, 사건 참조값" />
      </label>
      <label>전달 결과
        <select name="outcome" defaultValue=${filters.outcome ?? ''}>
          <option value="">전체</option>
          <option value="DELIVERED">전달</option>
          <option value="ALREADY_HELD">이미 받음</option>
          <option value="UNDELIVERED">미전달</option>
        </select>
      </label>
      <label>시작부터<input name="since" type="datetime-local" defaultValue=${dateInput(filters.since)} /></label>
      <label>끝 직전까지<input name="until" type="datetime-local" defaultValue=${dateInput(filters.until)} /></label>
      <button type="submit" className="pb-btn">검색</button>
      <button type="button" className="pb-btn" onClick=${() => {
        reset(value => value + 1)
        open(newestPage)
      }}>초기화</button>
    </form>
  `
}

export function PassagePages({ page, cursor, next, open }: {
  readonly page: PassagePage
  readonly cursor?: string | null
  readonly next?: string | null
  readonly open: (next: PassagePage) => void
}) {
  if (!next && !page.cursors.length) return null
  const index = Math.max(0, page.cursors.length - 1)
  return html`
    <nav className="pb-history-nav" aria-label="통과 기록 페이지">
      <button type="button" className="pb-btn" disabled=${!index}
        onClick=${() => open({ ...page, cursors: page.cursors.slice(0, -1) })}>이전 페이지</button>
      <span>${index + 1}쪽</span>
      <button type="button" className="pb-btn" disabled=${!next || !cursor}
        onClick=${() => next && cursor && open({
          ...page, cursors: page.cursors.length ? [...page.cursors, next] : [cursor, next],
        })}>다음 페이지</button>
      ${page.cursors.length > 0 && html`<button type="button" className="pb-btn"
        onClick=${() => open({ ...page, cursors: [] })}>최신 기록부터</button>`}
    </nav>
  `
}

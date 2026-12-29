/** Inspect a state or changed content at the selected draft and frame. */

import { useEffect, useRef, useState } from 'react'
import { html } from '../../lib/html'
import type { Results } from './design-answers'
import type { Board } from './design-board'
import type { Readings } from './design-line'
import type { Shelf } from './design-pictures'

const CASES = [
  { label: '포인터 올림', input: { state: 'hover' } },
  { label: '초점', input: { state: 'focus' } },
  { label: '누름', input: { state: 'pressed' } },
  { label: '열림', input: { state: 'open' } },
  { label: '선택됨', input: { state: 'checked' } },
  { label: '비활성', input: { state: 'disabled' } },
  { label: '잘못된 입력', input: { state: 'wrong' } },
  { label: '긴 문구', input: { stress: 'long' } },
  { label: '짧은 문구', input: { stress: 'short' } },
  { label: '빈 목록', input: { stress: 'empty' } },
  { label: '많은 항목', input: { stress: 'many' } },
  { label: '큰 글자', input: { stress: 'large' } },
] as const

type Outcome = Results['check_case']
const STATUS: Readonly<Record<Outcome['kind'], string>> = {
  measured: '검사 완료', missing: '검사 결과 없음', failed: '검사 실패',
}

function CasePicture({ shelf, sha, label }: { shelf: Shelf; sha: string; label: string }) {
  useEffect(() => shelf.want([sha]), [shelf, sha])
  const picture = shelf.picture(sha).value
  if (picture.kind === 'here') return html`<img src=${picture.url} alt=${label} style=${{ maxWidth: '100%', height: 'auto' }} />`
  return picture.kind === 'failed'
    ? html`<p role="alert">${picture.say}</p>`
    : html`<p role="status">그림을 읽고 있습니다.</p>`
}

export function DesignCases({ board, design, frame, side }: Omit<Readings['check_case'], 'case'> & { board: Board }) {
  const [pending, setPending] = useState<string>()
  const [results, setResults] = useState<Partial<Record<string, Outcome>>>({})
  const pendingRef = useRef(false)
  const mountedRef = useRef(true)

  useEffect(() => {
    mountedRef.current = true
    return () => { mountedRef.current = false }
  }, [])

  const run = async ({ label, input }: (typeof CASES)[number]) => {
    if (pendingRef.current) return
    pendingRef.current = true
    setPending(label)
    try {
      const reply = await board.line.read('check_case', { design, frame, side, case: input })
      if (!mountedRef.current) return
      const outcome: Outcome = reply.ok ? reply.value : { kind: 'failed', lines: [reply.error] }
      setResults(current => ({ ...current, [label]: outcome }))
    } catch {
      if (!mountedRef.current) return
      setResults(current => ({ ...current, [label]: { kind: 'failed', lines: ['검사 결과를 읽지 못했습니다.'] } }))
    } finally {
      pendingRef.current = false
      if (mountedRef.current) setPending(undefined)
    }
  }

  return html`
    <div className="db-hand db-findings" role="region" aria-label="상태와 콘텐츠 검사">
      <h2>상태와 콘텐츠 검사</h2>
      <ul>
        ${CASES.map(one => {
          const outcome = results[one.label]
          return html`<li key=${one.label}>
            <button type="button" className="db-key db-soft" disabled=${pending !== undefined}
              onClick=${() => void run(one)}>${one.label}</button>
            <span role="status">${pending === one.label ? '검사 중' : outcome ? STATUS[outcome.kind] : '아직 검사하지 않음'}</span>
            ${outcome && html`
              <ul>${outcome.lines.map((line, i) => html`<li key=${i}>${line}</li>`)}</ul>
              ${outcome.kind === 'measured' && html`
                <${CasePicture} shelf=${board.shelf} sha=${outcome.picture} label=${one.label} />`}`}
          </li>`
        })}
      </ul>
    </div>`
}

import { useLayoutEffect, useRef, useState } from 'react'
import { html } from '../../../../lib/html'
import type { Result } from '../../../../lib/result'
import { unixSecondsToDate } from '../../../../lib/format-time'
import { chosenPassage, referenceKey, type PassageRef } from '../../../../patchbay/study-reference'
import { linkPassage, origins, type Entry, type Study } from './ledger'

const outcomes = {
  delivered: '전달 또는 조건 통과', already_held: '이미 받은 건', undelivered: '전달 안 됨',
} as const

function Passage({ line }: { line: PassageRef }) {
  const when = unixSecondsToDate(line.at).toISOString()
  return html`
    <div className="ps-passage">
      <strong>${line.patchId} / ${line.cableId} · ${outcomes[line.outcome]}</strong>
      <div>${line.keeper ? '수신 대상 ' + line.keeper + ' · ' : ''}<time dateTime=${when}>${when}</time></div>
      <details>
        <summary>경로와 식별값</summary>
        <p>${line.fromJack} → ${line.toJack}</p>
        <p>배선 판본 <code>${line.patchRevision ?? '미기록'}</code></p>
        <p>사건 <code>${line.event}</code></p>
      </details>
    </div>
  `
}

export function PendingPassage() {
  const selected = chosenPassage.value
  if (!selected) return null
  return html`
    <section className="pc-box pc-stack" aria-label="연결할 신호">
      <h3>신호 추적에서 고른 기록</h3>
      <${Passage} line=${selected} />
      <small>출처와 업무를 직접 확인하세요. 같은 탭에서 비교를 열고 등록한 업무를 선택하면 연결할 수 있습니다.</small>
      <button type="button" className="pb-btn" onClick=${() => { chosenPassage.value = null }}>비교 근거 선택 해제</button>
    </section>
  `
}

export function PassageLinks({ study, row, write }: {
  study: Study; row: Entry; write: (result: Result<Study, string>) => void
}) {
  const selected = chosenPassage.value
  const lines = row.passages ?? []
  const [notice, note] = useState('')
  const status = useRef<HTMLParagraphElement>(null)
  useLayoutEffect(() => {
    if (notice) status.current?.focus()
  }, [notice, lines.length])
  if (!lines.length && !selected && !notice) return null

  const change = (line: PassageRef, action: 'add' | 'remove') => {
    if (action === 'add' && line !== chosenPassage.peek()) return
    const result = linkPassage(study, row, line, action)
    write(result)
    if (!result.ok) return
    if (action === 'add') chosenPassage.value = null
    note(action === 'add' ? '신호를 연결했습니다. 집계와 업무 상태는 그대로입니다.'
      : '업무에서 연결만 해제했습니다. 원본 신호는 그대로입니다.')
  }
  return html`
    <section className="pc-box pc-stack" aria-label="업무의 신호 근거">
      <h3>신호 근거 · ${lines.length}건</h3>
      <p>${origins[row.origin]} · ${row.id} · ${study.plan[row.arm]}</p>
      <small>직접 연결한 참조입니다. 출처와 원본을 대조하세요. 신호가 전달돼도 업무 처리와 채택은 따로 확인합니다.</small>
      ${notice && html`<p role="status" ref=${status} tabIndex=${-1}>${notice}</p>`}
      ${selected && html`
        <${Passage} line=${selected} />
        <button type="button" className="pb-btn" onClick=${() => change(selected, 'add')}>이 업무에 신호 연결</button>
      `}
      ${lines.map(line => html`
        <details key=${referenceKey(line)} className="ps-history">
          <summary>${line.patchId} / ${line.cableId} · ${outcomes[line.outcome]} · ${unixSecondsToDate(line.at).toISOString()}</summary>
          <${Passage} line=${line} />
          <button type="button" className="pb-btn" onClick=${() => change(line, 'remove')}>업무에서 신호 연결 해제</button>
        </details>
      `)}
    </section>
  `
}

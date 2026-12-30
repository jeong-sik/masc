import { useContext, useId, type ChangeEvent } from 'react'
import { html } from '../../../lib/html'
import type { ReadingResults } from './reading-results'
import type { RecordView } from './scene'
import { WorldReviews, type Decision } from './world-review'

const labels = { CHECKED: '확인함', LATER: '나중에 보기', UNREVIEWED: '미확인' }
const status = {
  unreadable: '내 표시를 읽지 못했습니다. 다시 읽어 주세요.',
  unknownEdition: '판을 대조할 수 없어 표시할 수 없습니다.',
  saving: '내 표시 저장 중…',
  CONFLICT: '다른 창에서 바뀌었습니다. 다시 읽어 주세요.',
  STALE: '판이나 권한이 바뀌었습니다. 다시 읽어 주세요.',
  UNAVAILABLE: '저장할 수 없습니다. 다시 읽어 주세요.',
  UNCERTAIN: '저장 여부가 불확실합니다. 다시 읽어 주세요.',
}

function personalStatus(decision: Decision) {
  return `나만 보는 표시 · ${labels[decision]}${decision === 'UNREVIEWED' ? '' : ' · 다시 누르면 취소'}`
}

export function ReviewControls({ row }: { row: RecordView }) {
  const reviews = useContext(WorldReviews)
  const notice = useId()
  if (!reviews?.enabled) return null
  const entry = reviews.lookup(row)
  // A personal store outage changes the status of these two buttons.
  // Removing them would also move the links below a still-readable claim.
  const decision = entry?.decision
  const phase = entry?.phase
  const { save } = reviews
  const blocked = !entry || !!phase || reviews.refreshing
  const message = !reviews.available ? status.unreadable
    : !entry ? status.unknownEdition
      : phase ? status[phase] : decision && personalStatus(decision)
  function action(value: Decision, label: string) {
    const pressed = decision === value
    return html`<button type="button" className="btn-ghost btn-sm" aria-pressed=${entry ? pressed : undefined}
      aria-disabled=${blocked} aria-describedby=${notice}
      onClick=${() => { if (!blocked) void save(row, pressed ? 'UNREVIEWED' : value) }}>
      <span aria-hidden="true">${pressed ? '✓' : ''}</span>${label}</button>`
  }
  // Error messages can wrap at different words. Measure each in the
  // same grid cell as the live text without announcing a second status.
  return html`<div className="wl-review" role="group" aria-label="내 표시">
    <div className="wl-actions">
      ${action('CHECKED', row.state === 'current' ? '이 판 확인' : '이 변경 확인')}
      ${action('LATER', '나중에 보기')}
    </div>
    <small id=${notice} role="status" data-warning=${!entry || (!!phase && phase !== 'saving')}
      data-reserve=${personalStatus('LATER')}>
      <span>${message}</span>
      ${Object.values(status).map(text => html`<span key=${text} aria-hidden="true" data-reserve=${text} />`)}
    </small>
  </div>`
}

export function ReviewChoice({ results }: { results: ReadingResults }) {
  if (!results.reviews?.enabled) return null
  const disabled = !results.reviews.available
  return html`<select aria-label="내 표시로 거르기" value=${results.reviewFilter}
    onChange=${(event: ChangeEvent<HTMLSelectElement>) => {
      const value = event.currentTarget.value
      if (value === 'ALL' || (!disabled && (value === 'CHECKED' || value === 'LATER' || value === 'UNREVIEWED'))) {
        results.filterReviews(value)
      }
    }}>
    <option value="ALL">내 표시 전체</option>
    <option value="UNREVIEWED" disabled=${disabled}>${labels.UNREVIEWED}</option>
    <option value="LATER" disabled=${disabled}>${labels.LATER}</option>
    <option value="CHECKED" disabled=${disabled}>${labels.CHECKED}</option>
  </select>`
}

export function ReviewLabel({ row, results }: { row: RecordView; results: ReadingResults }) {
  const entry = results.reviews?.lookup(row)
  if (!entry || entry.decision === 'UNREVIEWED') return null
  return html`<b className="wl-mark" data-review=${entry.decision}>
    ${entry.decision ? labels[entry.decision] : '표시 재확인'}</b>`
}

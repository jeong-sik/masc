import { html } from '../../lib/html'
import {
  useLayoutEffect,
  useRef,
  useState,
  type SyntheticEvent,
  type SubmitEvent as ReactSubmitEvent,
} from 'react'
import type { ProviderInputSnapshot } from '../../api/dashboard-provider-input'
import { providerInputPartLabel, type WireMessageRow } from './keeper-provider-input-parts'

const PAGE_SIZE = 6

export interface WireMessageTarget {
  readonly rowNumber: number
  readonly index?: number
}

function WireArchiveInputs({ row, snapshot, target, selectedIndex, onOpenInput }: {
  readonly row: WireMessageRow
  readonly snapshot: ProviderInputSnapshot
  readonly target?: WireMessageTarget
  readonly selectedIndex?: number
  readonly onOpenInput: (index: number) => void
}) {
  const selectedOffset = row.parts.findIndex((part) => part.index === selectedIndex)
  const selectedStart = selectedOffset < 0 ? 0 : Math.floor(selectedOffset / PAGE_SIZE) * PAGE_SIZE
  const [position, setPosition] = useState({ target, selectedStart, offset: selectedStart })
  const maxOffset = row.parts.length === 0 ? 0 : Math.floor((row.parts.length - 1) / PAGE_SIZE) * PAGE_SIZE
  const rawOffset = position.target === target && position.selectedStart === selectedStart ? position.offset : selectedStart
  const offset = Math.min(Math.max(0, rawOffset), maxOffset)
  return html`
    <ul className="kp-wire-inputs" aria-label="이 메시지의 보관 입력" role="list">
      ${row.parts.slice(offset, offset + PAGE_SIZE).map((part) => {
        const label = part.index === snapshot.automaticMemoryDigest?.partIndex ? '자동 기억'
          : part.index === snapshot.automaticWorldRecall?.partIndex ? '공유 기억' : providerInputPartLabel(part)
        return html`
          <li key=${part.index}>
            <button type="button" className="kp-reply-evidence-position tnum"
              aria-current=${part.index === selectedIndex ? 'true' : undefined}
              onClick=${() => onOpenInput(part.index)}>입력 ${String(part.index + 1).padStart(2, '0')} · ${label}</button>
          </li>
        `
      })}
    </ul>
    ${row.parts.length > PAGE_SIZE && html`
      <div className="kp-wire-input-pages" role="group" aria-label="이 메시지의 보관 입력 범위">
        <button type="button" className="btn-ghost" disabled=${offset === 0}
          onClick=${() => setPosition({ target, selectedStart, offset: Math.max(0, offset - PAGE_SIZE) })}>이전 입력</button>
        <span className="tnum">${offset + 1}–${Math.min(offset + PAGE_SIZE, row.parts.length)} / ${row.parts.length}</span>
        <button type="button" className="btn-ghost" disabled=${offset + PAGE_SIZE >= row.parts.length}
          onClick=${() => setPosition({ target, selectedStart, offset: Math.min(maxOffset, offset + PAGE_SIZE) })}>다음 입력</button>
      </div>
    `}
  `
}

export function KeeperReplyWireOrder({ rows, snapshot, omitted, target, selectedIndex, onOpenInput, onOpenRow }: {
  readonly rows: readonly WireMessageRow[]
  readonly snapshot: ProviderInputSnapshot
  readonly omitted: number
  readonly target?: WireMessageTarget
  readonly selectedIndex?: number
  readonly onOpenInput: (index: number) => void
  readonly onOpenRow: (rowNumber: number) => void
}) {
  const details = useRef<HTMLDetailsElement>(null)
  const summary = useRef<HTMLElement>(null)
  const rowField = useRef<HTMLInputElement>(null)
  const reached = useRef<WireMessageTarget | null>(null)
  const [open, setOpen] = useState(false)
  const [page, setPage] = useState(0)
  const pages = Math.ceil(rows.length / PAGE_SIZE)
  const activePage = Math.min(Math.max(0, page), Math.max(0, pages - 1))
  const start = activePage * PAGE_SIZE
  useLayoutEffect(() => {
    if (!target || !details.current) return
    details.current.open = true
    setOpen(true)
    setPage(Math.floor((target.rowNumber - 1) / PAGE_SIZE))
  }, [target])
  useLayoutEffect(() => {
    if (!target || !open || target === reached.current) return
    const row = details.current?.querySelector<HTMLElement>(`[data-keeper-wire-row="${target.rowNumber}"]`)
    if (!row) return
    reached.current = target
    const input = target.index !== undefined && target.index === selectedIndex
      ? row.querySelector<HTMLButtonElement>('button[aria-current="true"]') : null
    const destination = input ?? row
    destination.focus({ preventScroll: true })
    destination.scrollIntoView?.({ block: 'nearest', behavior: 'instant' })
  }, [target, open, activePage, selectedIndex])
  return html`
    <details className="kp-wire-order" ref=${details}
      onToggle=${(event: SyntheticEvent) => {
        const expanded = (event.currentTarget as HTMLDetailsElement).open
        setOpen(expanded)
        if (expanded && !target) summary.current?.scrollIntoView?.({ block: 'start', behavior: 'instant' })
      }}>
      <summary ref=${summary}>
        <span>제공자 요청 메시지</span>
        <span className="tnum">${rows.length.toLocaleString('ko-KR')}개</span>
      </summary>
      ${open && html`
        <div className="kp-wire-order-body">
          ${omitted > 0 && html`<p className="kp-wire-order-note">보관 메시지 ${omitted.toLocaleString('ko-KR')}개는 요청 메시지에서 생략됐습니다.</p>`}
          ${rows.length === 0 && html`<p className="kp-wire-order-note">요청 메시지가 0개로 기록됐습니다.</p>`}
          ${pages > 1 && html`
            <form className="kp-wire-jump" onSubmit=${(event: ReactSubmitEvent) => {
              event.preventDefault()
              const number = rowField.current?.valueAsNumber
              if (number !== undefined && Number.isInteger(number) && number >= 1 && number <= rows.length) onOpenRow(number)
            }}>
              <label>메시지 번호 <input type="number" min="1" max=${rows.length} required ref=${rowField} /></label>
              <button type="submit" className="btn-ghost">이동</button>
            </form>
          `}
          ${rows.length > 0 && html`
            <ol className="kp-wire-rows" role="list" aria-label="실제 요청 메시지 순서" start=${start + 1}>
              ${rows.slice(start, start + PAGE_SIZE).map((row) => html`
                <li key=${row.number} className="kp-wire-order-row" data-keeper-wire-row=${row.number} tabIndex=${-1}
                  aria-label=${`요청 메시지 ${String(row.number).padStart(2, '0')}`}>
                  <span className="kp-wire-ordinal tnum" aria-hidden="true">${String(row.number).padStart(2, '0')}</span>
                  <div className="kp-wire-order-source">
                    ${row.parts.length > 1 && html`<p>보관 입력 ${row.parts.length.toLocaleString('ko-KR')}개가 합쳐짐</p>`}
                    ${row.parts.length === 0 ? html`<p>대화 앞에 따로 넣은 시스템 메시지</p>` : html`
                      <${WireArchiveInputs} row=${row} snapshot=${snapshot} target=${target?.rowNumber === row.number ? target : undefined}
                        selectedIndex=${selectedIndex} onOpenInput=${onOpenInput} />
                    `}
                  </div>
                </li>
              `)}
            </ol>
          `}
          ${pages > 1 && html`
            <div className="kp-wire-order-pages" role="group" aria-label="요청 메시지 범위">
              <button type="button" className="btn-ghost" disabled=${activePage === 0} onClick=${() => setPage(Math.max(0, activePage - 1))}>이전 메시지</button>
              <span className="tnum">${start + 1}–${Math.min(start + PAGE_SIZE, rows.length)} / ${rows.length}</span>
              <button type="button" className="btn-ghost" disabled=${activePage + 1 >= pages} onClick=${() => setPage(Math.min(pages - 1, activePage + 1))}>다음 메시지</button>
            </div>
          `}
        </div>
      `}
    </details>
  `
}

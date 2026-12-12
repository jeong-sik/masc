import { useRef, type ChangeEvent, type FocusEvent, type KeyboardEvent } from 'react'
import { html } from '../../lib/html'
import { focusNavigationControl } from '../../lib/keyboard'

export interface CategoryChoice {
  readonly id: string
  readonly label: string
  readonly title?: string
  readonly href?: string
  readonly count?: number
  readonly edited?: number
}

interface CategoryNavProps {
  readonly items: readonly CategoryChoice[]
  readonly current: string
  readonly onSelect: (id: string) => void
  readonly drafts: number
  readonly applying: boolean
  readonly onDiscard: () => void
}

function counts(item: CategoryChoice) {
  if (item.count === undefined) return ''
  return item.edited ? `변경 ${item.edited} / ${item.count}` : String(item.count)
}

export function SettingsCategoryNav({ items, current, onSelect, drafts, applying, onDiscard }: CategoryNavProps) {
  const nav = useRef<HTMLElement>(null)
  const focusCurrent = () => {
    // Search results have no current category. Use the first visible control.
    const host = nav.current
    const candidates = host?.querySelectorAll<HTMLElement>('select, [aria-current="page"], .set-nav-btn')
    if (!candidates) return
    const visible = Array.from(candidates).filter((node) => node.getClientRects().length)
    const target = visible.find((node) => node.hasAttribute('aria-current')) ?? visible[0]
    target?.focus({ preventScroll: true })
  }
  const onBlur = (event: FocusEvent<HTMLElement>) => {
    if (!event.relatedTarget && !event.target.getClientRects().length) focusCurrent()
  }
  return html`
    <nav ref=${nav} className="set-card-b set-nav" aria-label="설정 카테고리" onBlur=${onBlur}>
      <select className="ap-select set-nav-mobile" data-testid="settings-mobile-nav"
        aria-label="설정 카테고리" value=${current}
        onChange=${(event: ChangeEvent<HTMLSelectElement>) => onSelect(event.currentTarget.value)}>
        ${!current && html`<option disabled value="">검색 결과 · 카테고리 선택</option>`}
        ${items.map((item) => html`
          <option key=${item.id} value=${item.id}>
            ${item.label}${item.count === undefined ? '' : ` (${counts(item)})`}
          </option>
        `)}
      </select>
      <div className="set-nav-desktop"
        onKeyDown=${(event: KeyboardEvent) => focusNavigationControl(event, '.set-nav-btn', 'vertical')}>
        ${items.map((item) => {
          const selected = current === item.id
          const attrs = {
            className: `set-nav-btn${selected ? ' is-active' : ''}`,
            'aria-current': selected ? 'page' : undefined,
            title: item.title,
          }
          if (item.href) return html`<a key=${item.id} ...${attrs} href=${item.href}>${item.label}</a>`
          return html`
            <button key=${item.id} type="button" ...${attrs} onClick=${() => onSelect(item.id)}>
              <span>${item.label}</span>
              ${item.count !== undefined && html`
                <span className=${`mono tnum set-nav-count${item.edited ? ' is-staged' : ''}`}>${counts(item)}</span>
              `}
            </button>
          `
        })}
      </div>
      ${drafts > 0 && html`
        <button type="button" className="btn-ghost set-unstage-all" disabled=${applying}
          onClick=${() => { focusCurrent(); onDiscard() }}>
          변경 모두 취소 (${drafts})
        </button>
      `}
    </nav>
  `
}

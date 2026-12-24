import { Fragment, useRef, type ChangeEvent, type FocusEvent, type KeyboardEvent, type MouseEvent } from 'react'
import { html } from '../../lib/html'
import { focusNavigationControl } from '../../lib/keyboard'

export interface CategoryChoice {
  readonly id: string
  readonly label: string
  /** The hash address of the page. */
  readonly href: string
  /** Fields that differ from this build's defaults. */
  readonly changed?: number
  /** Fields with an edit not saved yet. */
  readonly edited?: number
  /** Draws a line before this entry. */
  readonly dividerBefore?: boolean
}

interface CategoryNavProps {
  readonly items: readonly CategoryChoice[]
  readonly current: string
  readonly onSelect: (id: string) => void
}

/** What a page's badge says: unsaved edits first, then the fields that
 *  differ from the defaults. A page with neither shows no number. */
function badge(item: CategoryChoice): { readonly text: string; readonly spoken: string } | null {
  if (item.edited) return { text: `고침 ${item.edited}`, spoken: `저장하지 않은 변경 ${item.edited}개` }
  if (item.changed) return { text: String(item.changed), spoken: `기본값과 다른 값 ${item.changed}개` }
  return null
}

export function SettingsCategoryNav({ items, current, onSelect }: CategoryNavProps) {
  const nav = useRef<HTMLElement>(null)
  const focusCurrent = () => {
    // Search results have no current page. Use the first visible control.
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
    <nav ref=${nav} className="set-card-b set-nav" aria-label="설정 메뉴" onBlur=${onBlur}>
      <select className="ap-select set-nav-mobile" data-testid="settings-mobile-nav"
        aria-label="설정 메뉴" value=${current}
        onChange=${(event: ChangeEvent<HTMLSelectElement>) => onSelect(event.currentTarget.value)}>
        ${!current && html`<option disabled value="">검색 결과</option>`}
        ${items.map((item) => {
          const count = badge(item)
          return html`
            <option key=${item.id} value=${item.id}>
              ${item.label}${count ? ` (${count.spoken})` : ''}
            </option>
          `
        })}
      </select>
      <div className="set-nav-desktop"
        onKeyDown=${(event: KeyboardEvent) => focusNavigationControl(event, '.set-nav-btn', 'vertical')}>
        ${items.map((item) => {
          const selected = current === item.id
          const count = badge(item)
          return html`
            <${Fragment} key=${item.id}>
              ${item.dividerBefore && html`<div className="set-nav-divider" role="separator" />`}
              <a className=${`set-nav-btn${selected ? ' is-active' : ''}`} href=${item.href}
                aria-current=${selected ? 'page' : undefined}
                onClick=${(event: MouseEvent<HTMLAnchorElement>) => {
                  if (event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
                  event.preventDefault()
                  onSelect(item.id)
                }}>
                <span>${item.label}</span>
                ${count && html`
                  <span className=${`mono tnum set-nav-count${item.edited ? ' is-staged' : ''}`}>
                    <span aria-hidden="true">${count.text}</span>
                    <span className="sr-only">${count.spoken}</span>
                  </span>
                `}
              </a>
            <//>
          `
        })}
      </div>
    </nav>
  `
}

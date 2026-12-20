import { Fragment, useRef, type ChangeEvent, type FocusEvent, type KeyboardEvent } from 'react'
import { html } from '../../lib/html'
import { focusNavigationControl } from '../../lib/keyboard'

export interface CategoryChoice {
  readonly id: string
  readonly label: string
  readonly title?: string
  readonly href?: string
  /** Fields that differ from this build's defaults. */
  readonly changed?: number
  /** Fields with an edit not saved yet. */
  readonly edited?: number
  /** Draws a subtle separator before this entry (e.g. advanced section). */
  readonly dividerBefore?: boolean
}

interface CategoryNavProps {
  readonly items: readonly CategoryChoice[]
  readonly current: string
  readonly onSelect: (id: string) => void
}

/** What a category's badge says: unsaved edits first, then the fields that
 *  differ from the defaults. A category with neither shows no number. */
function badge(item: CategoryChoice): { readonly text: string; readonly spoken: string } | null {
  if (item.edited) return { text: `고침 ${item.edited}`, spoken: `저장하지 않은 변경 ${item.edited}개` }
  if (item.changed) return { text: String(item.changed), spoken: `기본값과 다른 값 ${item.changed}개` }
  return null
}

export function SettingsCategoryNav({ items, current, onSelect }: CategoryNavProps) {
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
          const attrs = {
            className: `set-nav-btn${selected ? ' is-active' : ''}`,
            'aria-current': selected ? 'page' : undefined,
            title: item.title,
          }
          const divider = item.dividerBefore
            ? html`<div className="set-nav-divider" role="separator" aria-hidden="true" />`
            : null
          if (item.href) return html`<${Fragment} key=${item.id}>${divider}<a ...${attrs} href=${item.href}>${item.label}</a><//>`
          const count = badge(item)
          return html`
            <${Fragment} key=${item.id}>
              ${divider}
              <button type="button" ...${attrs} onClick=${() => onSelect(item.id)}>
                <span>${item.label}</span>
                ${count && html`
                  <span className=${`mono tnum set-nav-count${item.edited ? ' is-staged' : ''}`}>
                    <span aria-hidden="true">${count.text}</span>
                    <span className="sr-only">${count.spoken}</span>
                  </span>
                `}
              </button>
            <//>
          `
        })}
      </div>
    </nav>
  `
}

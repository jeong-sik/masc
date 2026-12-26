import { useRef, type ChangeEvent, type FocusEvent, type KeyboardEvent, type MouseEvent } from 'react'
import { html } from '../../lib/html'
import { focusNavigationControl } from '../../lib/keyboard'
import { inGroups } from './settings-catalog'

export interface CategoryChoice {
  readonly id: string
  readonly label: string
  /** The hash address of the page. */
  readonly href: string
  /** Fields with an edit not saved yet. */
  readonly edited?: number
  /** The heading it stands under. An entry after the first part without one has a line before it. */
  readonly group: string | null
}

interface CategoryNavProps {
  readonly items: readonly CategoryChoice[]
  readonly current: string
  readonly onSelect: (id: string) => void
}

/** What is said of the edits on a page that are not saved yet. 「한눈에 보기」 lists the values that differ from the defaults. */
function badge(edited: number | undefined): { readonly text: string; readonly spoken: string } | null {
  return edited ? { text: `수정 ${edited}`, spoken: `저장하지 않은 변경 ${edited}개` } : null
}

export function EditedCount({ edited }: { readonly edited: number | undefined }) {
  const count = badge(edited)
  return count && html`
    <span className="mono tnum set-nav-count">
      <span aria-hidden="true">${count.text}</span>
      <span className="sr-only">${count.spoken}</span>
    </span>
  `
}

/** Opens a page here on a plain click. Any other click is the browser's own, such as one for a new tab. */
export const openHere = (open: () => void) => (event: MouseEvent<HTMLAnchorElement>) => {
  if (event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
  event.preventDefault()
  open()
}

export function SettingsCategoryNav({ items, current, onSelect }: CategoryNavProps) {
  const nav = useRef<HTMLElement>(null)
  const parts = inGroups(items)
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
        ${parts.map(({ title, items: entries }) => {
          const options = entries.map((item) => {
            const count = badge(item.edited)
            return html`
              <option key=${item.id} value=${item.id}>
                ${item.label}${count ? ` (${count.spoken})` : ''}
              </option>
            `
          })
          return title === null ? options : html`<optgroup key=${title} label=${title}>${options}</optgroup>`
        })}
      </select>
      <div className="set-nav-desktop"
        onKeyDown=${(event: KeyboardEvent) => focusNavigationControl(event, '.set-nav-btn', 'vertical')}>
        ${parts.map(({ title, items: entries }, at) => html`
          <div key=${title ?? entries[0]!.id} className="set-nav-part" role=${title === null ? undefined : 'group'} aria-label=${title ?? undefined}>
            ${title !== null ? html`<div className="set-nav-part-title" aria-hidden="true">${title}</div>`
              : at > 0 && html`<div className="set-nav-divider" role="separator" />`}
            ${entries.map((item) => {
              const selected = current === item.id
              return html`
                <a key=${item.id} className=${`set-nav-btn${selected ? ' is-active' : ''}`} href=${item.href}
                  aria-current=${selected ? 'page' : undefined}
                  onClick=${openHere(() => onSelect(item.id))}>
                  <span>${item.label}</span>
                  <${EditedCount} edited=${item.edited} />
                </a>
              `
            })}
          </div>
        `)}
      </div>
    </nav>
  `
}

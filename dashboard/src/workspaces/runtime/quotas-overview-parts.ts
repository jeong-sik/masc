/**
 * What every part of the Quotas overview shares: the read a part shows or
 * why it cannot, the frame of a part, and the toggle that opens the table
 * beside a chart.
 */

import { html } from '../../lib/html'
import type { ReactNode, ReactElement } from 'react'
import { OPERATOR_ACCOUNTS_ADMIN_ONLY } from './operator-accounts-read'

/** A read the overview shows, or why it cannot. */
export type OverviewRead<T> =
  | { readonly kind: 'ready'; readonly data: T }
  | { readonly kind: 'admin_only' }
  | { readonly kind: 'loading' }
  | { readonly kind: 'failed'; readonly message: string }
  | { readonly kind: 'unread'; readonly text: string }

export function readNotice<T>(read: Exclude<OverviewRead<T>, { kind: 'ready' }>): ReactElement {
  switch (read.kind) {
    case 'admin_only':
      return html`<p className="qo-note" role="status" data-testid="quota-accounts-admin-only">${OPERATOR_ACCOUNTS_ADMIN_ONLY}</p>`
    case 'loading':
      return html`<p className="qo-note">불러오는 중…</p>`
    case 'failed':
      return html`<p className="qo-note qo-note-failed" role="alert">${read.message}</p>`
    case 'unread':
      return html`<p className="qo-note">${read.text}</p>`
  }
}

/** A table toggle under a chart. */
export function TableToggle(props: { readonly open: boolean; readonly onToggle: () => void; readonly testId: string }) {
  return html`
    <button
      type="button"
      className="qo-table-toggle"
      aria-expanded=${props.open}
      data-testid=${props.testId}
      onClick=${props.onToggle}
    >${props.open ? '표 닫기' : '표로 보기'}</button>
  `
}

export function Section(props: {
  readonly title: string
  readonly aside?: ReactNode
  readonly testId: string
  readonly children: ReactNode
}) {
  return html`
    <section className="qo-section" data-testid=${props.testId} aria-label=${props.title}>
      <header className="qo-head">
        <h2>${props.title}</h2>
        ${props.aside !== undefined && props.aside !== false && html`<div className="qo-aside">${props.aside}</div>`}
      </header>
      ${props.children}
    </section>
  `
}

/**
 * What every part of the Quotas overview shares: the read a part shows or
 * why it cannot, the frame of a part, and the toggle that opens the table
 * beside a chart.
 */

import { html } from 'htm/preact'
import type { ComponentChildren, VNode } from 'preact'
import { OPERATOR_ACCOUNTS_ADMIN_ONLY } from './operator-accounts-read'

/** A read the overview shows, or why it cannot. */
export type OverviewRead<T> =
  | { readonly kind: 'ready'; readonly data: T }
  | { readonly kind: 'admin_only' }
  | { readonly kind: 'loading' }
  | { readonly kind: 'failed'; readonly message: string }
  | { readonly kind: 'unread'; readonly text: string }

export function readNotice<T>(read: Exclude<OverviewRead<T>, { kind: 'ready' }>): VNode {
  switch (read.kind) {
    case 'admin_only':
      return html`<p class="qo-note" role="status" data-testid="quota-accounts-admin-only">${OPERATOR_ACCOUNTS_ADMIN_ONLY}</p>`
    case 'loading':
      return html`<p class="qo-note">불러오는 중…</p>`
    case 'failed':
      return html`<p class="qo-note qo-note-failed" role="alert">${read.message}</p>`
    case 'unread':
      return html`<p class="qo-note">${read.text}</p>`
  }
}

/** A table toggle under a chart. */
export function TableToggle(props: { readonly open: boolean; readonly onToggle: () => void; readonly testId: string }) {
  return html`
    <button
      type="button"
      class="qo-table-toggle"
      aria-expanded=${props.open}
      data-testid=${props.testId}
      onClick=${props.onToggle}
    >${props.open ? '표 닫기' : '표로 보기'}</button>
  `
}

export function Section(props: {
  readonly title: string
  readonly aside?: ComponentChildren
  readonly testId: string
  readonly children: ComponentChildren
}) {
  return html`
    <section class="qo-section" data-testid=${props.testId} aria-label=${props.title}>
      <header class="qo-head">
        <h4>${props.title}</h4>
        ${props.aside !== undefined && props.aside !== false && html`<div class="qo-aside">${props.aside}</div>`}
      </header>
      ${props.children}
    </section>
  `
}

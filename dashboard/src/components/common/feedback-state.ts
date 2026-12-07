// FeedbackState primitives — consistent empty/loading/error messages.

import { html } from 'htm/preact'
import type { ComponentChildren } from 'preact'
import { tCommon } from '../../lib/copy'

export type FeedbackStateKind = 'empty' | 'loading' | 'error'

export interface FeedbackStateSummary {
  kind: FeedbackStateKind
  compact: boolean
  hasIcon: boolean
  hasAction: boolean
  hasDetail: boolean
}

export function summarizeFeedbackState(
  kind: FeedbackStateKind,
  options: {
    compact?: boolean
    icon?: unknown
    action?: unknown
    detail?: unknown
  } = {},
): FeedbackStateSummary {
  return {
    kind,
    compact: Boolean(options.compact),
    hasIcon: Boolean(options.icon),
    hasAction: Boolean(options.action),
    hasDetail: Boolean(options.detail),
  }
}

function feedbackStateAttrs(summary: FeedbackStateSummary) {
  return {
    'data-feedback-state': '',
    'data-feedback-kind': summary.kind,
    'data-feedback-compact': summary.compact,
    'data-feedback-has-icon': summary.hasIcon,
    'data-feedback-has-action': summary.hasAction,
    'data-feedback-has-detail': summary.hasDetail,
  }
}

interface EmptyStateProps {
  message?: string
  icon?: string
  action?: ComponentChildren
  class?: string
  compact?: boolean
  children?: ComponentChildren
}

export function EmptyState({
  message,
  icon,
  action,
  class: cx,
  compact,
  children,
}: EmptyStateProps) {
  const content = children ?? message
  const fallback = content ? content : tCommon('nothingToDisplay')
  const summary = summarizeFeedbackState('empty', { compact, icon, action })

  return html`
    <div
      class="ap-feedback flex flex-col items-center justify-center gap-2 text-center ${compact ? 'ap-feedback--compact py-4' : 'py-8'} text-sm text-[var(--color-fg-muted)] ${cx ?? ''}"
      role="status"
      ...${feedbackStateAttrs(summary)}
    >
      ${icon
        ? html`
            <span
              class="ap-feedback-badge inline-flex h-6 min-w-6 items-center justify-center rounded-[var(--r-0)] border border-[var(--color-border-subtle)] px-1 font-mono text-[10px]"
              aria-hidden="true"
              data-feedback-icon
            >
              ${icon}
            </span>
          `
        : null}
      <span class="leading-relaxed">${fallback}</span>
      ${action ?? null}
    </div>
  `
}

interface LoadingStateProps {
  class?: string
  children?: ComponentChildren
}

/** Loading indicator with a pulsing mono glyph. */
export function LoadingState({ class: cx, children }: LoadingStateProps) {
  const summary = summarizeFeedbackState('loading', { icon: true })
  return html`
    <div
      class="loading-state ap-feedback flex flex-col items-center py-8 text-sm ${cx ?? ''}"
      role="status"
      aria-live="polite"
      ...${feedbackStateAttrs(summary)}
    >
      <span
        class="ap-feedback-badge mb-3 inline-flex h-6 min-w-6 animate-pulse items-center justify-center rounded-[var(--r-0)] border border-[var(--color-border-subtle)] px-1 font-mono text-[10px] text-[var(--color-fg-accent)]"
        aria-hidden="true"
        data-feedback-icon
      >
        LD
      </span>
      <span>${children ? children : tCommon('loading')}</span>
    </div>
  `
}

interface ErrorStateProps {
  message: string
  class?: string
}

export function ErrorState({ message, class: cx }: ErrorStateProps) {
  const summary = summarizeFeedbackState('error', { icon: true })
  return html`
    <div
      class="ap-feedback-alert ap-feedback-alert--err flex items-start gap-2 rounded-[var(--r-1)] border border-[var(--err-border)] bg-[var(--err-soft)] px-4 py-3 text-sm text-[var(--err-fg)] ${cx ?? ''}"
      role="alert"
      ...${feedbackStateAttrs(summary)}
    >
      <span class="mt-0.5 inline-flex h-5 min-w-5 shrink-0 items-center justify-center rounded-[var(--r-0)] border border-[var(--err-border)] px-1 font-mono text-[10px]" aria-hidden="true" data-feedback-icon>
        ER
      </span>
      <span>${message || tCommon('errorOccurred')}</span>
    </div>
  `
}

// FeedbackState primitives — consistent empty/loading/error messages.

import { html } from '../../lib/html'
import type { ReactNode } from 'react'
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
  action?: ReactNode
  class?: string
  compact?: boolean
  children?: ReactNode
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
      className="ap-feedback flex flex-col items-center justify-center gap-2 text-center ${compact ? 'ap-feedback--compact py-4' : 'py-8'} text-sm text-[var(--color-fg-muted)] ${cx ?? ''}"
      role="status"
      ...${feedbackStateAttrs(summary)}
    >
      ${icon
        ? html`
            <span
              className="ap-feedback-mark inline-flex h-6 min-w-6 items-center justify-center rounded-[var(--radius-sm)] border border-[var(--color-border-subtle)] bg-[var(--bg-2)] px-1 font-mono"
              aria-hidden="true"
              data-feedback-icon
            >
              ${icon}
            </span>
          `
        : null}
      <span className="max-w-[46ch] leading-relaxed [text-wrap:pretty]">${fallback}</span>
      ${action ?? null}
    </div>
  `
}

interface LoadingStateProps {
  class?: string
  children?: ReactNode
}

/** Loading indicator with a pulsing mono glyph. */
export function LoadingState({ class: cx, children }: LoadingStateProps) {
  const summary = summarizeFeedbackState('loading', { icon: true })
  return html`
    <div
      className="loading-state ap-feedback flex flex-col items-center py-8 text-sm ${cx ?? ''}"
      role="status"
      aria-live="polite"
      ...${feedbackStateAttrs(summary)}
    >
      <span
        className="ap-feedback-mark mb-3 inline-flex h-6 min-w-6 animate-pulse items-center justify-center rounded-[var(--radius-sm)] border border-[var(--color-border-subtle)] bg-[var(--bg-2)] px-1 font-mono text-[var(--color-fg-accent)]"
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
      className="ap-feedback-alert ap-feedback-alert--err flex items-start gap-2 rounded-[var(--radius-md)] border border-[var(--err-border)] bg-[var(--err-soft)] px-4 py-3 text-sm text-[var(--err-fg)] ${cx ?? ''}"
      role="alert"
      ...${feedbackStateAttrs(summary)}
    >
      <span className="mt-0.5 inline-flex h-5 min-w-5 shrink-0 items-center justify-center rounded-[var(--radius-sm)] border border-[var(--err-border)] px-1 font-mono text-(length:--fs-10)" aria-hidden="true" data-feedback-icon>
        ER
      </span>
      <span className="min-w-0 flex-1 [overflow-wrap:anywhere]">${message || tCommon('errorOccurred')}</span>
    </div>
  `
}

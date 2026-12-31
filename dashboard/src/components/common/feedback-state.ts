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
      className="ap-feedback ap-feedback--empty${compact ? ' ap-feedback--compact' : ''}${cx ? ` ${cx}` : ''}"
      role="status"
      ...${feedbackStateAttrs(summary)}
    >
      ${icon
        ? html`
            <span
              className="ap-feedback-mark"
              aria-hidden="true"
              data-feedback-icon
            >
              ${icon}
            </span>
          `
        : null}
      <span className="ap-feedback-text">${fallback}</span>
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
      className="loading-state ap-feedback${cx ? ` ${cx}` : ''}"
      role="status"
      aria-live="polite"
      ...${feedbackStateAttrs(summary)}
    >
      <span
        className="ap-feedback-mark ap-feedback-mark--loading"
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
      className="ap-feedback-alert ap-feedback-alert--err${cx ? ` ${cx}` : ''}"
      role="alert"
      ...${feedbackStateAttrs(summary)}
    >
      <span className="ap-feedback-alert-mark" aria-hidden="true" data-feedback-icon>
        ER
      </span>
      <span className="ap-feedback-alert-msg">${message || tCommon('errorOccurred')}</span>
    </div>
  `
}

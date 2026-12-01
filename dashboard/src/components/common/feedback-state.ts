// FeedbackState primitives — consistent empty/loading/error messages.
//
// 1-tier (existing): EmptyState, LoadingState, ErrorState — single
// message. ErrorState is the catch-all for unstructured failures.
//
// 2-tier (added per design-system v0.4 cb-group-g SPEC §G3): split
// recoverable/fatal so callers can distinguish "tried-and-bounced,
// retry will likely work" from "session/connection broken, reload
// is the only path forward". Each tier exposes a primary action slot.

import { html } from 'htm/preact'
import type { ComponentChildren } from 'preact'
import { tCommon } from '../../lib/copy'
import { ActionButton } from './button'

export type FeedbackStateKind = 'empty' | 'loading' | 'error' | 'recoverable' | 'fatal'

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

interface ErrorRecoverableProps {
  /** One-line summary surfaced as the alert headline. */
  title: string
  /** Optional second line — caller-supplied context (timing, provider,
      retry count). Rendered in the muted secondary tone. */
  detail?: string
  /** Click handler for the inline retry action. When omitted the button
      is not rendered (caller may be queueing retries elsewhere). */
  onRetry?: () => void
  /** Override the retry button label. Default: localized "다시 시도" / "Retry". */
  retryLabel?: string
  class?: string
}

/** Soft / amber tier — the operation bounced through fallback paths
    and ended up in a state where another attempt will likely succeed
    (e.g. runtime exhausted at the selected provider, retry will rotate to a fallback). */
export function ErrorRecoverable({
  title,
  detail,
  onRetry,
  retryLabel,
  class: cx,
}: ErrorRecoverableProps) {
  const resolvedRetryLabel = retryLabel ?? tCommon('retry')
  const summary = summarizeFeedbackState('recoverable', {
    icon: true,
    action: onRetry,
    detail,
  })
  return html`
    <section
      role="alert"
      class="ap-feedback-alert ap-feedback-alert--warn flex flex-col gap-2 rounded-[var(--r-1)] border border-[var(--warn-border)] border-l-[3px] border-l-[var(--color-status-warn)] bg-[var(--warn-soft)] px-4 py-3 ${cx ?? ''}"
      ...${feedbackStateAttrs(summary)}
    >
      <div class="flex items-center gap-2">
        <span class="inline-flex h-5 min-w-5 shrink-0 items-center justify-center rounded-[var(--r-0)] border border-[var(--warn-border)] px-1 font-mono text-[10px] text-[var(--warn-fg)]" aria-hidden="true" data-feedback-icon>
          RT
        </span>
        <span class="text-2xs font-semibold uppercase tracking-[var(--track-caps)] text-[var(--warn-fg)]">
          ${tCommon('recoverable')}
        </span>
        ${onRetry ? html`
          <span class="ml-auto">
            <${ActionButton} variant="ghost" size="sm" onClick=${onRetry}>
              ${resolvedRetryLabel}
            <//>
          </span>
        ` : null}
      </div>
      <div class="text-sm text-[var(--color-fg-primary)]">${title}</div>
      ${detail ? html`<div class="text-2xs text-[var(--color-fg-muted)]">${detail}</div>` : null}
    </section>
  `
}

interface ErrorFatalProps {
  /** One-line summary surfaced as the alert headline. */
  title: string
  /** Optional second line — caller-supplied context (which connection,
      when it dropped, exhausted reconnect count). */
  detail?: string
  /** Click handler for the inline reload action. When omitted the
      button is not rendered (caller may have a different recovery
      surface like a top-level reload modal). */
  onReload?: () => void
  /** Override the reload button label. Default: localized "다시 불러오기" / "Reload". */
  reloadLabel?: string
  class?: string
}

/** Hard / bad tier — the underlying connection or session is gone and
    no retry of the in-flight operation will help. Reload is the path
    forward (e.g. event stream closed, auth token expired). */
export function ErrorFatal({
  title,
  detail,
  onReload,
  reloadLabel,
  class: cx,
}: ErrorFatalProps) {
  const resolvedReloadLabel = reloadLabel ?? tCommon('reload')
  const summary = summarizeFeedbackState('fatal', {
    icon: true,
    action: onReload,
    detail,
  })
  return html`
    <section
      role="alert"
      class="ap-feedback-alert ap-feedback-alert--err flex flex-col gap-2 rounded-[var(--r-1)] border border-[var(--err-border)] border-l-[3px] border-l-[var(--color-status-err)] bg-[var(--err-soft)] px-4 py-3 ${cx ?? ''}"
      ...${feedbackStateAttrs(summary)}
    >
      <div class="flex items-center gap-2">
        <span class="inline-flex h-5 min-w-5 shrink-0 items-center justify-center rounded-[var(--r-0)] border border-[var(--err-border)] px-1 font-mono text-[10px] text-[var(--err-fg)]" aria-hidden="true" data-feedback-icon>
          FT
        </span>
        <span class="text-2xs font-semibold uppercase tracking-[var(--track-caps)] text-[var(--err-fg)]">
          ${tCommon('fatal')}
        </span>
        ${onReload ? html`
          <span class="ml-auto">
            <${ActionButton} variant="danger" size="sm" onClick=${onReload}>
              ${resolvedReloadLabel}
            <//>
          </span>
        ` : null}
      </div>
      <div class="text-sm text-[var(--color-fg-primary)]">${title}</div>
      ${detail ? html`<div class="text-2xs text-[var(--color-fg-muted)]">${detail}</div>` : null}
    </section>
  `
}

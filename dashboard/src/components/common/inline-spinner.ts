// InlineSpinner — tiny border-based spinner that sits inline with text.
//
// Reference UIs (GitHub PR checks \"pending\" spinner, Vercel deployment
// log row inline spinner, Linear sync dot, Stripe in-flight inline):
// a small border-circle-with-transparent-top-border is the canonical
// \"something is happening right here\" indicator. Distinct from
// LoadingState (a large centered Loader2 with breathing workspace) and
// LivePulseDot (an animate-pulse state marker). This primitive is the
// spin-in-the-middle-of-a-sentence variant.
//
// This primitive pins the canonical 3 sizes + 2 tones via semantic
// `.ap-spinner` classes defined in `src/styles/primitives.css`.

import { html } from '../../lib/html'

export type InlineSpinnerSize = 'xs' | 'sm' | 'md'
export type InlineSpinnerTone = 'accent' | 'muted'

export interface InlineSpinnerSummary {
  readonly size: InlineSpinnerSize
  readonly tone: InlineSpinnerTone
  readonly hasSemanticLabel: boolean
  readonly hasCustomClass: boolean
  readonly hasTestId: boolean
  readonly ariaLabelLength: number
  readonly classNameLength: number
  readonly testIdLength: number
}

/** Pure: semantic size class for each variant. Exposed so a hot-path
    render (timeline rows, log tail, iterating progress lists) can
    compose the class once without mounting N components. */
export function inlineSpinnerSizeClass(size: InlineSpinnerSize = 'sm'): string {
  switch (size) {
    case 'xs': return 'ap-spinner--xs'
    case 'sm': return 'ap-spinner--sm'
    case 'md': return 'ap-spinner--md'
  }
}

/** Pure: semantic tone class. Accent is the default (\"I'm working
    on it\" confirmation); muted is the subtle \"background sync\"
    variant for when the spinner is secondary to the row it lives in. */
export function inlineSpinnerToneClass(tone: InlineSpinnerTone = 'accent'): string {
  return tone === 'accent' ? 'ap-spinner--accent' : 'ap-spinner--muted'
}

const BASE = 'ap-spinner'

/** Pure: full class string. Exposed so callers that wrap their own
    span (e.g. conditionally-rendered inside a denser flex row) stay
    pixel-identical to the primitive. */
export function inlineSpinnerClasses(
  size: InlineSpinnerSize = 'sm',
  tone: InlineSpinnerTone = 'accent',
  extra?: string,
): string {
  const parts = [BASE, inlineSpinnerSizeClass(size), inlineSpinnerToneClass(tone)]
  if (extra !== undefined && extra !== '') parts.push(extra)
  return parts.join(' ')
}

export function normalizeInlineSpinnerAriaLabel(ariaLabel?: string): string | undefined {
  const normalized = ariaLabel?.trim()
  return normalized === undefined || normalized === '' ? undefined : normalized
}

export function summarizeInlineSpinner({
  size = 'sm',
  tone = 'accent',
  className,
  ariaLabel,
  testId,
}: {
  size?: InlineSpinnerSize
  tone?: InlineSpinnerTone
  className?: string
  ariaLabel?: string
  testId?: string
}): InlineSpinnerSummary {
  const normalizedAriaLabel = normalizeInlineSpinnerAriaLabel(ariaLabel)
  return {
    size,
    tone,
    hasSemanticLabel: normalizedAriaLabel !== undefined,
    hasCustomClass: className !== undefined && className !== '',
    hasTestId: testId !== undefined && testId !== '',
    ariaLabelLength: normalizedAriaLabel?.length ?? 0,
    classNameLength: className?.length ?? 0,
    testIdLength: testId?.length ?? 0,
  }
}

export interface InlineSpinnerProps {
  size?: InlineSpinnerSize
  tone?: InlineSpinnerTone
  class?: string
  /** Override the decorative default. Setting a non-empty label flips to role=\"status\"
      (screen-reader announces the loading state) instead of
      aria-hidden. Use when the spinner is the ONLY indication of
      progress — otherwise a nearby text label already carries it. */
  ariaLabel?: string
  testId?: string
}

export function InlineSpinner({
  size = 'sm',
  tone = 'accent',
  class: cx,
  ariaLabel,
  testId,
}: InlineSpinnerProps) {
  const summary = summarizeInlineSpinner({
    size,
    tone,
    className: cx,
    ariaLabel,
    testId,
  })
  const normalizedAriaLabel = normalizeInlineSpinnerAriaLabel(ariaLabel)
  const cls = inlineSpinnerClasses(size, tone, cx)
  return html`<span
    className=${cls}
    role=${summary.hasSemanticLabel ? 'status' : undefined}
    aria-label=${normalizedAriaLabel}
    aria-hidden=${summary.hasSemanticLabel ? undefined : 'true'}
    data-inline-spinner
    data-inline-spinner-size=${summary.size}
    data-inline-spinner-tone=${summary.tone}
    data-inline-spinner-has-semantic-label=${summary.hasSemanticLabel}
    data-testid=${testId}
  ></span>`
}

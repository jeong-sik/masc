// ActionButton — reusable button with variant styles
// Replaces repeated inline button patterns across dashboard.
//
// Props are a strict whitelist — htm/preact function components do not
// implicitly spread unlisted props to children (see the parallel note
// in ../common/input.ts). If you want a new attribute to reach the
// <button>, add it to the interface AND forward it below. Missing
// entries silently drop, which is how the pre-refactor callers that
// passed `aria-busy` / `data-*` ended up rendering plain buttons and
// forced a couple of sites to fall back to raw <button>.

import { html } from 'htm/preact'
import type { ComponentChildren } from 'preact'
import { isNonEmptyString } from '../../lib/format-string'

export type ButtonVariant = 'primary' | 'ghost' | 'danger' | 'subtle' | 'ok' | 'warn'
export type ButtonSize = 'sm' | 'md' | 'lg'
export type ButtonType = 'button' | 'submit' | 'reset'
export type ButtonPressedState = 'unset' | 'true' | 'false'

export interface ActionButtonSummary {
  readonly variant: ButtonVariant
  readonly size: ButtonSize
  readonly type: ButtonType
  readonly block: boolean
  readonly disabled: boolean
  readonly busy: boolean
  readonly pressedState: ButtonPressedState
  readonly hasCustomClass: boolean
  readonly classNameLength: number
  readonly hasId: boolean
  readonly idLength: number
  readonly hasAriaLabel: boolean
  readonly ariaLabelLength: number
  readonly hasTitle: boolean
  readonly titleLength: number
  readonly hasTestId: boolean
  readonly testIdLength: number
  readonly hasOnClick: boolean
  readonly hasChildren: boolean
}

const SIZE_CLASSES: Record<ButtonSize, string> = {
  sm: 'btn-sm',
  md: 'btn-md',
  lg: 'btn-lg',
}

// Canonical OKLCH button classes defined in dashboard/src/styles/primitives.css
// backed by component-level token slots in dashboard/design-system/tokens/source.ts.
const VARIANT_CLASSES: Record<ButtonVariant, string> = {
  primary: 'btn-primary',
  ghost: 'btn-ghost',
  danger: 'btn-danger',
  subtle: 'btn-subtle',
  ok: 'btn-ok',
  warn: 'btn-warn',
}

const BASE = 'cursor-pointer transition-[background-color,border-color,box-shadow,opacity] duration-[var(--t-fast)]'

export interface ActionButtonProps {
  variant?: ButtonVariant
  size?: ButtonSize
  type?: ButtonType
  class?: string
  id?: string
  disabled?: boolean
  /** Full width */
  block?: boolean
  ariaLabel?: string
  /** Announce "busy" to assistive tech while an async op backed by
      this button is in flight. Pair with a disabled=${true} to lock
      the UI; the busy role informs AT, the disabled flag handles
      pointer events. */
  ariaBusy?: boolean
  /** Tab-like / toggle-like buttons that convey selection state.
      When true, applies aria-pressed=true plus a variant-specific
      visual override (see PRESSED_CLASSES). Use for tier filters,
      view toggles, and similar selection patterns where multiple
      buttons share a slot and one is "active". */
  pressed?: boolean
  /** Hover tooltip text (native browser title). */
  title?: string
  /** Rendered as `data-testid` so E2E / unit tests can target this
      button without coupling to visible text (which may be i18n'd). */
  testId?: string
  onClick?: (e: Event) => void
  children: ComponentChildren
}

function pressedState(pressed: boolean | undefined): ButtonPressedState {
  if (pressed === true) return 'true'
  if (pressed === false) return 'false'
  return 'unset'
}

export function summarizeActionButton({
  variant = 'primary',
  size = 'md',
  type = 'button',
  class: cx,
  id,
  disabled,
  block,
  ariaLabel,
  ariaBusy,
  pressed,
  title,
  testId,
  onClick,
  children,
}: ActionButtonProps): ActionButtonSummary {
  return {
    variant,
    size,
    type,
    block: block === true,
    disabled: disabled === true,
    busy: ariaBusy === true,
    pressedState: pressedState(pressed),
    hasCustomClass: isNonEmptyString(cx),
    classNameLength: cx?.length ?? 0,
    hasId: isNonEmptyString(id),
    idLength: id?.length ?? 0,
    hasAriaLabel: isNonEmptyString(ariaLabel),
    ariaLabelLength: ariaLabel?.length ?? 0,
    hasTitle: isNonEmptyString(title),
    titleLength: title?.length ?? 0,
    hasTestId: isNonEmptyString(testId),
    testIdLength: testId?.length ?? 0,
    hasOnClick: typeof onClick === 'function',
    hasChildren: children !== undefined && children !== null,
  }
}

export function ActionButton({
  variant = 'primary',
  size = 'md',
  type = 'button',
  class: cx,
  id,
  disabled,
  block,
  ariaLabel,
  ariaBusy,
  pressed,
  title,
  testId,
  onClick,
  children,
}: ActionButtonProps) {
  const cls = [
    BASE,
    VARIANT_CLASSES[variant],
    SIZE_CLASSES[size],
    block ? 'btn-block' : '',
    disabled ? 'opacity-50 pointer-events-none' : '',
    cx,
  ].filter(Boolean).join(' ')

  return html`
    <button
      type=${type}
      id=${id}
      class=${cls}
      onClick=${onClick}
      disabled=${disabled}
      aria-label=${ariaLabel}
      aria-busy=${ariaBusy === true ? 'true' : undefined}
      aria-pressed=${pressed === true ? 'true' : pressed === false ? 'false' : undefined}
      title=${title}
      data-testid=${testId}
      data-action-button
      data-variant=${variant}
      data-size=${size}
    >${children}</button>
  `
}

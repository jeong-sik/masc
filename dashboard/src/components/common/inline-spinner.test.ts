// @vitest-environment happy-dom
import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { render } from '@testing-library/react'
import { html } from '../../lib/html'
import {
  InlineSpinner,
  inlineSpinnerClasses,
  normalizeInlineSpinnerAriaLabel,
} from './inline-spinner'

describe('inlineSpinnerClasses (pure)', () => {
  it('extra class is appended (caller composition)', () => {
    expect(inlineSpinnerClasses('sm', 'accent', 'mr-2')).toContain('mr-2')
  })

  it('empty/undefined extra leaves no trailing whitespace', () => {
    expect(inlineSpinnerClasses('sm', 'accent', '')).not.toMatch(/\s$/)
    expect(inlineSpinnerClasses('sm', 'accent', undefined)).not.toMatch(/\s$/)
  })
})

describe('InlineSpinner component', () => {
  let container: HTMLElement
  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
  })
  afterEach(() => {
    render(null, { container })
    document.body.removeChild(container)
  })

  it('renders a span with data-inline-spinner + annotation attributes', () => {
    render(html`<${InlineSpinner} />`, { container })
    const el = container.querySelector('[data-inline-spinner]') as HTMLElement
    expect(el.tagName).toBe('SPAN')
    expect(el.getAttribute('data-inline-spinner-size')).toBe('sm')
    expect(el.getAttribute('data-inline-spinner-tone')).toBe('accent')
    expect(el.getAttribute('data-inline-spinner-has-semantic-label')).toBe('false')
    expect(el.hasAttribute('data-inline-spinner-class-length')).toBe(false)
  })

  it('size + tone reflect in data attributes', () => {
    render(html`<${InlineSpinner} size="md" tone="muted" />`, { container })
    const el = container.querySelector('[data-inline-spinner]') as HTMLElement
    expect(el.getAttribute('data-inline-spinner-size')).toBe('md')
    expect(el.getAttribute('data-inline-spinner-tone')).toBe('muted')
  })

  it('default (no ariaLabel) is decorative — aria-hidden, no role', () => {
    // Regression guard: most callers sit the spinner next to an inline
    // text label (\"loading...\"). Announcing role=\"status\" here AND the
    // surrounding text is duplicative; operators rarely need the
    // spinner itself read out loud.
    render(html`<${InlineSpinner} />`, { container })
    const el = container.querySelector('[data-inline-spinner]') as HTMLElement
    expect(el.getAttribute('aria-hidden')).toBe('true')
    expect(el.getAttribute('role')).toBeNull()
  })

  it('blank ariaLabel stays decorative', () => {
    render(html`<${InlineSpinner} ariaLabel="   " />`, { container })
    const el = container.querySelector('[data-inline-spinner]') as HTMLElement
    expect(el.getAttribute('aria-hidden')).toBe('true')
    expect(el.getAttribute('role')).toBeNull()
    expect(el.getAttribute('aria-label')).toBeNull()
    expect(el.getAttribute('data-inline-spinner-has-semantic-label')).toBe('false')
  })

  it('ariaLabel promotes to semantic: role="status" + no aria-hidden', () => {
    render(
      html`<${InlineSpinner} ariaLabel="  Loading tool metrics  " />`,
      { container },
    )
    const el = container.querySelector('[data-inline-spinner]')!
    expect(el.getAttribute('role')).toBe('status')
    expect(el.getAttribute('aria-label')).toBe('Loading tool metrics')
    expect(el.getAttribute('aria-hidden')).toBeNull()
    expect(el.getAttribute('data-inline-spinner-has-semantic-label')).toBe('true')
  })

  it('testId renders as data-testid', () => {
    render(
      html`<${InlineSpinner} class="mr-2" testId="refresh-spinner" />`,
      { container },
    )
    const el = container.querySelector('[data-testid="refresh-spinner"]')!
    expect(el).toBeTruthy()
    expect(el.className).toContain('mr-2')
  })

  it('normalizes aria labels for semantic use', () => {
    expect(normalizeInlineSpinnerAriaLabel()).toBeUndefined()
    expect(normalizeInlineSpinnerAriaLabel('')).toBeUndefined()
    expect(normalizeInlineSpinnerAriaLabel('   ')).toBeUndefined()
    expect(normalizeInlineSpinnerAriaLabel(' Loading ')).toBe('Loading')
  })
})

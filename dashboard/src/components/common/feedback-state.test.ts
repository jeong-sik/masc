// @vitest-environment happy-dom
import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { render } from '@testing-library/react'
import { html } from '../../lib/html'
import {
  EmptyState,
  ErrorState,
  LoadingState,
  summarizeFeedbackState,
} from './feedback-state'

describe('summarizeFeedbackState', () => {
  it('normalizes boolean state flags', () => {
    expect(
      summarizeFeedbackState('empty', {
        compact: true,
        icon: 'IN',
        action: html`<button>act</button>`,
      }),
    ).toEqual({
      kind: 'empty',
      compact: true,
      hasIcon: true,
      hasAction: true,
      hasDetail: false,
    })
  })
})

describe('FeedbackState base primitives', () => {
  let container: HTMLElement
  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
  })
  afterEach(() => {
    render(null, { container })
    document.body.removeChild(container)
  })

  it('publishes empty-state metadata', () => {
    render(
      html`<${EmptyState}
        icon="IN"
        message="No items"
        compact=${true}
        action=${html`<button>act</button>`}
      />`,
      { container },
    )
    const state = container.querySelector('[data-feedback-state]')
    expect(state?.getAttribute('data-feedback-kind')).toBe('empty')
    expect(state?.getAttribute('data-feedback-compact')).toBe('true')
    expect(state?.getAttribute('data-feedback-has-icon')).toBe('true')
    expect(state?.getAttribute('data-feedback-has-action')).toBe('true')
  })

  it('publishes loading metadata and mono glyph', () => {
    render(html`<${LoadingState}>Loading<//>`, { container })
    const state = container.querySelector('[data-feedback-state]')
    expect(state?.getAttribute('data-feedback-kind')).toBe('loading')
    expect(state?.getAttribute('data-feedback-has-icon')).toBe('true')
    expect(container.querySelector('[data-feedback-icon]')?.textContent).toContain('LD')
  })

  it('publishes error metadata and mono glyph', () => {
    render(html`<${ErrorState} message="bad" />`, { container })
    const state = container.querySelector('[data-feedback-state]')
    expect(state?.getAttribute('data-feedback-kind')).toBe('error')
    expect(state?.getAttribute('data-feedback-has-icon')).toBe('true')
    expect(container.querySelector('[data-feedback-icon]')?.textContent).toContain('ER')
  })
})

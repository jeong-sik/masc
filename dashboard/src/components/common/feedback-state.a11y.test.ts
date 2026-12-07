// @vitest-environment happy-dom
import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { render } from '@testing-library/react'
import { html } from '../../lib/html'
import { axe } from 'jest-axe'
import { EmptyState, LoadingState, ErrorState } from './feedback-state'

describe('FeedbackState a11y', () => {
  let container: HTMLElement
  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
  })
  afterEach(() => {
    render(null, { container })
    document.body.removeChild(container)
  })

  it('EmptyState passes axe', async () => {
    render(html`<${EmptyState} message="No items yet" />`, { container })
    expect(await axe(container)).toHaveNoViolations()
  })

  it('EmptyState compact + icon passes axe', async () => {
    render(html`<${EmptyState} icon="📭" message="Inbox is empty" compact=${true} />`, { container })
    expect(await axe(container)).toHaveNoViolations()
  })

  it('LoadingState passes axe', async () => {
    render(html`<${LoadingState}>로딩 중<//>`, { container })
    expect(await axe(container)).toHaveNoViolations()
  })

  it('ErrorState passes axe', async () => {
    render(html`<${ErrorState} message="Network unavailable" />`, { container })
    expect(await axe(container)).toHaveNoViolations()
  })
})

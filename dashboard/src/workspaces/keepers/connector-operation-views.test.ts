// @vitest-environment jsdom
import { cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, describe, expect, it } from 'vitest'
import { html } from '../../lib/html'
import type { ActionStep } from './connector-model'
import { ActionSteps } from './connector-operation-views'

afterEach(cleanup)

describe('ActionSteps keyboard scrollability', () => {
  it('makes the scrollable step list keyboard-focusable with its accessible name while preserving native list semantics', () => {
    const steps: readonly ActionStep[] = [
      { number: '1', name: 'Checkout', status: 'ok', elapsed: '2s' },
      { number: '2', name: 'Build', status: 'failed', elapsed: '14s' },
      { number: '3', name: 'Notify', status: 'skipped' },
    ]
    const view = render(html`<${ActionSteps} steps=${steps} />`)

    const list = view.getByRole('list', { name: '작업 단계' })
    expect(list.tagName).toBe('OL')
    expect(list.tabIndex).toBe(0)
    expect(list.getAttribute('role')).toBeNull()
    expect(view.getAllByRole('listitem')).toHaveLength(1)

    fireEvent.click(view.getByRole('button', { name: '전체 3단계 보기' }))
    expect(view.getAllByRole('listitem')).toHaveLength(3)
    expect(view.getByRole('list', { name: '작업 단계' }).tabIndex).toBe(0)
  })
})

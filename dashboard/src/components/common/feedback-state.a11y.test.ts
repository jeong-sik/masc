// @vitest-environment happy-dom
import { fireEvent, render } from '@testing-library/react'
import { axe } from 'jest-axe'
import { expect, it, vi } from 'vitest'
import { h } from '../../lib/html'
import { EmptyState, ErrorState, LoadingState } from './feedback-state'

it('exposes an empty inbox action, a read in progress and a failed read', async () => {
  const read = vi.fn()
  const retry = 'Read again'
  const empty = 'Empty inbox'
  const loading = 'Reading inbox'
  const failure = 'Inbox unavailable'
  const view = render(h(EmptyState, {
    message: empty,
    compact: true,
    icon: '📭',
    action: h('button', { type: 'button', onClick: read }, retry),
  }))
  expect(view.getByRole('status').textContent).toContain(empty)
  expect(await axe(view.container)).toHaveNoViolations()
  expect(read).not.toHaveBeenCalled()
  fireEvent.click(view.getByRole('button', { name: retry }))
  expect(read).toHaveBeenCalled()

  view.rerender(h(LoadingState, {}, loading))
  expect(view.queryByRole('button')).toBeNull()
  expect(view.getByRole('status').textContent).toContain(loading)
  expect(await axe(view.container)).toHaveNoViolations()

  view.rerender(h(ErrorState, { message: failure }))
  expect(view.queryByRole('status')).toBeNull()
  expect(view.getByRole('alert').textContent).toContain(failure)
  expect(await axe(view.container)).toHaveNoViolations()
})

// @vitest-environment happy-dom
import { act, fireEvent, render, waitFor } from '@testing-library/react'
import { expect, it, vi } from 'vitest'
import { h } from '../lib/html'
import { currentRoute, resetRouterForTests } from '../routes/router'
import { makePendingAsk } from '../test-support/pending-ask'
import { FastApprovalStrip } from './fast-approval-strip'
import { pendingAsks, resetShellStateForTests } from './shell-state'

vi.mock('./ask-strip-panel', () => { throw new Error('the server has no such file') })

it('opens the question in the Inbox when the form cannot be loaded', async () => {
  resetShellStateForTests()
  resetRouterForTests('/observability/pulse')
  pendingAsks.value = [makePendingAsk({ askId: 'ask-7' })]
  const view = render(h(FastApprovalStrip, {}))
  await act(async () => { fireEvent.click(view.getByRole('button', { name: /Shift\+J$/ })) })
  await waitFor(() => expect(currentRoute.value.path).toBe('/work/inbox/ask-7'))
})

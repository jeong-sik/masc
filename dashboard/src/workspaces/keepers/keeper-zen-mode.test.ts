// @vitest-environment jsdom
import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { resetRouterForTests } from '../../routes/router'
import { resetShellStateForTests, viewportWidth } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { RoutedScreen } from '../../test-support/routed-screen'
import { KeepersWorkspace } from './index'

function json(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), { status, headers: { 'Content-Type': 'application/json' } })
}

describe('KeepersWorkspace roster zen collapse (Alt+B)', () => {
  beforeEach(() => {
    localStorage.clear()
    resourceCache.clearAll()
    resetAuthStateForTests()
    resetShellStateForTests()
    bumpSessionEpoch()
    viewportWidth.value = 1280
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-zen' })
    resetRouterForTests('/keepers/alpha/chat')
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/api/v1/keepers') || url.includes('/keepers')) {
        return json({
          keepers: [{
            name: 'alpha',
            phase: 'running',
            status: 'running',
            health: 'healthy',
            paused: false,
            keepalive_running: true,
            ownership: { kind: 'operator' },
            runtime_id: 'openai.gpt',
            activation_mode: 'autonomous',
            active_turn: null,
            attention: { state: 'clear' },
          }],
        })
      }
      if (url.includes('/graphql')) {
        return json({ errors: [{ message: 'not mocked in zen test' }] }, 200)
      }
      return json({ data: {} })
    }))
  })

  afterEach(() => {
    cleanup()
    localStorage.clear()
    resourceCache.clearAll()
    vi.unstubAllGlobals()
    resetAuthStateForTests()
    resetShellStateForTests()
    resetRouterForTests()
  })

  it('collapses and expands the roster via buttons and Alt+B while ignoring editable targets', async () => {
    const view = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="alpha" entityId="alpha" entityTab="chat" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const root = await waitFor(() => {
      const el = view.container.querySelector('.kp-root')
      expect(el).not.toBeNull()
      return el!
    })
    expect(root.getAttribute('data-roster-collapsed')).toBeNull()

    const collapseBtn = view.getByTestId('keeper-roster-collapse-btn')
    fireEvent.click(collapseBtn)
    expect(root.getAttribute('data-roster-collapsed')).toBe('true')
    expect(localStorage.getItem('masc:keeper-roster-collapsed:v1')).toBe('1')

    // Alt+B inside an editable input must NOT toggle zen mode (macOS IME/symbol safety).
    const input = document.createElement('input')
    document.body.appendChild(input)
    input.focus()
    fireEvent.keyDown(input, { key: 'b', code: 'KeyB', altKey: true })
    expect(root.getAttribute('data-roster-collapsed')).toBe('true')
    input.remove()

    // Alt+B outside editable inputs restores the roster.
    fireEvent.keyDown(window, { key: 'b', code: 'KeyB', altKey: true })
    expect(root.getAttribute('data-roster-collapsed')).toBeNull()
    expect(localStorage.getItem('masc:keeper-roster-collapsed:v1')).toBe('0')

    // Alt+B again collapses the roster and shows the expand button.
    fireEvent.keyDown(window, { key: 'b', code: 'KeyB', altKey: true })
    expect(root.getAttribute('data-roster-collapsed')).toBe('true')
    const expandBtn = await waitFor(() => view.getByTestId('keeper-roster-expand-btn'))
    fireEvent.click(expandBtn)
    expect(root.getAttribute('data-roster-collapsed')).toBeNull()
  })
})

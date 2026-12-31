// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { Component, type ReactNode } from 'react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetObserverStateForTests } from '../../core/observer'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { CodeLoadError, loadFailureShown } from '../../lib/lazy-component'
import { ROUTE } from '../../routes/paths'
import { resetRouterForTests } from '../../routes/router'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { makeKeepersRosterGqlEnvelope, makeKeepersTurnsGqlEnvelope } from '../../test-support/keepers-graphql'
import { graphqlOperation } from '../../test-support/graphql-request'

const chunkControl = vi.hoisted(() => ({
  failChat: false,
  failPersonal: false,
  failSplitWall: false,
  failAlphaTab: false,
  failCodeOutline: false,
  failPaletteFiles: false,
}))

vi.mock('./keeper-chat-tab', async () => {
  if (chunkControl.failChat) throw new TypeError('Failed to fetch keeper-chat-tab chunk')
  return {
    KeeperChatTab: ({ keeper }: { readonly keeper: { readonly name: string } }) =>
      html`<div data-testid="mock-keeper-chat-tab">chat:${keeper.name}</div>`,
  }
})

vi.mock('./personal-keepers-workspace', async () => {
  if (chunkControl.failPersonal) throw new TypeError('Failed to fetch personal-keepers-workspace chunk')
  return {
    PersonalKeepersWorkspace: ({ scopeSlot }: { readonly scopeSlot?: ReactNode }) =>
      html`<div data-testid="mock-personal-keepers">${scopeSlot}<span>personal-ready</span></div>`,
  }
})

vi.mock('./keeper-split-wall', async () => {
  if (chunkControl.failSplitWall) throw new TypeError('Failed to fetch keeper-split-wall chunk')
  return {
    KeeperSplitWall: ({ pinnedNames }: { readonly pinnedNames: readonly string[] }) =>
      html`<div data-testid="mock-split-wall">wall:${pinnedNames.join(',')}</div>`,
  }
})

vi.mock('../../components/common/alphatab-score', async () => {
  if (chunkControl.failAlphaTab) throw new TypeError('Failed to fetch alphatab-score chunk')
  return {
    AlphaTexScoreView: ({ source }: { readonly source: string }) =>
      html`<div data-testid="mock-alphatex-view">${source}</div>`,
  }
})

vi.mock('./keeper-code-outline', async () => {
  if (chunkControl.failCodeOutline) throw new TypeError('Failed to fetch keeper-code-outline chunk')
  return {
    KeeperSourcePayload: ({ payload }: { readonly payload: { readonly source: { readonly path: string } } }) =>
      html`<div data-testid="mock-code-outline">${payload.source.path}</div>`,
  }
})

vi.mock('../../components/palette-files', async () => {
  if (chunkControl.failPaletteFiles) throw new TypeError('Failed to fetch palette-files chunk')
  return {
    PaletteFiles: () => html`<div data-testid="mock-palette-files">palettes-ready</div>`,
  }
})

import { RichCodePreviewCard } from '../../components/common/rich-code-preview'
import { ThemePicker } from '../../shell/theme-picker'
import { KeepersWorkspace } from './index'
import { ToolPayloadSection } from './keeper-chat-tool-section'
import { splitWallStorageKey } from './keeper-split-wall-state'

class LazyTestBoundary extends Component<
  { readonly children?: ReactNode },
  { readonly error: Error | null }
> {
  override state: { readonly error: Error | null } = { error: null }

  static getDerivedStateFromError(error: Error) {
    return { error }
  }

  override componentDidCatch(error: Error): void {
    loadFailureShown(error)
  }

  override render() {
    if (this.state.error !== null) {
      const isCode = this.state.error instanceof CodeLoadError
      return html`
        <div data-testid="lazy-error-card" data-code-load-error=${isCode ? 'true' : 'false'}>
          <span role="alert">${this.state.error.message}</span>
          <button type="button" onClick=${() => this.setState({ error: null })}>다시 시도</button>
        </div>
      `
    }
    return this.props.children
  }
}

function makeKeepersFetch() {
  const keepers = [
    { name: 'alpha', status: 'active', phase: 'running', health: 'ok', ownership: 'operator' },
    { name: 'beta', status: 'active', phase: 'running', health: 'ok', ownership: 'operator' },
  ]
  return vi.fn<typeof fetch>(async (input, init) => {
    const url = String(input)
    const op = graphqlOperation(url, init)
    if (op === 'KeeperRosterRelayQuery' || op === 'KeeperRosterNamesQuery') {
      return Response.json(makeKeepersRosterGqlEnvelope({ keepers }))
    }
    if (op === 'KeeperTurnsRelayQuery') {
      return Response.json(makeKeepersTurnsGqlEnvelope({ keepers: [] }))
    }
    if (op === 'KeeperIdentityConnectionsQuery') {
      return Response.json({ data: { keeperIdentityConnections: [] } })
    }
    if (op === 'KeeperChannelBindingsQuery') {
      return Response.json({ data: { gateConnectors: [] } })
    }
    if (op === 'KeeperAddonSubscriptionsQuery') {
      return Response.json({ data: { keeperAddonSubscriptions: [] } })
    }
    if (op === 'KeeperToolApprovalModesQuery') {
      return Response.json({
        data: { keeperToolApprovalModes: { defaultMode: 'AUTO', overrides: [], restoreError: null } },
      })
    }
    if (url.endsWith('/health/ready')) {
      return Response.json({ ready: true, account_mode: 'Multi_account' })
    }
    return Response.json({ operations: [], errors: [], configuration_removals: [], configuration_errors: [] })
  })
}

function makeRoute(overrides: Partial<{
  path: string
  subroute: string
  entityId: string | undefined
  entityTab: string | undefined
  query: Record<string, string>
}> = {}) {
  return {
    path: overrides.path ?? ROUTE.keepers,
    workspace: 'keepers' as const,
    subroute: overrides.subroute ?? '',
    entityId: overrides.entityId,
    entityTab: overrides.entityTab,
    query: overrides.query ?? {},
    access: 'member' as const,
    defaultProvenance: 'LIVE SSE' as const,
  }
}

describe('Phase 2 5A lazy-loading chunk error and retry boundaries', () => {
  beforeEach(() => {
    chunkControl.failChat = false
    chunkControl.failPersonal = false
    chunkControl.failSplitWall = false
    chunkControl.failAlphaTab = false
    chunkControl.failCodeOutline = false
    chunkControl.failPaletteFiles = false
    localStorage.clear()
    sessionStorage.clear()
    resetAuthStateForTests()
    resetObserverStateForTests()
    resourceCache.clearAll()
    resetRouterForTests(ROUTE.keepers)
    resetShellStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin', accountId: 'admin-1' })
    vi.spyOn(console, 'error').mockImplementation(() => {})
    vi.stubGlobal('fetch', makeKeepersFetch())
  })

  afterEach(() => {
    cleanup()
    localStorage.clear()
    sessionStorage.clear()
    vi.unstubAllGlobals()
    vi.restoreAllMocks()
  })

  it('bubbles CodeLoadError from lazy KeeperChatTab and recovers on retry preserving keeper route', async () => {
    chunkControl.failChat = true
    const route = makeRoute({ path: '/keepers/alpha/chat', entityId: 'alpha', entityTab: 'chat' })
    const view = render(html`
      <${LazyTestBoundary}>
        <${KeepersWorkspace}
          route=${route}
          subroute=""
          entityId="alpha"
          entityTab="chat"
          onNavigate=${vi.fn()}
          onInspect=${vi.fn()}
        />
      <//>
    `)

    const errCard = await view.findByTestId('lazy-error-card')
    expect(errCard.getAttribute('data-code-load-error')).toBe('true')

    chunkControl.failChat = false
    fireEvent.click(screen.getByRole('button', { name: '다시 시도' }))

    const chat = await view.findByTestId('mock-keeper-chat-tab')
    expect(chat.textContent).toBe('chat:alpha')
  })

  it('bubbles CodeLoadError from lazy PersonalKeepersWorkspace and recovers on retry', async () => {
    chunkControl.failPersonal = true
    const route = makeRoute({ path: '/keepers', query: { scope: 'personal' } })
    const view = render(html`
      <${LazyTestBoundary}>
        <${KeepersWorkspace}
          route=${route}
          subroute=""
          onNavigate=${vi.fn()}
          onInspect=${vi.fn()}
        />
      <//>
    `)

    const errCard = await view.findByTestId('lazy-error-card')
    expect(errCard.getAttribute('data-code-load-error')).toBe('true')

    chunkControl.failPersonal = false
    fireEvent.click(screen.getByRole('button', { name: '다시 시도' }))

    const personal = await view.findByTestId('mock-personal-keepers')
    expect(personal.textContent).toContain('personal-ready')
  })

  it('bubbles CodeLoadError from lazy KeeperSplitWall on ?view=wall deep link and recovers on retry', async () => {
    chunkControl.failSplitWall = true
    const storageKey = splitWallStorageKey(authSession.peek(), 'operator')
    if (!storageKey) throw new Error('Expected splitWallStorageKey for signed-in admin')
    sessionStorage.setItem(storageKey, JSON.stringify({ pinned: ['alpha', 'beta'], layout: '2-pane', active: true }))

    const route = makeRoute({ path: '/keepers', query: { view: 'wall' } })
    const view = render(html`
      <${LazyTestBoundary}>
        <${KeepersWorkspace}
          route=${route}
          subroute=""
          onNavigate=${vi.fn()}
          onInspect=${vi.fn()}
        />
      <//>
    `)

    const errCard = await view.findByTestId('lazy-error-card')
    expect(errCard.getAttribute('data-code-load-error')).toBe('true')

    chunkControl.failSplitWall = false
    fireEvent.click(screen.getByRole('button', { name: '다시 시도' }))

    const wall = await view.findByTestId('mock-split-wall')
    expect(wall.textContent).toBe('wall:alpha,beta')
  })

  it('falls back to raw source with retry when lazy AlphaTexScoreView fails to load', async () => {
    chunkControl.failAlphaTab = true
    const source = '\\title "Riff" . 0.6 2.6'
    const view = render(html`<${RichCodePreviewCard} kind="alphatex" source=${source} />`)

    const errCard = await view.findByTestId('alphatex-load-error-card')
    expect(errCard.querySelector('[role="alert"]')).not.toBeNull()
    expect(errCard.querySelector('pre code')?.textContent).toContain(source)

    chunkControl.failAlphaTab = false
    fireEvent.click(view.getByRole('button', { name: '다시 시도' }))

    const recovered = await view.findByTestId('mock-alphatex-view')
    expect(recovered.textContent).toBe(source)
  })

  it('keeps raw tool output visible with retry when lazy KeeperSourcePayload fails to load', async () => {
    chunkControl.failCodeOutline = true
    const payloadJson = JSON.stringify({
      path: 'src/demo.ts',
      content: 'export const x = 1\n',
      start_line: 1,
      total_lines: 1,
    })
    const view = render(html`
      <${ToolPayloadSection}
        sectionKey="sec-1"
        label="결과"
        text=${payloadJson}
        keeperName="alpha"
        expansion=${{
          sections: { 'sec-1': { folded: false } },
          setSection: vi.fn(),
          copiedSection: null,
          copySection: vi.fn(async () => {}),
        }}
        results=${{ loadMore: vi.fn(async () => {}), request: vi.fn(async () => {}) }}
        canReadPrivate=${true}
      />
    `)

    const errBox = await view.findByTestId('tool-source-load-error')
    expect(errBox.querySelector('[role="alert"]')).not.toBeNull()
    expect(view.container.querySelector('pre')?.textContent).toContain('src/demo.ts')

    chunkControl.failCodeOutline = false
    fireEvent.click(view.getByRole('button', { name: '다시 시도' }))

    const outline = await view.findByTestId('mock-code-outline')
    expect(outline.textContent).toBe('src/demo.ts')
  })

  it('keeps ThemeChoices usable in ThemePicker dialog when lazy PaletteFiles fails to load', async () => {
    chunkControl.failPaletteFiles = true
    render(html`<${ThemePicker} />`)
    const trigger = screen.getByRole('button')
    await act(async () => { fireEvent.click(trigger) })

    const dialog = screen.getByRole('dialog')
    expect(dialog.querySelector('button[data-theme-option="dark"]')).not.toBeNull()
    await waitFor(() => expect(shellToasts.value.length).toBeGreaterThanOrEqual(1))

    // Choosing a theme still works despite PaletteFiles failing to load.
    fireEvent.click(dialog.querySelector<HTMLButtonElement>('button[data-theme-option="light"]')!)
    expect(screen.queryByRole('dialog')).toBeNull()
  })
})

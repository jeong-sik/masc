// @vitest-environment jsdom

import { html } from '../../lib/html'
import { act, render } from '@testing-library/react'
import { RelayEnvironmentProvider } from 'react-relay'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import {
  resetObserverStateForTests,
  startObserverStream,
  stopObserverStream,
} from '../../core/observer'
import {
  getRelayEnvironment,
  resetRelayEnvironmentForTest,
} from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { RoutedScreen } from '../../test-support/routed-screen'
import { observerHeaders } from '../../../fixtures/observer/headers'
import { WikiTab } from './wiki-tab'

type Fixture = Record<string, unknown>
type GraphqlCall = { readonly op: string; readonly variables: Fixture }

function jsonResponse(body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status: 200,
    headers: { 'content-type': 'application/json' },
  })
}

function parseGraphql(input: RequestInfo | URL, init?: RequestInit): GraphqlCall | null {
  const url = String(input)
  if (!url.startsWith('/graphql')) return null
  if (typeof init?.body === 'string') {
    const body = JSON.parse(init.body) as { operationName?: string; variables?: Fixture }
    return { op: body.operationName ?? '', variables: body.variables ?? {} }
  }
  const parsed = new URL(url, 'http://dashboard.test')
  const raw = parsed.searchParams.get('variables')
  return {
    op: parsed.searchParams.get('operationName') ?? '',
    variables: raw ? JSON.parse(raw) as Fixture : {},
  }
}

async function settle(rounds = 10): Promise<void> {
  for (let i = 0; i < rounds; i++) {
    await act(async () => {
      await new Promise((resolve) => setTimeout(resolve, 0))
    })
  }
}

function wikiPage(number: number, overrides: Fixture = {}): Fixture {
  const slug = `page-${String(number).padStart(3, '0')}`
  return {
    __typename: 'WikiPage',
    id: btoa(`WikiPage:${slug}`),
    slug,
    file: `${slug}.md`,
    title: `Page ${String(number).padStart(3, '0')}`,
    summary: `Summary ${number}`,
    source: 'OBSERVATION',
    author: 'librarian',
    created: '2026-11-01',
    updated: `2026-12-${String((number % 28) + 1).padStart(2, '0')}`,
    revision: 1,
    tags: ['shared'],
    backlinkCount: 0,
    outgoingLinkCount: 0,
    sourcesCount: 0,
    hearsayCount: 0,
    sha256: `sha-${slug}`,
    ...overrides,
  }
}

function wikiDetail(slug: string, overrides: Fixture = {}): Fixture {
  return {
    ...wikiPage(Number(slug.slice(-3)), overrides),
    detail: {
      __typename: 'WikiPageDetail',
      bodyMarkdown: `Body of ${slug}`,
      outgoingLinks: [],
      embeds: [],
      backlinks: [],
      lintFindings: [],
    },
  }
}

function indexPayload(pages: readonly Fixture[], hasNextPage: boolean): Fixture {
  const last = pages[pages.length - 1]
  return {
    __typename: 'WikiIndex',
    pagesTotal: 75,
    pagesReadable: 75,
    pagesUnreadable: 0,
    pages: {
      __typename: 'WikiPageConnection',
      totalCount: pages.length,
      edges: pages.map((node) => ({ __typename: 'WikiPageEdge', cursor: `cursor-${String(node.slug)}`, node })),
      pageInfo: {
        __typename: 'PageInfo',
        hasNextPage,
        hasPreviousPage: false,
        startCursor: pages.length === 0 ? null : `cursor-${String(pages[0]?.slug)}`,
        endCursor: last ? `cursor-${String(last.slug)}` : null,
      },
    },
    tags: [{ __typename: 'WikiTagCount', tag: 'shared', count: 75 }],
    sources: [
      { __typename: 'WikiSourceCount', source: 'DIRECT_EXPERIENCE', count: 0 },
      { __typename: 'WikiSourceCount', source: 'RESEARCH', count: 1 },
      { __typename: 'WikiSourceCount', source: 'EXPERIMENT', count: 0 },
      { __typename: 'WikiSourceCount', source: 'OBSERVATION', count: 74 },
    ],
    lint: { __typename: 'WikiLint', totalFindings: 0 },
  }
}

function rows(container: HTMLElement): HTMLElement[] {
  return [...container.querySelectorAll<HTMLElement>('.kn-row-btn')]
}

describe('WikiTab Relay index', () => {
  let container: HTMLDivElement
  const originalFetch = globalThis.fetch

  beforeEach(() => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin' })
    resetObserverStateForTests()
    resetRelayEnvironmentForTest()
    resourceCache.clearAll()
    vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockReturnValue(100_000)
    vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockReturnValue(1_200)
    container = document.createElement('div')
    document.body.appendChild(container)
    window.history.replaceState(null, '', '#/knowledge/wiki')
  })

  afterEach(() => {
    stopObserverStream()
    render(null, { container })
    container.remove()
    globalThis.fetch = originalFetch
    vi.restoreAllMocks()
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    resetAuthStateForTests()
    resetObserverStateForTests()
  })

  async function mount(): Promise<void> {
    act(() => {
      render(
        html`
          <${RelayEnvironmentProvider} environment=${getRelayEnvironment()}>
            <${RoutedScreen}
              screen=${WikiTab}
              subroute="wiki"
              onNavigate=${vi.fn()}
              onInspect=${vi.fn()}
            />
          <//>
        `,
        { container },
      )
    })
    await settle()
  }

  it('loads 50 then 25 through the Connection and refetches filters and sort on the server', async () => {
    const calls: GraphqlCall[] = []
    const research = wikiPage(76, { source: 'RESEARCH', title: 'Research only' })
    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const call = parseGraphql(input, init)
      if (!call) return Promise.resolve(jsonResponse({}))
      calls.push(call)
      if (call.op === 'WikiTabIndexQuery') {
        return Promise.resolve(jsonResponse({
          data: {
            wikiIndex: indexPayload(
              Array.from({ length: 50 }, (_, index) => wikiPage(index + 1)),
              true,
            ),
          },
        }))
      }
      if (call.op === 'WikiPageListPaginationQuery') {
        const filtered = call.variables.source === 'RESEARCH' || call.variables.tag === 'shared'
          || call.variables.sort === 'TITLE' || call.variables.sort === 'RANK'
        if (filtered) {
          return Promise.resolve(jsonResponse({ data: { wikiIndex: indexPayload([research], false) } }))
        }
        return Promise.resolve(jsonResponse({
          data: {
            wikiIndex: indexPayload(
              Array.from({ length: 25 }, (_, index) => wikiPage(index + 51)),
              false,
            ),
          },
        }))
      }
      if (call.op === 'WikiPageDetailQuery') {
        return Promise.resolve(jsonResponse({
          data: {
            wikiPage: wikiDetail(
              String(call.variables.slug),
              call.variables.slug === 'page-076'
                ? { title: 'Research only', source: 'RESEARCH' }
                : {},
            ),
          },
        }))
      }
      return Promise.resolve(jsonResponse({ data: {} }))
    }) as typeof fetch

    await mount()
    expect(rows(container)).toHaveLength(50)
    expect(calls[0]).toMatchObject({
      op: 'WikiTabIndexQuery',
      variables: { count: 50, sort: 'UPDATED' },
    })

    const next = [...container.querySelectorAll<HTMLButtonElement>('button')]
      .find((button) => button.textContent?.includes('다음 페이지'))
    expect(next).toBeDefined()
    act(() => next?.click())
    await settle()
    expect(rows(container)).toHaveLength(75)
    expect(calls.some((call) => call.op === 'WikiPageListPaginationQuery'
      && call.variables.count === 25 && call.variables.cursor === 'cursor-page-050')).toBe(true)

    const source = container.querySelector<HTMLSelectElement>('select[aria-label="출처 필터"]')!
    act(() => {
      source.value = 'research'
      source.dispatchEvent(new Event('change', { bubbles: true }))
    })
    await settle()
    expect(rows(container)).toHaveLength(1)
    expect(container.textContent).toContain('Research only')
    expect(calls.some((call) => call.op === 'WikiPageListPaginationQuery'
      && call.variables.source === 'RESEARCH')).toBe(true)

    const sort = container.querySelector<HTMLSelectElement>('select[aria-label="페이지 정렬"]')!
    act(() => {
      sort.value = 'title'
      sort.dispatchEvent(new Event('change', { bubbles: true }))
    })
    await settle()
    expect(calls.some((call) => call.op === 'WikiPageListPaginationQuery'
      && call.variables.sort === 'TITLE')).toBe(true)

    const tag = container.querySelector<HTMLSelectElement>('select[aria-label="태그 필터"]')!
    act(() => {
      tag.value = 'shared'
      tag.dispatchEvent(new Event('change', { bubbles: true }))
    })
    await settle()
    expect(calls.some((call) => call.op === 'WikiPageListPaginationQuery'
      && call.variables.tag === 'shared')).toBe(true)
    expect(tag.textContent).toContain('shared (75)')
  })

  it('shows an index failure and retries with a fresh network read', async () => {
    let indexCalls = 0
    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const call = parseGraphql(input, init)
      if (call?.op === 'WikiTabIndexQuery') {
        indexCalls += 1
        if (indexCalls === 1) {
          return Promise.resolve(jsonResponse({ errors: [{ message: 'wiki index unavailable' }] }))
        }
        return Promise.resolve(jsonResponse({ data: { wikiIndex: indexPayload([wikiPage(1)], false) } }))
      }
      if (call?.op === 'WikiPageDetailQuery') {
        return Promise.resolve(jsonResponse({ data: { wikiPage: wikiDetail('page-001') } }))
      }
      return Promise.resolve(jsonResponse({ data: {} }))
    }) as typeof fetch

    await mount()
    expect(container.textContent).toContain('wiki index unavailable')
    const retry = container.querySelector<HTMLButtonElement>('[data-testid="wiki-index-retry"]')
    expect(retry).not.toBeNull()
    act(() => retry?.click())
    await settle()
    expect(indexCalls).toBe(2)
    expect(rows(container)).toHaveLength(1)
    expect(container.textContent).not.toContain('wiki index unavailable')
  })

  it('coalesces repeated Wiki change frames into one mounted index revalidation', async () => {
    let indexCalls = 0
    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const call = parseGraphql(input, init)
      if (call?.op === 'WikiTabIndexQuery') {
        indexCalls += 1
        return Promise.resolve(jsonResponse({ data: { wikiIndex: indexPayload([wikiPage(1)], false) } }))
      }
      if (call?.op === 'WikiPageDetailQuery') {
        return Promise.resolve(jsonResponse({ data: { wikiPage: wikiDetail('page-001') } }))
      }
      return Promise.resolve(jsonResponse({ data: {} }))
    }) as typeof fetch
    await mount()
    expect(indexCalls).toBe(1)

    const encoder = new TextEncoder()
    let events!: ReadableStreamDefaultController<Uint8Array>
    const stream = new ReadableStream<Uint8Array>({
      start(controller) {
        events = controller
      },
    })
    const running = startObserverStream({
      fetchImpl: async () => new Response(stream, { status: 200, headers: observerHeaders }),
      autoReconnect: false,
    })
    await act(async () => {
      events.enqueue(encoder.encode('event: tui_v2_dataset_changed\ndata: {"dataset":"wiki"}\n\n'))
      events.enqueue(encoder.encode('event: tui_v2_dataset_changed\ndata: {"dataset":"wiki_updated"}\n\n'))
      events.close()
      await running
    })
    await settle()
    expect(indexCalls).toBe(2)
  })
})

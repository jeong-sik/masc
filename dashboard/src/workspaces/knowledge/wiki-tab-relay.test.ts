// @vitest-environment jsdom

import { html } from '../../lib/html'
import { act, fireEvent, render, within } from '@testing-library/react'
import { RelayEnvironmentProvider } from 'react-relay'
import { afterEach, beforeEach, describe, expect, it, onTestFinished, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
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
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { RoutedScreen } from '../../test-support/routed-screen'
import { observerHeaders } from '../../../fixtures/observer/headers'
import { WikiTab } from './wiki-tab'
import { computeMarkdownLineDiff } from './wiki-diff'
import type { WikiComparisonRequest } from './wiki-diff-worker'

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

/** Opens a stream, and returns what sends the frame of a saved Wiki page on it. */
async function openWikiStream(): Promise<() => void> {
  const encoder = new TextEncoder()
  let events!: ReadableStreamDefaultController<Uint8Array>
  const stream = new ReadableStream<Uint8Array>({ start(controller) { events = controller } })
  void startObserverStream({
    fetchImpl: async () => new Response(stream, { status: 200, headers: observerHeaders }),
    autoReconnect: false,
  })
  await settle()
  return () => {
    events.enqueue(encoder.encode('event: tui_v2_dataset_changed\ndata: {"dataset":"wiki"}\n\n'))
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

function lintPayload(broken: readonly string[]): Fixture {
  return {
    __typename: 'WikiIndex',
    lint: {
      __typename: 'WikiLint',
      totalFindings: broken.length,
      counts: broken.length > 0 ? [{ __typename: 'WikiLintCount', kind: 'BROKEN_LINK', count: broken.length }] : [],
      duplicateTitleCandidates: [],
      findings: broken.map((slug) => ({
        __typename: 'WikiLintFinding',
        kind: 'BROKEN_LINK',
        subject: slug,
        page: slug,
        line: 1,
        target: `gone-from-${slug}`,
        reason: `broken link in ${slug}`,
      })),
    },
  }
}

function logPayload(slugs: readonly string[]): Fixture {
  return {
    __typename: 'WikiLog',
    totalLines: slugs.length,
    unknownAction: 0,
    unreadableLine: 0,
    limit: 100,
    entries: slugs.map((slug, index) => ({
      __typename: 'WikiLogEntry',
      idx: index,
      writtenAt: '2026-12-01T00:00:00Z',
      action: 'create',
      revision: 1,
      page: slug,
      author: 'librarian',
      note: null,
    })),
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
    bumpSessionEpoch()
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
    resetShellStateForTests()
    container.remove()
    globalThis.fetch = originalFetch
    vi.unstubAllGlobals()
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

  it('loads 50 then 25 through the Connection, and asks the server for every filter and sort', async () => {
    const calls: GraphqlCall[] = []
    const research = wikiPage(76, { source: 'RESEARCH', title: 'Research only' })
    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const call = parseGraphql(input, init)
      if (!call) return Promise.resolve(jsonResponse({}))
      calls.push(call)
      if (call.op === 'WikiTabIndexQuery') {
        const filtered = call.variables.source === 'RESEARCH' || call.variables.tag === 'shared'
          || call.variables.sort === 'TITLE' || call.variables.sort === 'RANK'
        return Promise.resolve(jsonResponse({
          data: {
            wikiIndex: filtered
              ? indexPayload([research], false)
              : indexPayload(Array.from({ length: 50 }, (_, index) => wikiPage(index + 1)), true),
          },
        }))
      }
      if (call.op === 'WikiPageListPaginationQuery') {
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
      source.value = 'RESEARCH'
      source.dispatchEvent(new Event('change', { bubbles: true }))
    })
    await settle()
    expect(rows(container)).toHaveLength(1)
    expect(container.textContent).toContain('Research only')
    expect(calls.some((call) => call.op === 'WikiTabIndexQuery'
      && call.variables.source === 'RESEARCH')).toBe(true)

    const sort = container.querySelector<HTMLSelectElement>('select[aria-label="페이지 정렬"]')!
    act(() => {
      sort.value = 'TITLE'
      sort.dispatchEvent(new Event('change', { bubbles: true }))
    })
    await settle()
    expect(calls.some((call) => call.op === 'WikiTabIndexQuery'
      && call.variables.sort === 'TITLE')).toBe(true)

    const tag = container.querySelector<HTMLSelectElement>('select[aria-label="태그 필터"]')!
    act(() => {
      tag.value = 'shared'
      tag.dispatchEvent(new Event('change', { bubbles: true }))
    })
    await settle()
    expect(calls.some((call) => call.op === 'WikiTabIndexQuery'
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
    const retry = container.querySelector<HTMLButtonElement>('[data-testid="read-state"] button')!
    act(() => retry.click())
    await settle()
    expect(indexCalls).toBe(2)
    expect(rows(container)).toHaveLength(1)
    expect(container.textContent).not.toContain('wiki index unavailable')
  })

  it('keeps the page being written and its cursor when the list comes, and when it can no longer be read', async () => {
    const answers: ((body: unknown) => void)[] = []
    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const call = parseGraphql(input, init)
      if (call?.op === 'WikiTabIndexQuery') {
        return new Promise<Response>((resolve) => { answers.push((body) => resolve(jsonResponse(body))) })
      }
      return Promise.resolve(jsonResponse({ data: {} }))
    }) as typeof fetch

    await mount()
    act(() => container.querySelector<HTMLButtonElement>('button[data-opens-detail]')!.click())
    await settle()
    const body = container.querySelector<HTMLTextAreaElement>('textarea')!
    act(() => body.focus())

    answers[0]!({ data: { wikiIndex: indexPayload([wikiPage(1)], false) } })
    await settle()
    expect(rows(container)).toHaveLength(1)
    expect(document.activeElement).toBe(body)

    const source = container.querySelector<HTMLSelectElement>('select[aria-label="출처 필터"]')!
    act(() => {
      source.value = 'RESEARCH'
      source.dispatchEvent(new Event('change', { bubbles: true }))
    })
    await settle()
    answers[1]!({ errors: [{ message: 'wiki index unavailable' }] })
    await settle()
    expect(container.textContent).toContain('wiki index unavailable')
    expect(rows(container)).toHaveLength(0)
    expect(document.activeElement).toBe(body)
  })

  it.each([
    ['part of the list', true],
    ['the whole list', false],
  ])('keeps the page that is open when %s is read again without it', async (_name, hasNextPage) => {
    let listed = [1, 2, 3]
    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const call = parseGraphql(input, init)
      if (call?.op === 'WikiTabIndexQuery') {
        const wikiIndex = indexPayload(listed.map((number) => wikiPage(number)), hasNextPage)
        return Promise.resolve(jsonResponse({
          data: { wikiIndex: hasNextPage ? wikiIndex : { ...wikiIndex, pagesTotal: listed.length, pagesReadable: listed.length } },
        }))
      }
      if (call?.op === 'WikiPageDetailQuery') {
        return Promise.resolve(jsonResponse({ data: { wikiPage: wikiDetail(String(call.variables.slug)) } }))
      }
      return Promise.resolve(jsonResponse({ data: {} }))
    }) as typeof fetch
    const pageSaved = await openWikiStream()
    await mount()
    expect(container.textContent).toContain('Body of page-001')
    act(() => rows(container)[2]!.click())
    await settle()
    expect(container.textContent).toContain('Body of page-003')

    // A newer page pushes the open one off the end of the list, or the open one was removed.
    listed = [4, 1, 2]
    pageSaved()
    await vi.waitFor(async () => {
      await settle(1)
      expect(rows(container)[0]!.textContent).toContain('Page 004')
    }, { timeout: 5_000 })
    await settle()
    expect(container.textContent).toContain('Body of page-003')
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
    const pageSaved = await openWikiStream()
    const opened = indexCalls

    pageSaved()
    pageSaved()
    await vi.waitFor(() => expect(indexCalls).toBe(opened + 1), { timeout: 5_000 })
    await settle()
    expect(indexCalls).toBe(opened + 1)
  })

  it('reads the list once more when a page was saved while it was being read for the first time', async () => {
    const answers: ((pages: readonly Fixture[]) => void)[] = []
    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const call = parseGraphql(input, init)
      if (call?.op === 'WikiTabIndexQuery') {
        return new Promise<Response>((resolve) => {
          answers.push((pages) => resolve(jsonResponse({ data: { wikiIndex: indexPayload(pages, false) } })))
        })
      }
      if (call?.op === 'WikiPageDetailQuery') {
        return Promise.resolve(jsonResponse({ data: { wikiPage: wikiDetail(String(call.variables.slug)) } }))
      }
      return Promise.resolve(jsonResponse({ data: {} }))
    }) as typeof fetch
    const pageSaved = await openWikiStream()
    await mount()
    expect(answers).toHaveLength(1)
    const invalidated = vi.spyOn(resourceCache, 'invalidateTopics')
    pageSaved()
    await vi.waitFor(() => expect(invalidated).toHaveBeenCalled(), { timeout: 5_000 })

    answers[0]!([wikiPage(1)])
    await vi.waitFor(() => expect(answers).toHaveLength(2), { timeout: 5_000 })
    answers[1]!([wikiPage(1), wikiPage(2)])
    await settle()
    expect(rows(container)).toHaveLength(2)
  })

  it('shows a page that was saved while the list, the lint report or the log was closed', async () => {
    let saved = [1]
    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const call = parseGraphql(input, init)
      const slugs = saved.map((number) => String(wikiPage(number).slug))
      if (call?.op === 'WikiTabIndexQuery') {
        return Promise.resolve(jsonResponse({ data: { wikiIndex: indexPayload(saved.map((number) => wikiPage(number)), false) } }))
      }
      if (call?.op === 'WikiTabLintQuery') return Promise.resolve(jsonResponse({ data: { wikiIndex: lintPayload(slugs) } }))
      if (call?.op === 'WikiLogPanelQuery') return Promise.resolve(jsonResponse({ data: { wikiLog: logPayload(slugs) } }))
      if (call?.op === 'WikiPageDetailQuery') {
        return Promise.resolve(jsonResponse({ data: { wikiPage: wikiDetail(String(call.variables.slug)) } }))
      }
      return Promise.resolve(jsonResponse({ data: {} }))
    }) as typeof fetch
    const pageSaved = await openWikiStream()
    const open = async (view: 'lint' | 'log') => {
      const select = container.querySelector<HTMLSelectElement>('select[aria-label="Wiki 보기"]')!
      act(() => {
        select.value = view
        select.dispatchEvent(new Event('change', { bubbles: true }))
      })
      await settle()
    }

    await mount()
    await open('lint')
    expect(container.textContent).toContain('broken link in page-001')
    await open('log')
    expect(container.textContent).toContain('page-001')
    expect(container.textContent).not.toContain('page-002')

    // Another screen is open while the page is saved.
    act(() => render(null, { container }))
    const invalidated = vi.spyOn(resourceCache, 'invalidateTopics')
    saved = [1, 2]
    pageSaved()
    await vi.waitFor(() => expect(invalidated).toHaveBeenCalled(), { timeout: 5_000 })

    await mount()
    expect(rows(container)).toHaveLength(2)
    await open('lint')
    expect(container.textContent).toContain('broken link in page-002')
    await open('log')
    expect(container.textContent).toContain('page-002')
  })

  it('keeps the further pages that are open when a page is saved', async () => {
    const counts: unknown[] = []
    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const call = parseGraphql(input, init)
      if (call?.op === 'WikiTabIndexQuery') {
        const count = Number(call.variables.count)
        counts.push(count)
        return Promise.resolve(jsonResponse({
          data: { wikiIndex: indexPayload(Array.from({ length: count }, (_, index) => wikiPage(index + 1)), count < 75) },
        }))
      }
      if (call?.op === 'WikiPageListPaginationQuery') {
        return Promise.resolve(jsonResponse({
          data: { wikiIndex: indexPayload(Array.from({ length: 25 }, (_, index) => wikiPage(index + 51)), false) },
        }))
      }
      if (call?.op === 'WikiPageDetailQuery') {
        return Promise.resolve(jsonResponse({ data: { wikiPage: wikiDetail(String(call.variables.slug)) } }))
      }
      return Promise.resolve(jsonResponse({ data: {} }))
    }) as typeof fetch
    const pageSaved = await openWikiStream()
    await mount()
    act(() => {
      [...container.querySelectorAll<HTMLButtonElement>('button')]
        .find((button) => button.textContent?.includes('다음 페이지'))!.click()
    })
    await settle()
    expect(rows(container)).toHaveLength(75)

    pageSaved()
    await vi.waitFor(() => expect(counts).toEqual([50, 75]), { timeout: 5_000 })
    await settle()
    expect(rows(container)).toHaveLength(75)
  })

  it('reads an open page again when someone else saves it', async () => {
    let revision = 1
    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const call = parseGraphql(input, init)
      if (call?.op === 'WikiTabIndexQuery') {
        return Promise.resolve(jsonResponse({ data: { wikiIndex: indexPayload([wikiPage(1, { revision })], false) } }))
      }
      if (call?.op === 'WikiPageDetailQuery') {
        const page = wikiDetail('page-001', { revision })
        return Promise.resolve(jsonResponse({
          data: { wikiPage: { ...page, detail: { ...(page.detail as Fixture), bodyMarkdown: `Body as of revision ${revision}` } } },
        }))
      }
      return Promise.resolve(jsonResponse({ data: {} }))
    }) as typeof fetch
    const pageSaved = await openWikiStream()
    await mount()
    expect(container.textContent).toContain('Body as of revision 1')

    revision = 2
    pageSaved()
    await vi.waitFor(async () => {
      await settle(1)
      expect(container.textContent).toContain('Body as of revision 2')
    }, { timeout: 5_000 })
    expect(container.textContent).not.toContain('Body as of revision 1')
  })

  it('does not draw an older reread of the list under a newer filter', async () => {
    const unfiltered = wikiPage(1, { title: 'Alpha unfiltered' })
    const research = wikiPage(76, { source: 'RESEARCH', title: 'Research filtered' })
    const answers = new Map<string, () => void>()
    let held = false
    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const call = parseGraphql(input, init)
      if (call?.op === 'WikiTabIndexQuery') {
        const filtered = call.variables.source === 'RESEARCH'
        const answer = () => jsonResponse({ data: { wikiIndex: indexPayload([filtered ? research : unfiltered], false) } })
        if (!held) return Promise.resolve(answer())
        return new Promise<Response>((resolve) => {
          answers.set(filtered ? 'filtered' : 'unfiltered', () => resolve(answer()))
        })
      }
      if (call?.op === 'WikiPageDetailQuery') {
        const slug = String(call.variables.slug)
        return Promise.resolve(jsonResponse({
          data: { wikiPage: wikiDetail(slug, slug === 'page-076' ? research : unfiltered) },
        }))
      }
      return Promise.resolve(jsonResponse({ data: {} }))
    }) as typeof fetch
    const pageSaved = await openWikiStream()
    await mount()
    expect(container.textContent).toContain('Alpha unfiltered')
    held = true
    pageSaved()
    await vi.waitFor(() => expect([...answers.keys()]).toEqual(['unfiltered']), { timeout: 5_000 })

    const source = container.querySelector<HTMLSelectElement>('select[aria-label="출처 필터"]')!
    act(() => {
      source.value = 'RESEARCH'
      source.dispatchEvent(new Event('change', { bubbles: true }))
    })
    await settle(2)
    expect([...answers.keys()]).toEqual(['unfiltered', 'filtered'])

    answers.get('filtered')!()
    await settle()
    expect(container.textContent).toContain('Research filtered')
    answers.get('unfiltered')!()
    await settle()
    expect(rows(container)).toHaveLength(1)
    expect(rows(container)[0]!.textContent).toContain('Research filtered')
    expect(container.querySelector('[role="alert"]')).toBeNull()
  })

  it('revalidates the mounted Lint and Log once for coalesced Wiki frames', async () => {
    let lintCalls = 0
    let logCalls = 0
    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const call = parseGraphql(input, init)
      if (call?.op === 'WikiTabIndexQuery') {
        return Promise.resolve(jsonResponse({
          data: { wikiIndex: indexPayload([wikiPage(1)], false) },
        }))
      }
      if (call?.op === 'WikiPageDetailQuery') {
        return Promise.resolve(jsonResponse({ data: { wikiPage: wikiDetail('page-001') } }))
      }
      if (call?.op === 'WikiTabLintQuery') {
        lintCalls += 1
        return Promise.resolve(jsonResponse({
          data: {
            wikiIndex: {
              __typename: 'WikiIndex',
              lint: {
                __typename: 'WikiLint',
                totalFindings: 0,
                counts: [],
                duplicateTitleCandidates: [],
                findings: [],
              },
            },
          },
        }))
      }
      if (call?.op === 'WikiLogPanelQuery') {
        logCalls += 1
        return Promise.resolve(jsonResponse({
          data: {
            wikiLog: {
              __typename: 'WikiLog',
              totalLines: 0,
              unknownAction: 0,
              unreadableLine: 0,
              limit: 100,
              entries: [],
            },
          },
        }))
      }
      return Promise.resolve(jsonResponse({ data: {} }))
    }) as typeof fetch

    await mount()
    const pageSaved = await openWikiStream()
    const view = container.querySelector<HTMLSelectElement>('select[aria-label="Wiki 보기"]')!
    act(() => {
      view.value = 'lint'
      view.dispatchEvent(new Event('change', { bubbles: true }))
    })
    await settle()
    expect(lintCalls).toBe(1)
    pageSaved()
    pageSaved()
    await vi.waitFor(() => expect(lintCalls).toBe(2), { timeout: 5_000 })

    act(() => {
      view.value = 'log'
      view.dispatchEvent(new Event('change', { bubbles: true }))
    })
    await settle()
    expect(logCalls).toBe(1)
    pageSaved()
    pageSaved()
    await vi.waitFor(() => expect(logCalls).toBe(2), { timeout: 5_000 })
    await settle()
    expect([lintCalls, logCalls]).toEqual([2, 2])
  })

  const savedEdit = {
    __typename: 'SaveWikiPageSuccess', action: 'UPDATED',
    revision: 2, sha256: 'sha-page-001-2', warnings: [],
    savedPage: wikiDetail('page-001', { revision: 2, sha256: 'sha-page-001-2' }),
  }
  it.each([
    { outcome: 'saved', result: savedEdit, tone: 'success', detail: 'rev 2' },
    {
      outcome: 'saved with a warning', tone: 'warning', detail: 'image missing',
      result: { ...savedEdit, warnings: ['image missing'] },
    },
    {
      outcome: 'refused', tone: 'error', detail: 'invalid edit',
      result: { __typename: 'SaveWikiPageValidationFailure', message: 'invalid edit' },
    },
    {
      outcome: 'unavailable', tone: 'error', detail: 'save unavailable',
      result: { __typename: 'SaveWikiPageUnavailable', message: 'save unavailable' },
    },
    {
      outcome: 'in conflict', tone: 'error', detail: '다른 수정본',
      result: { __typename: 'SaveWikiPageConflict', currentPage: savedEdit.savedPage },
    },
  ])('preserves edits made while the earlier Wiki save was $outcome', async ({ result, tone, detail }) => {
    let saveCalls = 0
    let completeSave!: () => void
    const saveResponse = new Promise<Response>((resolve) => {
      completeSave = () => resolve(jsonResponse({ data: { saveWikiPage: result } }))
    })
    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const call = parseGraphql(input, init)
      if (call?.op === 'WikiTabIndexQuery') {
        return Promise.resolve(jsonResponse({
          data: { wikiIndex: indexPayload([wikiPage(1)], false) },
        }))
      }
      if (call?.op === 'WikiPageDetailQuery') {
        return Promise.resolve(jsonResponse({ data: { wikiPage: wikiDetail('page-001') } }))
      }
      if (call?.op === 'WikiTabSaveMutation') {
        saveCalls += 1
        return saveResponse
      }
      return Promise.resolve(jsonResponse({ data: {} }))
    }) as typeof fetch

    await mount()
    const edit = [...container.querySelectorAll<HTMLButtonElement>('button')]
      .find((button) => button.textContent?.trim() === '편집')!
    act(() => edit.click())
    await settle()
    const textarea = container.querySelector<HTMLTextAreaElement>('textarea[aria-label="Markdown 본문 편집기"]')!
    act(() => {
      textarea.value = 'First submitted body'
      textarea.dispatchEvent(new Event('input', { bubbles: true }))
    })
    await settle()
    const save = [...container.querySelectorAll<HTMLButtonElement>('button')]
      .find((button) => button.textContent?.trim() === '저장')!
    act(() => save.click())
    await settle()
    expect(saveCalls).toBe(1)

    act(() => {
      textarea.value = 'Follow-up edit not yet saved'
      textarea.dispatchEvent(new Event('input', { bubbles: true }))
    })
    await settle()
    completeSave()
    await settle()

    expect(container.querySelector<HTMLTextAreaElement>('textarea[aria-label="Markdown 본문 편집기"]')?.value)
      .toBe('Follow-up edit not yet saved')
    expect(container.querySelector('.kn-conflict-box, .kn-detail-pad [role="alert"]')).toBeNull()
    expect(shellToasts.value).toHaveLength(1)
    const [notice] = shellToasts.value
    if (!notice) throw new Error('The previous save has no result')
    expect(notice.tone).toBe(tone)
    expect(notice.message).toContain('page-001')
    expect(notice.message).toContain(detail)
    const open = vi.spyOn(window, 'open').mockReturnValue(null)
    if (tone === 'warning') {
      expect(notice.message).toContain('rev 2')
      notice.action?.run()
      expect(open).toHaveBeenCalledWith('#/knowledge/wiki/page-001', '_blank', 'noopener,noreferrer')
    }
    act(() => { render(null, { container }) })
    act(() => { bumpSessionEpoch() })
    expect(shellToasts.value).toHaveLength(0)
    notice.action?.run()
    expect(open).toHaveBeenCalledTimes(tone === 'warning' ? 1 : 0)
    expect(saveCalls).toBe(1)
  })

  it.each([
    { first: 'edit', next: 'continue', expectedRevision: 2, expectedSha256: 'sha-written' },
    { first: 'create', next: 'continue', expectedRevision: 1, expectedSha256: 'sha-written' },
    { first: 'create', next: 'continue with another page', expectedRevision: 1, expectedSha256: 'sha-written' },
    { first: 'create', next: 'write in another draft', expectedRevision: 1, expectedSha256: 'sha-written' },
    { first: 'create', next: 'return before reply', expectedRevision: 1, expectedSha256: 'sha-written' },
    { first: 'edit', next: 'reopen', expectedRevision: 1, expectedSha256: 'sha-page-001' },
    { first: 'edit', next: 'after refusal', expectedRevision: 1, expectedSha256: 'sha-page-001' },
    { first: 'create', next: 'change address', expectedRevision: null, expectedSha256: null },
  ])('checks the next Wiki save after $first while typing ($next)', async ({
    first, next, expectedRevision, expectedSha256,
  }) => {
    const creating = first === 'create'
    const inAnotherDraft = next === 'write in another draft'
    const withPreviousPage = inAnotherDraft || next === 'continue with another page' || next === 'return before reply'
    const previousPages = withPreviousPage ? [wikiPage(4)] : []
    const revision = creating ? 1 : 2
    const slug = next === 'change address' ? 'page-002' : 'page-001'
    const later = wikiDetail('page-001', { revision: revision + 1, sha256: 'sha-other-author' })
    const inputs: unknown[] = []
    let finish!: () => void
    const pending = new Promise<void>(resolve => { finish = resolve })
    let saved = false
    globalThis.fetch = async (input: RequestInfo | URL, init?: RequestInit) => {
      const call = parseGraphql(input, init)
      if (call?.op === 'WikiTabIndexQuery') {
        const pages = saved ? [...previousPages, later] : creating ? previousPages : [wikiPage(1)]
        return jsonResponse({ data: { wikiIndex: indexPayload(pages, false) } })
      }
      if (call?.op === 'WikiPageDetailQuery') {
        if (call.variables.slug === 'page-004') return jsonResponse({ data: { wikiPage: wikiDetail('page-004') } })
        return jsonResponse({ data: { wikiPage: saved ? later : wikiDetail('page-001') } })
      }
      if (call?.op !== 'WikiTabSaveMutation') return jsonResponse({ data: {} })
      inputs.push(call.variables.input)
      if (inputs.length === 1) {
        await pending
        if (next === 'after refusal') {
          return jsonResponse({ data: { saveWikiPage: {
            __typename: 'SaveWikiPageValidationFailure', message: 'bad tag',
          } } })
        }
        saved = true
        // Another author wrote between our commit and the server's readback.
        return jsonResponse({ data: { saveWikiPage: {
          ...savedEdit, action: creating ? 'CREATED' : 'UPDATED', revision,
          sha256: 'sha-written', savedPage: later,
        } } })
      }
      return jsonResponse({ data: { saveWikiPage: {
        __typename: 'SaveWikiPageConflict',
        currentPage: next === 'change address' ? wikiDetail(slug) : later,
      } } })
    }

    await mount()
    const form = within(container)
    const click = (name: string | RegExp) => fireEvent.click(form.getByRole('button', { name }))
    const fill = (name: string, value: string) => fireEvent.input(form.getByLabelText(name), { target: { value } })
    const body = 'Markdown 본문 편집기'
    if (creating) {
      if (withPreviousPage) expect(form.getByTestId('doc-tab-page-004').getAttribute('aria-selected')).toBe('true')
      if (inAnotherDraft) {
        click('편집')
        fill(body, 'A different draft on page four')
      }
      click(/새 페이지/)
      fill('Slug', 'page-001')
      fill('제목', 'First page')
      fill('페이지 요약', 'Initial inspection')
    } else {
      click('편집')
    }
    fill(body, 'First submitted body')
    click('저장')
    await settle()
    expect(inputs).toMatchObject([{
      slug: 'page-001', body: 'First submitted body',
      expectedRevision: creating ? null : 1, expectedSha256: creating ? null : 'sha-page-001',
    }])

    if (next === 'reopen') {
      click('취소')
      await settle()
      click('편집')
    }
    if (next === 'change address') fill('Slug', slug)
    fill(body, 'Keep the follow-up edit')
    if (next === 'return before reply') {
      act(() => { render(null, { container }) })
      await mount()
      expect(form.getByDisplayValue('Keep the follow-up edit')).toBe(form.getByLabelText(body))
    }
    if (inAnotherDraft) {
      fireEvent.click(form.getByTestId('doc-tab-page-004'))
      await settle()
      expect(form.getByDisplayValue('A different draft on page four')).toBe(form.getByLabelText(body))
    }
    const pane = form.getByLabelText('Wiki 본문')
    const readingPosition = 180
    const editor = form.getByLabelText(body)
    if (!(editor instanceof HTMLTextAreaElement)) throw new Error('Expected an editable body')
    const start = 'Keep the '.length
    const end = 'Keep the follow-up'.length
    act(() => {
      editor.focus()
      editor.setSelectionRange(start, end, 'backward')
      pane.scrollTop = readingPosition
    })
    expect(document.activeElement).toBe(editor)
    finish()
    await settle()
    expect(inputs).toHaveLength(1)
    expect(form.getByLabelText('Wiki 본문').scrollTop).toBe(readingPosition)
    expect(document.activeElement).toBe(editor)
    expect(form.getByLabelText(body)).toBe(editor)
    expect([editor.selectionStart, editor.selectionEnd, editor.selectionDirection]).toEqual([start, end, 'backward'])
    if (inAnotherDraft) {
      expect(form.getByTestId('doc-tab-page-004').getAttribute('aria-selected')).toBe('true')
      expect(editor.value).toBe('A different draft on page four')
      fireEvent.click(form.getByTestId('doc-tab-page-001'))
      await settle()
      expect(form.getByLabelText('Wiki 본문').scrollTop).toBe(0)
      expect(form.getByDisplayValue('Keep the follow-up edit')).toBe(form.getByLabelText(body))
      click('저장')
      await settle()
      expect(inputs).toHaveLength(2)
      expect(inputs[1]).toMatchObject({ slug, body: 'Keep the follow-up edit', expectedRevision, expectedSha256 })
      return
    }
    expect(form.getByDisplayValue('Keep the follow-up edit')).toBe(editor)
    if (creating && next !== 'change address') {
      expect(form.queryByTestId('doc-tab-__new__')).toBeNull()
      expect(form.getByTestId('doc-tab-page-001').getAttribute('aria-selected')).toBe('true')
    }
    act(() => {
      editor.setRangeText('다음', editor.selectionStart, editor.selectionEnd, 'end')
      editor.dispatchEvent(new Event('input', { bubbles: true }))
    })
    click('저장')
    await settle()
    expect(inputs).toHaveLength(2)
    expect(inputs[1]).toMatchObject({ slug, body: 'Keep the 다음 edit', expectedRevision, expectedSha256 })
    expect(container.querySelector('.kn-conflict-box')).not.toBeNull()
    expect(form.getByDisplayValue('Keep the 다음 edit')).toBe(form.getByLabelText(body))
    if (next === 'change address') {
      fill('Slug', 'page-003')
      expect(container.querySelector('.kn-conflict-box')).toBeNull()
      expect(form.queryByRole('button', { name: /내 수정본 저장/ })).toBeNull()
      expect(inputs).toHaveLength(2)
    }
  })

  it.each([
    { next: 'waits for the reply', typesOn: false },
    { next: 'types on', typesOn: true },
  ])('makes a Wiki page again that the server no longer has, when the writer $next', async ({ typesOn }) => {
    const inputs: unknown[] = []
    const replies: Array<() => void> = []
    globalThis.fetch = async (input: RequestInfo | URL, init?: RequestInit) => {
      const call = parseGraphql(input, init)
      if (call?.op === 'WikiTabIndexQuery') return jsonResponse({ data: { wikiIndex: indexPayload([wikiPage(1)], false) } })
      if (call?.op === 'WikiPageDetailQuery') return jsonResponse({ data: { wikiPage: wikiDetail('page-001') } })
      if (call?.op !== 'WikiTabSaveMutation') return jsonResponse({ data: {} })
      const attempt = inputs.push(call.variables.input)
      await new Promise<void>(resolve => { replies.push(resolve) })
      return jsonResponse({ data: { saveWikiPage: attempt === 1
        ? { __typename: 'SaveWikiPageConflict', currentPage: null }
        : {
          ...savedEdit, action: 'CREATED', revision: 1, sha256: 'sha-remade',
          savedPage: wikiDetail('page-001', { sha256: 'sha-remade' }),
        } } })
    }

    await mount()
    const view = within(container)
    const click = (name: string) => fireEvent.click(view.getByRole('button', { name }))
    const editor = () => view.getByLabelText('Markdown 본문 편집기')
    const fill = (value: string) => fireEvent.input(editor(), { target: { value } })
    const answer = async (attempt: number) => {
      const reply = replies[attempt - 1]
      if (!reply) throw new Error(`save ${attempt} was not sent`)
      reply()
      await settle()
    }
    click('편집')
    fill('First text')
    click('저장')
    await settle()
    const latest = typesOn ? 'First text, typed on' : 'First text'
    if (typesOn) fill(latest)
    await answer(1)
    expect(view.getByDisplayValue(latest)).toBe(editor())
    expect(container.querySelector('.kn-conflict-box')).toBeNull()
    expect(typesOn ? shellToasts.value.at(-1)?.message : view.getByRole('alert').textContent).toContain('서버에 없습니다')

    click('저장')
    await settle()
    expect(inputs[1]).toMatchObject({
      slug: 'page-001', body: latest, source: 'OBSERVATION', expectedRevision: null, expectedSha256: null,
    })
    fill('Text for the page that was made again')
    await answer(2)
    click('저장')
    await settle()
    expect(inputs[2]).not.toHaveProperty('source')
    expect(inputs[2]).toMatchObject({
      body: 'Text for the page that was made again', expectedRevision: 1, expectedSha256: 'sha-remade',
    })
  })

  it.each([
    'finish', 'unavailable', 'cancel', 'same text', 'another revision', 'single line', 'back to one line',
  ])('only retries the compared Wiki draft when input outruns comparison (%s)', async mode => {
    const jobs: Array<{ pair: WikiComparisonRequest; finish: () => void; fail: () => void }> = []
    const terminate = vi.fn()
    vi.useFakeTimers({ toFake: ['requestAnimationFrame', 'cancelAnimationFrame'] })
    onTestFinished(() => { vi.useRealTimers() })
    let paintOnReply = true
    vi.stubGlobal('Worker', class {
      onmessage: ((event: { data: ReturnType<typeof computeMarkdownLineDiff> }) => void) | null = null
      onmessageerror: (() => void) | null = null
      terminate = terminate
      postMessage(pair: WikiComparisonRequest) {
        jobs.push({
          pair,
          finish: () => {
            this.onmessage?.({ data: computeMarkdownLineDiff(pair.server, pair.draft) })
            if (paintOnReply) vi.advanceTimersToNextFrame()
          },
          fail: () => this.onmessageerror?.(),
        })
      }
    })
    const inputs: unknown[] = []
    globalThis.fetch = async (input: RequestInfo | URL, init?: RequestInit) => {
      const call = parseGraphql(input, init)
      if (call?.op === 'WikiTabIndexQuery') return jsonResponse({ data: { wikiIndex: indexPayload([wikiPage(1)], false) } })
      if (call?.op === 'WikiPageDetailQuery') return jsonResponse({ data: { wikiPage: wikiDetail('page-001') } })
      if (call?.op !== 'WikiTabSaveMutation') return jsonResponse({ data: {} })
      inputs.push(call.variables.input)
      const conflict = {
        __typename: 'SaveWikiPageConflict',
        currentPage: wikiDetail('page-001', { revision: 2, sha256: 'sha-other' }),
      }
      if (mode === 'another revision' && inputs.length === 2) {
        const currentPage = wikiDetail('page-001', { revision: 3, sha256: 'sha-newer', title: 'Changed title' })
        return jsonResponse({ data: { saveWikiPage: { ...conflict, currentPage } } })
      }
      return jsonResponse({ data: { saveWikiPage: inputs.length === 1 ? conflict : {
        ...savedEdit, revision: 3, sha256: 'sha-written',
        savedPage: wikiDetail('page-001', { revision: 3, sha256: 'sha-written' }),
      } } })
    }

    await mount()
    const view = within(container)
    const click = (name: string | RegExp) => fireEvent.click(view.getByRole('button', { name }))
    click('편집')
    const editor = view.getByLabelText('Markdown 본문 편집기')
    const fill = (value: string) => fireEvent.input(editor, { target: { value } })
    const firstText = mode === 'single line' ? '한 줄 초안' : 'First attempt\nSecond line'
    fill(firstText)
    click('저장')
    await settle()
    const comparison = view.getByRole('region', { name: '초안으로 바뀌는 내용' })
    const retry = /내 수정본 저장/
    const server = 'Body of page-001'
    if (mode === 'single line') {
      expect(jobs).toHaveLength(0)
      const oneLine = '고친 한 줄\n'
      fill(oneLine)
      expect(comparison.textContent).toContain(server)
      expect(comparison.textContent).toContain(oneLine)
      expect(jobs).toHaveLength(0)
      click(retry)
      await settle()
      expect(inputs).toHaveLength(2)
      expect(inputs[1]).toMatchObject({ body: oneLine, expectedRevision: 2, expectedSha256: 'sha-other' })
      return
    }
    const latest = mode === 'same text' ? server
      : mode === 'back to one line' ? '한 줄로 정리' : 'Last changes\nSecond line'
    const [first] = jobs
    if (!first) throw new Error('missing first comparison')
    if (mode === 'another revision') {
      act(first.finish)
      comparison.scrollTop = 180
      fireEvent.scroll(comparison)
      fill(latest)
      expect(comparison.textContent).not.toContain('First attempt')
      click(retry)
      expect(inputs).toHaveLength(1)
      const edited = jobs[1]
      if (!edited) throw new Error('missing edited comparison')
      act(edited.finish)
      const current = () => view.getByRole('region', { name: '초안으로 바뀌는 내용' })
      expect(current().scrollTop).toBe(180)
      expect(current().textContent).toContain(latest)
      click(retry)
      act(() => { comparison.focus() })
      expect(document.activeElement).toBe(comparison)
      await settle()
      expect(inputs[1]).toMatchObject({ body: latest, expectedRevision: 2, expectedSha256: 'sha-other' })
      expect(current().scrollTop).toBe(0)
      expect(document.activeElement).toBe(current())
      expect(current().textContent).toContain('Changed title')
      expect(view.getByLabelText('Markdown 본문 편집기')).toBe(editor)
      expect(editor).toHaveProperty('value', latest)
      click('취소')
      return
    }
    fill('Skip this intermediate version\nSecond line')
    fill(latest)
    expect(jobs.map(job => job.pair)).toEqual([{ server, draft: firstText }])
    if (mode === 'cancel') {
      click('취소')
      act(first.finish)
      expect(view.queryByRole('button', { name: retry })).toBeNull()
      expect(terminate).toHaveBeenCalledOnce()
      expect(inputs).toHaveLength(1)
      return
    }
    if (mode === 'same text' || mode === 'back to one line') {
      act(first.finish)
      expect(jobs).toHaveLength(1)
      if (mode === 'back to one line') {
        expect(comparison.textContent).toContain(latest)
        expect(comparison.textContent).not.toContain(firstText)
      }
    } else {
      expect(comparison.getAttribute('aria-busy')).toBe('true')
      click(retry)
      expect(inputs).toHaveLength(1)
      act(first.finish)
      expect(comparison.textContent).not.toContain('First attempt')
      expect(jobs.map(job => job.pair.draft)).toEqual([firstText, latest])
      click(retry)
      expect(inputs).toHaveLength(1)
      const next = jobs[1]
      if (!next) throw new Error('missing latest comparison')
      if (mode === 'finish') {
        paintOnReply = false
        act(next.finish)
        click(retry)
        expect(inputs).toHaveLength(1)
        // A new edit can supersede the reply before the browser paints it.
        fill('Changed before paint\nSecond line')
        fill(latest)
        act(() => { vi.advanceTimersToNextFrame() })
        expect(comparison.getAttribute('aria-busy')).toBe('true')
        click(retry)
        expect(inputs).toHaveLength(1)
        paintOnReply = true
        const inFlight = jobs[2]
        if (!inFlight) throw new Error('missing intervening comparison')
        act(inFlight.finish)
        const current = jobs[3]
        if (!current) throw new Error('missing replacement comparison')
        act(current.finish)
      } else {
        act(next.fail)
      }
      expect(comparison.textContent).toContain(latest)
    }
    expect(comparison.getAttribute('aria-busy')).toBe('false')
    click(retry)
    await settle()
    expect(inputs).toHaveLength(2)
    expect(inputs[1]).toMatchObject({ body: latest, expectedRevision: 2, expectedSha256: 'sha-other' })
    expect(terminate).toHaveBeenCalledOnce()
  })

  it('focuses missing Wiki fields on save and opens the editor when the preview hides the empty body', async () => {
    const attempted: unknown[] = []
    globalThis.fetch = async (input: RequestInfo | URL, init?: RequestInit) => {
      const call = parseGraphql(input, init)
      if (call?.op === 'WikiTabIndexQuery') return jsonResponse({ data: { wikiIndex: indexPayload([], false) } })
      if (call?.op === 'WikiTabSaveMutation') {
        attempted.push(call.variables.input)
        return jsonResponse({ data: { saveWikiPage: { __typename: 'SaveWikiPageUnavailable', message: 'unexpected save' } } })
      }
      return jsonResponse({ data: {} })
    }
    await mount()
    const form = within(container)
    fireEvent.click(form.getByRole('button', { name: /새 페이지/ }))
    const save = form.getByRole('button', { name: '저장' })
    const slug = form.getByLabelText('Slug')
    const title = form.getByLabelText('제목')
    fireEvent.click(save)
    expect(document.activeElement).toBe(slug)
    fireEvent.input(slug, { target: { value: 'east-log' } })
    fireEvent.keyDown(window, { key: 's', ctrlKey: true })
    expect(document.activeElement).toBe(title)
    fireEvent.input(title, { target: { value: 'East' } })
    fireEvent.input(form.getByLabelText('페이지 요약'), { target: { value: 'Inspection' } })
    fireEvent.click(form.getByTestId('wiki-editor-mode-preview'))
    expect(form.queryByLabelText('Markdown 본문 편집기')).toBeNull()
    fireEvent.click(save)
    const body = form.getByLabelText('Markdown 본문 편집기')
    expect(document.activeElement).toBe(body)
    expect(body.getAttribute('aria-invalid')).toBe('true')
    await settle()
    expect(attempted).toHaveLength(0)
  })

  it.each(['finish', 'keep typing', 'open server version', 'keep other draft'])('retains an incomplete draft and resolves a create conflict (%s)', async (mode) => {
    const anotherDraft = mode === 'keep other draft'
    const saveInputs: Fixture[] = []
    let detailCalls = 0
    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const call = parseGraphql(input, init)
      if (call?.op === 'WikiTabIndexQuery') {
        return Promise.resolve(jsonResponse({ data: { wikiIndex: indexPayload(anotherDraft ? [wikiPage(1)] : [], false) } }))
      }
      if (call?.op === 'WikiPageDetailQuery') {
        detailCalls += 1
        return Promise.resolve(jsonResponse({
          data: { wikiPage: wikiDetail('page-001', { revision: 4, sha256: 'sha-local-4' }) },
        }))
      }
      if (call?.op === 'WikiTabSaveMutation') {
        const saveInput = call.variables.input as Fixture
        saveInputs.push(saveInput)
        if (saveInputs.length === 1) {
          return Promise.resolve(jsonResponse({
            data: {
              saveWikiPage: {
                __typename: 'SaveWikiPageConflict',
                currentPage: wikiDetail('page-001', { revision: 3, sha256: 'sha-server-3' }),
              },
            },
          }))
        }
        return Promise.resolve(jsonResponse({
          data: {
            saveWikiPage: {
              __typename: 'SaveWikiPageSuccess',
              action: 'UPDATED',
              revision: 4,
              sha256: 'sha-local-4',
              warnings: [],
              savedPage: wikiDetail('page-001', { revision: 4, sha256: 'sha-local-4' }),
            },
          },
        }))
      }
      return Promise.resolve(jsonResponse({ data: {} }))
    }) as typeof fetch

    await mount()
    const form = within(container)
    if (anotherDraft) {
      fireEvent.click(form.getByRole('button', { name: '편집' }))
      fireEvent.input(form.getByLabelText('Markdown 본문 편집기'), { target: { value: 'Unsaved in the original tab' } })
    }
    const create = [...container.querySelectorAll<HTMLButtonElement>('button')]
      .find((button) => button.textContent?.includes('+ 새 페이지'))!
    act(() => create.click())
    await settle()
    const slug = container.querySelector<HTMLInputElement>('#wiki-slug')!
    const title = container.querySelector<HTMLInputElement>('#wiki-title')!
    const summary = container.querySelector<HTMLInputElement>('input[aria-label="페이지 요약"]')!
    const body = container.querySelector<HTMLTextAreaElement>('textarea[aria-label="Markdown 본문 편집기"]')!
    const source = container.querySelector<HTMLSelectElement>('#wiki-source')!
    expect(source.disabled).toBe(false)
    fireEvent.change(source, { target: { value: 'RESEARCH' } })
    act(() => {
      slug.value = 'page-001'
      slug.dispatchEvent(new Event('input', { bubbles: true }))
      title.value = 'Created locally'
      title.dispatchEvent(new Event('input', { bubbles: true }))
      summary.value = '   '
      summary.dispatchEvent(new Event('input', { bubbles: true }))
      body.value = 'Local body'
      body.dispatchEvent(new Event('input', { bubbles: true }))
    })
    await settle()
    const save = [...container.querySelectorAll<HTMLButtonElement>('button')]
      .find((button) => button.textContent?.trim() === '저장')!
    fireEvent.keyDown(body, { key: 'Enter', ctrlKey: true })
    await settle()
    expect(saveInputs).toHaveLength(0)
    expect(document.activeElement).toBe(summary)
    expect(summary.getAttribute('aria-invalid')).toBe('true')
    const problem = within(container).getByRole('alert')
    expect(problem.textContent).toContain('요약')
    expect(summary.getAttribute('aria-describedby')).toBe(problem.id)
    expect(body.value).toBe('Local body')
    fireEvent.input(summary, { target: { value: ' Local summary ' } })
    expect(summary.hasAttribute('aria-invalid')).toBe(false)
    expect(within(container).queryByRole('alert')).toBeNull()
    act(() => save.click())
    await settle()
    expect(container.querySelector('.kn-conflict-box')).not.toBeNull()
    expect(saveInputs).toMatchObject([{
      slug: 'page-001', title: 'Created locally', summary: 'Local summary', body: 'Local body', source: 'RESEARCH',
      expectedSha256: null, expectedRevision: null,
    }])

    if (anotherDraft || mode === 'open server version') {
      fireEvent.click(form.getByRole('button', { name: /다시 불러오기|같은 주소의 초안 열기/ }))
      await settle()
      const expected = anotherDraft ? 'Unsaved in the original tab' : 'Body of page-001'
      expect(form.getByTestId('doc-tab-page-001').getAttribute('aria-selected')).toBe('true')
      expect(form.getByDisplayValue(expected)).toBe(form.getByLabelText('Markdown 본문 편집기'))
      fireEvent.click(form.getByTestId('doc-tab-__new__'))
      await settle()
      expect(form.getByDisplayValue('Local body')).toBe(form.getByLabelText('Markdown 본문 편집기'))
      expect(saveInputs).toHaveLength(1)
      return
    }
    const retry = form.getByRole('button', { name: /내 수정본 저장/ })
    act(() => retry.click())
    if (mode === 'keep typing') fireEvent.input(body, { target: { value: 'Another paragraph' } })
    await settle()

    expect(saveInputs).toHaveLength(2)
    expect(saveInputs[1]).toMatchObject({ expectedSha256: 'sha-server-3', expectedRevision: 3 })
    expect(saveInputs[1]).not.toHaveProperty('source')
    expect(detailCalls).toBe(0)
    if (mode === 'finish') {
      expect(container.querySelector('textarea[aria-label="Markdown 본문 편집기"]')).toBeNull()
    } else {
      expect(within(container).getByDisplayValue('Another paragraph')).toBe(within(container).getByLabelText('Markdown 본문 편집기'))
      const committedSource = container.querySelector<HTMLSelectElement>('#wiki-source')!
      expect(committedSource.disabled).toBe(true)
      expect(committedSource.value).toBe('OBSERVATION')
      expect(container.querySelector('.kn-conflict-box')).toBeNull()
    }
  })

  it('refreshes an open Lint report once after saving without detail or search reads', async () => {
    let indexCalls = 0
    let lintCalls = 0
    let detailCalls = 0
    let searchCalls = 0
    let saveCalls = 0
    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const call = parseGraphql(input, init)
      if (!call) return Promise.resolve(jsonResponse({}))
      if (call.op === 'WikiTabIndexQuery') {
        indexCalls += 1
        return Promise.resolve(jsonResponse({
          data: { wikiIndex: indexPayload([wikiPage(1)], false) },
        }))
      }
      if (call.op === 'WikiPageDetailQuery') {
        detailCalls += 1
        return Promise.resolve(jsonResponse({ data: { wikiPage: wikiDetail('page-001') } }))
      }
      if (call.op === 'WikiTabLintQuery') {
        lintCalls += 1
        const hasFinding = lintCalls === 1
        return Promise.resolve(jsonResponse({
          data: {
            wikiIndex: {
              __typename: 'WikiIndex',
              lint: {
                __typename: 'WikiLint',
                totalFindings: hasFinding ? 1 : 0,
                counts: hasFinding
                  ? [{ __typename: 'WikiLintCount', kind: 'UNSUPPORTED_LINK', count: 1 }]
                  : [],
                duplicateTitleCandidates: [],
                findings: hasFinding
                  ? [{
                      __typename: 'WikiLintFinding',
                      kind: 'UNSUPPORTED_LINK',
                      subject: 'page-001',
                      page: 'page-001',
                      line: 1,
                      target: 'raw:before-save',
                      reason: 'before-save unsupported link',
                    }]
                  : [],
              },
            },
          },
        }))
      }
      if (call.op === 'WikiTabSaveMutation') {
        saveCalls += 1
        return Promise.resolve(jsonResponse({
          data: {
            saveWikiPage: {
              __typename: 'SaveWikiPageSuccess',
              action: 'UPDATED',
              revision: 2,
              sha256: 'sha-page-001-2',
              warnings: [],
              savedPage: wikiDetail('page-001', { revision: 2, sha256: 'sha-page-001-2' }),
            },
          },
        }))
      }
      if (call.op === 'WikiSearchQuery') {
        searchCalls += 1
      }
      return Promise.resolve(jsonResponse({ data: {} }))
    }) as typeof fetch

    await mount()
    const view = container.querySelector<HTMLSelectElement>('select[aria-label="Wiki 보기"]')!
    act(() => {
      view.value = 'lint'
      view.dispatchEvent(new Event('change', { bubbles: true }))
    })
    await settle()
    expect(lintCalls).toBe(1)
    expect(container.textContent).toContain('before-save unsupported link')

    const detailReadsBeforeSave = detailCalls
    const searchReadsBeforeSave = searchCalls
    const edit = [...container.querySelectorAll<HTMLButtonElement>('button')]
      .find((button) => button.textContent?.trim() === '편집')!
    act(() => edit.click())
    await settle()
    const textarea = container.querySelector<HTMLTextAreaElement>('textarea[aria-label="Markdown 본문 편집기"]')!
    act(() => {
      textarea.value = 'Saved body'
      textarea.dispatchEvent(new Event('input', { bubbles: true }))
    })
    await settle()
    const save = [...container.querySelectorAll<HTMLButtonElement>('button')]
      .find((button) => button.textContent?.trim() === '저장')!
    act(() => save.click())
    await settle()

    expect(saveCalls).toBe(1)
    expect(indexCalls).toBe(2)
    expect(lintCalls).toBe(2)
    expect(detailCalls).toBe(detailReadsBeforeSave)
    expect(searchCalls).toBe(searchReadsBeforeSave)
    expect(container.textContent).not.toContain('before-save unsupported link')
    expect(container.textContent).toContain('Lint 경고가 없습니다 (0).')
  })
})

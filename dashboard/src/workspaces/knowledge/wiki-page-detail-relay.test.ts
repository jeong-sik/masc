// @vitest-environment jsdom

import { html } from '../../lib/html'
import { act, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resetObserverStateForTests } from '../../core/observer'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { RoutedScreen } from '../../test-support/routed-screen'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { WikiTab } from './wiki-tab'

type Fixture = Record<string, unknown>
type GraphqlCall = { readonly op: string; readonly variables: Fixture }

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

function jsonResponse(body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status: 200,
    headers: { 'content-type': 'application/json' },
  })
}

function page(slug: string, title = slug): Fixture {
  return {
    __typename: 'WikiPage',
    id: btoa(`WikiPage:${slug}`),
    slug,
    file: `${slug}.md`,
    title,
    summary: `Summary of ${slug}`,
    source: 'OBSERVATION',
    author: 'librarian',
    created: '2026-11-01',
    updated: '2026-12-01',
    revision: 1,
    tags: ['core'],
    backlinkCount: 0,
    outgoingLinkCount: 0,
    sourcesCount: 0,
    hearsayCount: 0,
    sha256: `sha-${slug}`,
  }
}

function detail(slug: string, body = `Body of ${slug}`): Fixture {
  return {
    ...page(slug),
    detail: {
      __typename: 'WikiPageDetail',
      bodyMarkdown: body,
      outgoingLinks: [],
      embeds: [],
      backlinks: [],
      lintFindings: [],
    },
  }
}

function index(slugs: readonly string[]): Fixture {
  return {
    __typename: 'WikiIndex',
    pagesTotal: slugs.length,
    pagesReadable: slugs.length,
    pagesUnreadable: 0,
    pages: {
      __typename: 'WikiPageConnection',
      totalCount: slugs.length,
      edges: slugs.map((slug) => ({
        __typename: 'WikiPageEdge',
        cursor: `cursor-${slug}`,
        node: page(slug),
      })),
      pageInfo: {
        __typename: 'PageInfo',
        hasNextPage: false,
        hasPreviousPage: false,
        startCursor: slugs.length > 0 ? `cursor-${slugs[0]}` : null,
        endCursor: slugs.length > 0 ? `cursor-${slugs[slugs.length - 1]}` : null,
      },
    },
    tags: [{ __typename: 'WikiTagCount', tag: 'core', count: slugs.length }],
    sources: [
      { __typename: 'WikiSourceCount', source: 'DIRECT_EXPERIENCE', count: 0 },
      { __typename: 'WikiSourceCount', source: 'RESEARCH', count: 0 },
      { __typename: 'WikiSourceCount', source: 'EXPERIMENT', count: 0 },
      { __typename: 'WikiSourceCount', source: 'OBSERVATION', count: slugs.length },
    ],
    lint: { __typename: 'WikiLint', totalFindings: 0 },
  }
}

async function settle(rounds = 10): Promise<void> {
  for (let i = 0; i < rounds; i++) {
    await act(async () => {
      await new Promise((resolve) => setTimeout(resolve, 0))
    })
  }
}

describe('Wiki detail, search, Log and embed Relay reads', () => {
  let container: HTMLDivElement
  const originalFetch = globalThis.fetch

  beforeEach(() => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin' })
    bumpSessionEpoch()
    resetObserverStateForTests()
    resetRelayEnvironmentForTest()
    resourceCache.clearAll()
    vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockReturnValue(1_000)
    vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockReturnValue(1_200)
    container = document.createElement('div')
    document.body.appendChild(container)
    window.history.replaceState(null, '', '#/knowledge/wiki')
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    globalThis.fetch = originalFetch
    vi.restoreAllMocks()
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    resetAuthStateForTests()
    resetObserverStateForTests()
  })

  async function mount(entityId?: string): Promise<void> {
    act(() => {
      render(html`
        <${RoutedScreen}
          screen=${WikiTab}
          subroute="wiki"
          entityId=${entityId}
          onNavigate=${vi.fn()}
          onInspect=${vi.fn()}
        />
      `, { container })
    })
    await settle()
  }

  it('disposes the previous detail read so a late response cannot replace the selected page', async () => {
    let finishA!: (response: Response) => void
    const responseA = new Promise<Response>((resolve) => { finishA = resolve })
    const calls: GraphqlCall[] = []
    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const call = parseGraphql(input, init)
      if (!call) return Promise.resolve(jsonResponse({}))
      calls.push(call)
      if (call.op === 'WikiTabIndexQuery') {
        return Promise.resolve(jsonResponse({ data: { wikiIndex: index(['page-a', 'page-b']) } }))
      }
      if (call.op === 'WikiPageDetailQuery') {
        return call.variables.slug === 'page-a'
          ? responseA
          : Promise.resolve(jsonResponse({ data: { wikiPage: detail(String(call.variables.slug)) } }))
      }
      return Promise.resolve(jsonResponse({ data: {} }))
    }) as typeof fetch

    await mount('page-a')
    const rowB = [...container.querySelectorAll<HTMLButtonElement>('button')]
      .find((button) => button.textContent?.includes('page-b')
        && button.className.includes('kn-row-btn'))
    expect(rowB).toBeDefined()
    act(() => rowB?.click())
    await settle()
    expect(container.textContent).toContain('Body of page-b')
    finishA(jsonResponse({ data: { wikiPage: detail('page-a') } }))
    await settle()
    expect(container.textContent).toContain('Body of page-b')
    expect(container.textContent).not.toContain('Body of page-a')
    expect(calls.some((call) => call.op === 'WikiPageDetailQuery')).toBe(true)
  })

  it('says that a page picked from the list is no longer there, after one question', async () => {
    const calls: GraphqlCall[] = []
    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const call = parseGraphql(input, init)
      if (!call) return Promise.resolve(jsonResponse({}))
      calls.push(call)
      if (call.op === 'WikiTabIndexQuery') {
        return Promise.resolve(jsonResponse({ data: { wikiIndex: index(['page-a']) } }))
      }
      if (call.op === 'WikiPageDetailQuery') {
        return Promise.resolve(jsonResponse({ data: { wikiPage: null } }))
      }
      return Promise.resolve(jsonResponse({ data: {} }))
    }) as typeof fetch

    await mount()
    const pane = container.querySelector('.md-detail')!
    expect(pane.querySelector('[role="status"]')?.textContent).toContain('page-a')
    expect(pane.querySelector('[role="alert"]')).toBeNull()
    expect([...pane.querySelectorAll('button')].some((button) => button.textContent === '편집')).toBe(false)
    expect(calls.map((call) => call.op)).toEqual(['WikiTabIndexQuery', 'WikiPageDetailQuery'])
  })

  it('runs search only when submitted and keeps the result on the canonical page', async () => {
    const calls: GraphqlCall[] = []
    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const call = parseGraphql(input, init)
      if (!call) return Promise.resolve(jsonResponse({}))
      calls.push(call)
      if (call.op === 'WikiTabIndexQuery') {
        return Promise.resolve(jsonResponse({ data: { wikiIndex: index(['page-a']) } }))
      }
      if (call.op === 'WikiPageDetailQuery') {
        return Promise.resolve(jsonResponse({ data: { wikiPage: detail('page-a') } }))
      }
      if (call.op === 'WikiSearchQuery') {
        return Promise.resolve(jsonResponse({
          data: {
            wikiSearch: {
              query: 'needle',
              limit: 30,
              results: [
                {
                  page: page('page-a'),
                  score: 1,
                  matchTier: 'WHOLE_QUERY',
                  snippets: [{ line: 1, text: 'needle' }],
                },
              ],
            },
          },
        }))
      }
      return Promise.resolve(jsonResponse({ data: {} }))
    }) as typeof fetch

    await mount()
    expect(calls.some((call) => call.op === 'WikiSearchQuery')).toBe(false)
    const input = container.querySelector<HTMLInputElement>('input[type="search"]')!
    act(() => {
      input.value = 'needle'
      input.dispatchEvent(new Event('input', { bubbles: true }))
    })
    expect(calls.some((call) => call.op === 'WikiSearchQuery')).toBe(false)
    act(() => {
      input.form!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
    })
    await settle()
    expect(calls.some((call) => call.op === 'WikiSearchQuery')).toBe(true)
    expect(container.textContent).toContain('검색 결과: 1건')
    expect(container.textContent).toContain('page-a')
  })

  it('loads the revision Log only after selecting that view', async () => {
    const calls: GraphqlCall[] = []
    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const call = parseGraphql(input, init)
      if (!call) return Promise.resolve(jsonResponse({}))
      calls.push(call)
      if (call.op === 'WikiTabIndexQuery') {
        return Promise.resolve(jsonResponse({ data: { wikiIndex: index(['page-a']) } }))
      }
      if (call.op === 'WikiPageDetailQuery') {
        return Promise.resolve(jsonResponse({ data: { wikiPage: detail('page-a') } }))
      }
      if (call.op === 'WikiLogPanelQuery') {
        return Promise.resolve(jsonResponse({
          data: {
            wikiLog: {
              totalLines: 1,
              unknownAction: 0,
              unreadableLine: 0,
              limit: 100,
              entries: [{ idx: 1, writtenAt: 1_800_000_000, action: 'updated', revision: 1, page: 'page-a', author: 'librarian', note: 'note' }],
            },
          },
        }))
      }
      return Promise.resolve(jsonResponse({ data: {} }))
    }) as typeof fetch

    await mount()
    expect(calls.some((call) => call.op === 'WikiLogPanelQuery')).toBe(false)
    const view = container.querySelector<HTMLSelectElement>('select[aria-label="Wiki 보기"]')!
    act(() => {
      view.value = 'log'
      view.dispatchEvent(new Event('change', { bubbles: true }))
    })
    await settle()
    expect(calls.some((call) => call.op === 'WikiLogPanelQuery')).toBe(true)
    expect(container.textContent).toContain('Wiki 변경 이력')
    expect(container.textContent).toContain('page-a')
  })

  it('batches Wiki embed cards into one deduplicated slug query and preserves absence', async () => {
    const calls: GraphqlCall[] = []
    vi.stubGlobal('IntersectionObserver', undefined)
    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const call = parseGraphql(input, init)
      if (!call) return Promise.resolve(jsonResponse({}))
      calls.push(call)
      if (call.op === 'MarkdownEmbedRuntimeWikiPagesQuery') {
        return Promise.resolve(jsonResponse({
          data: {
            wikiPages: [page('design-guide', 'Design Guide Title'), null, page('ops-runbook', 'Ops Runbook')],
          },
        }))
      }
      return Promise.resolve(jsonResponse({ data: {} }))
    }) as typeof fetch

    act(() => {
      render(html`
        <${MarkdownContent}
          text={'![[wiki:design-guide]]\n![[wiki:ops-runbook]]\n![[wiki:ghost]]\n![[wiki:design-guide]]'}
          document
        />
      `, { container })
    })
    await settle()
    const batchCalls = calls.filter((call) => call.op === 'MarkdownEmbedRuntimeWikiPagesQuery')
    expect(batchCalls).toHaveLength(1)
    expect(batchCalls[0]?.variables.slugs).toEqual(['design-guide', 'ops-runbook', 'ghost'])
    expect(calls.some((call) => call.op === 'WikiTabIndexQuery' || call.op === 'WikiEmbedIndexQuery')).toBe(false)
    expect(container.textContent).toContain('Design Guide Title')
    expect(container.textContent).toContain('Ops Runbook')
    expect(container.textContent).toContain('문서 없음')
  })

  it('uses loaded Connection pages and submitted search hits in the embed picker', async () => {
    const calls: GraphqlCall[] = []
    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const call = parseGraphql(input, init)
      if (!call) return Promise.resolve(jsonResponse({}))
      calls.push(call)
      if (call.op === 'WikiTabIndexQuery') {
        return Promise.resolve(jsonResponse({ data: { wikiIndex: index(['page-a']) } }))
      }
      if (call.op === 'WikiPageDetailQuery') {
        return Promise.resolve(jsonResponse({ data: { wikiPage: detail('page-a') } }))
      }
      if (call.op === 'WikiSearchQuery') {
        return Promise.resolve(jsonResponse({
          data: {
            wikiSearch: {
              query: 'page-b',
              limit: 30,
              results: [{ page: page('page-b'), score: 1, matchTier: 'WHOLE_QUERY', snippets: [] }],
            },
          },
        }))
      }
      return Promise.resolve(jsonResponse({ data: {} }))
    }) as typeof fetch

    await mount('page-a')
    const edit = [...container.querySelectorAll<HTMLButtonElement>('button')]
      .find((button) => button.textContent === '편집')
    expect(edit).toBeDefined()
    act(() => edit?.click())
    await settle()
    act(() => container.querySelector<HTMLButtonElement>('[data-testid="wiki-embed-picker-trigger"]')?.click())
    await settle()
    expect(calls.some((call) => call.op === 'WikiEmbedIndexQuery')).toBe(false)

    const input = container.querySelector<HTMLInputElement>('[data-testid="wiki-embed-picker-search"]')!
    act(() => {
      input.value = 'page-b'
      input.dispatchEvent(new Event('input', { bubbles: true }))
    })
    expect(input.form).not.toBeNull()
    act(() => input.form!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true })))
    await settle()
    expect(calls.some((call) => call.op === 'WikiSearchQuery')).toBe(true)
    expect(container.querySelector('[data-testid="wiki-embed-option-wiki-page-b"]')).not.toBeNull()
  })

  it('saves once through GraphQL and updates the canonical page without a detail refetch', async () => {
    const calls: GraphqlCall[] = []
    let saveInput: Fixture | undefined
    const updatedPage = { ...detail('page-a', 'Updated server body'), revision: 2, sha256: 'sha-page-a-2' }
    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const call = parseGraphql(input, init)
      if (!call) return Promise.resolve(jsonResponse({}))
      calls.push(call)
      if (call.op === 'WikiTabIndexQuery') {
        return Promise.resolve(jsonResponse({ data: { wikiIndex: index(['page-a']) } }))
      }
      if (call.op === 'WikiPageDetailQuery') {
        return Promise.resolve(jsonResponse({ data: { wikiPage: detail('page-a') } }))
      }
      if (call.op === 'WikiTabSaveMutation') {
        saveInput = call.variables.input as Fixture | undefined
        return Promise.resolve(jsonResponse({
          data: {
            saveWikiPage: {
              __typename: 'SaveWikiPageSuccess',
              action: 'UPDATED',
              revision: 2,
              sha256: 'sha-page-a-2',
              warnings: [],
              savedPage: updatedPage,
            },
          },
        }))
      }
      return Promise.resolve(jsonResponse({ data: {} }))
    }) as typeof fetch

    await mount('page-a')
    const edit = [...container.querySelectorAll<HTMLButtonElement>('button')]
      .find((button) => button.textContent === '편집')!
    act(() => edit.click())
    await settle()
    const textarea = container.querySelector<HTMLTextAreaElement>('textarea[aria-label="Markdown 본문 편집기"]')!
    act(() => {
      textarea.value = 'Edited local body'
      textarea.dispatchEvent(new Event('input', { bubbles: true }))
    })
    const detailReadsBeforeSave = calls.filter((call) => call.op === 'WikiPageDetailQuery').length
    const save = [...container.querySelectorAll<HTMLButtonElement>('button')]
      .find((button) => button.textContent?.trim() === '저장')!
    act(() => save.click())
    await settle()

    const mutations = calls.filter((call) => call.op === 'WikiTabSaveMutation')
    expect(mutations).toHaveLength(1)
    expect(saveInput).not.toHaveProperty('source')
    expect(saveInput).toMatchObject({
      slug: 'page-a',
      title: 'page-a',
      summary: 'Summary of page-a',
      tags: ['core'],
      body: 'Edited local body',
      expectedSha256: 'sha-page-a',
      expectedRevision: 1,
    })
    expect(container.textContent).toContain('Updated server body')
    expect(calls.filter((call) => call.op === 'WikiPageDetailQuery')).toHaveLength(detailReadsBeforeSave)
    expect(calls.filter((call) => call.op === 'WikiTabIndexQuery')).toHaveLength(2)
  })
})

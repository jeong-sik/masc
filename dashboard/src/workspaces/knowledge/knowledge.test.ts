import { graphqlOperation, parseGraphqlRequest } from '../../test-support/graphql-request'
import { html } from '../../lib/html'
import { act, fireEvent, render, within } from '@testing-library/react'
import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'

vi.mock('uplot', () => {
  class MockUPlot {
    width = 480
    constructor(_opts: unknown, _data: unknown, mount?: HTMLElement) {
      if (mount) {
        const el = document.createElement('div')
        el.className = 'uplot-mock'
        mount.appendChild(el)
      }
    }
    setData(): void {}
    setSize(): void {}
    destroy(): void {}
    static sync(key: string) {
      return { key }
    }
  }
  return { default: MockUPlot }
})
import { decodeWorldDiff } from './types'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import * as observer from '../../core/observer'
import { resetObserverStateForTests } from '../../core/observer'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { resetTimeWindowForTests, setTimeWindow } from '../../core/time-window'
import { normalizeWikiGraphqlFixture } from '../../test-support/wiki-graphql'
import { makePlayerSession, makeSignedInSession } from '../../test-support/auth-session'
import { isWorldMemoryGraphql, worldMemoryGraphqlBody } from '../../test-support/world-memory-graphql'
import {
  isPublishedArtifactDetailGqlUrl,
  isPublishedArtifactsListGqlUrl,
  makePublishedArtifactDocumentGqlEnvelope,
  makePublishedArtifactsListingGqlEnvelope,
  parseGqlVariables,
} from '../../test-support/published-artifacts-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import {
  KnowledgeWorkspace,
  buildMemoryFlowSeries,
  buildMemoryRecoveryPayload,
  buildWorldMemoryDiffUrl,
  preloadKnowledgeSubroute,
} from './index'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(normalizeWikiGraphqlFixture(body)), {
    status,
    headers: { 'content-type': 'application/json' },
  })
}

function gqlWikiRow(slug: string, overrides: Record<string, unknown> = {}) {
  return {
    id: btoa(`WikiPage:${slug}`),
    slug,
    file: `${slug}.md`,
    title: `Title of ${slug}`,
    summary: '',
    source: 'OBSERVATION',
    author: 'librarian',
    created: '2026-11-20T00:00:00Z',
    updated: '2026-11-24T05:00:00Z',
    revision: 1,
    tags: [],
    backlinkCount: 0,
    outgoingLinkCount: 0,
    sourcesCount: 0,
    hearsayCount: 0,
    sha256: `sha-${slug}`,
    ...overrides,
  }
}

function gqlWikiIndex(
  pages: readonly Record<string, unknown>[] = [],
  overrides: Record<string, unknown> = {},
): Response {
  const tagNames = [...new Set(pages.flatMap((page) => Array.isArray(page.tags) ? page.tags as string[] : []))]
  return jsonResponse({
    data: {
      wikiIndex: {
        pagesTotal: pages.length,
        pagesReadable: pages.length,
        pagesUnreadable: 0,
        pages: {
          totalCount: pages.length,
          edges: pages.map((node) => ({ cursor: `cursor-${String(node.slug)}`, node })),
          pageInfo: {
            hasNextPage: false,
            hasPreviousPage: false,
            startCursor: pages.length > 0 ? `cursor-${String(pages[0]?.slug)}` : null,
            endCursor: pages.length > 0 ? `cursor-${String(pages[pages.length - 1]?.slug)}` : null,
          },
        },
        tags: tagNames.map((tag) => ({ tag, count: pages.filter((page) => Array.isArray(page.tags) && (page.tags as string[]).includes(tag)).length })),
        sources: ['DIRECT_EXPERIENCE', 'RESEARCH', 'EXPERIMENT', 'OBSERVATION'].map((source) => ({
          source,
          count: pages.filter((page) => page.source === source).length,
        })),
        lint: gqlWikiIndexLint(),
        ...overrides,
      },
    },
  })
}

function gqlWikiPage(slug: string, overrides: Record<string, unknown> = {}): Response {
  const {
    bodyMarkdown,
    outgoingLinks,
    embeds,
    backlinks,
    lintFindings,
    detail,
    ...common
  } = overrides
  return jsonResponse({
    data: {
      wikiPage: {
        id: btoa(`WikiPage:${slug}`),
        slug,
        file: `${slug}.md`,
        title: `Title of ${slug}`,
        summary: '',
        source: 'OBSERVATION',
        author: 'librarian',
        created: '2026-11-20T00:00:00Z',
        updated: '2026-11-24T05:00:00Z',
        revision: 1,
        tags: [],
        sha256: `sha-${slug}`,
        ...common,
        detail: {
          bodyMarkdown: bodyMarkdown ?? `Body of ${slug}`,
          outgoingLinks: outgoingLinks ?? [],
          embeds: embeds ?? [],
          backlinks: backlinks ?? [],
          lintFindings: lintFindings ?? [],
          ...(detail as Record<string, unknown> | undefined),
        },
      },
    },
  })
}

function gqlWikiIndexLint(overrides: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    totalFindings: 0,
    logHoleSuppressed: false,
    orphans: [],
    counts: [],
    duplicateTitleCandidates: [],
    findings: [],
    ...overrides,
  }
}

function gqlWikiLint(overrides: Record<string, unknown> = {}): Response {
  return jsonResponse({
    data: {
      wikiLint: {
        pagesTotal: 0,
        pagesUnreadable: 0,
        logHoleSuppressed: false,
        logUnknownAction: 0,
        logUnreadableLine: 0,
        counts: [],
        duplicateTitleCandidates: [],
        findings: [],
        ...overrides,
      },
    },
  })
}

function gqlWikiLog(
  entries: readonly Record<string, unknown>[] = [],
  overrides: Record<string, unknown> = {},
): Response {
  return jsonResponse({
    data: {
      wikiLog: {
        totalLines: entries.length,
        unknownAction: 0,
        unreadableLine: 0,
        limit: 100,
        entries,
        ...overrides,
      },
    },
  })
}

function gqlWikiSearch(
  results: readonly Record<string, unknown>[] = [],
  overrides: Record<string, unknown> = {},
): Response {
  return jsonResponse({
    data: {
      wikiSearch: {
        query: '',
        limit: 30,
        results,
        ...overrides,
      },
    },
  })
}

async function selectWikiView(container: HTMLElement, view: string) {
  await vi.waitFor(() => {
    const selector = container.querySelector<HTMLSelectElement>('select[aria-label="Wiki 보기"]')
    expect(selector).not.toBeNull()
    selector!.value = view
    selector!.dispatchEvent(new Event('change', { bubbles: true }))
  })
}

async function flushUi(rounds = 6): Promise<void> {
  for (let i = 0; i < rounds; i++) {
    await act(async () => {
      await new Promise((r) => setTimeout(r, 0))
    })
  }
}

describe('workspaces/knowledge', () => {
  it('keeps the world diff when its retrieval history cannot be observed', () => {
    const counts = { added: 2 }
    const unavailable = decodeWorldDiff({
      counts,
      retrieval_heat: { status: 'incomplete', failed_event_sources: 1 },
    })
    expect(unavailable).toMatchObject({
      ok: true, value: { counts: { added: 2 }, retrievalHeat: null },
    })
    const complete = decodeWorldDiff({
      counts,
      retrieval_heat: { status: 'complete', hot: 0, warm: 0, cold: 0, never_retrieved: 2, total_events: 0 },
    })
    expect(complete).toMatchObject({
      ok: true, value: { retrievalHeat: { neverRetrieved: 2, totalEvents: 0 } },
    })
  })

  let container: HTMLDivElement
  const origFetch = globalThis.fetch
  const readState = () => container.querySelector<HTMLElement>('[data-testid="read-state"]')
  const rereadButton = () => readState()!.querySelector('button')!

  beforeAll(async () => {
    await Promise.all([
      preloadKnowledgeSubroute('wiki'),
      preloadKnowledgeSubroute('artifacts'),
      preloadKnowledgeSubroute('memory'),
    ])
  })

  beforeEach(() => {
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    authSession.value = makeSignedInSession({ role: 'admin' })
    resetObserverStateForTests()
    resetTimeWindowForTests('24h')
    resourceCache.clearAll()
    vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockReturnValue(480)
    vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockReturnValue(600)
    vi.spyOn(HTMLElement.prototype, 'offsetHeight', 'get').mockReturnValue(480)
    vi.spyOn(HTMLElement.prototype, 'offsetWidth', 'get').mockReturnValue(600)
    vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockReturnValue({
      width: 600,
      height: 480,
      top: 0,
      left: 0,
      bottom: 480,
      right: 600,
      x: 0,
      y: 0,
      toJSON() {
        return {}
      },
    } as DOMRect)
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    globalThis.fetch = origFetch
    vi.restoreAllMocks()
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    resetTimeWindowForTests('24h')
    resetAuthStateForTests()
    resetObserverStateForTests()
  })

  it('Artifacts reads a published document for a signed-in worker member', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    const artifact = {
      id: 'artifact-0123456789abcdef0123456789abcdef',
      revision: 1,
      title: 'Shared Runbook',
      summary: 'published for the workspace',
      format: 'markdown',
      author: 'sangsu',
      created_at: '2026-11-26T00:00:00Z',
      body: { _blob: { sha256: 'e'.repeat(64), bytes: 32 } },
      task_id: null,
      goal_id: null,
    }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isPublishedArtifactsListGqlUrl(url)) return jsonResponse(makePublishedArtifactsListingGqlEnvelope({ artifacts: [artifact], diagnostics: [] }))
      if (isPublishedArtifactDetailGqlUrl(url) && parseGqlVariables(url).artifactId === artifact.id) {
        return jsonResponse(makePublishedArtifactDocumentGqlEnvelope({ artifact, content: 'Member readable runbook body', revisions: [] }))
      }
      return jsonResponse({ error: 'unexpected route' }, 404)
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="artifacts" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(10)

    expect(container.querySelector('[data-testid="artifacts-admin-locked"]')).toBeNull()
    expect(container.textContent).toContain('Shared Runbook')
    expect(container.textContent).toContain('Member readable runbook body')
  })

  it('shows Wiki lint and revision-log failures and recovers on retry', async () => {
    let lintDenied = false
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'WikiTabLintQuery' && lintDenied) return jsonResponse({ error: 'lint denied' }, 403)
      if (gql?.op === 'WikiTabIndexQuery' || gql?.op === 'WikiTabLintQuery') return gqlWikiIndex([])
      if (gql?.op === 'WikiLogPanelQuery') {
        return jsonResponse({ error: 'journal unavailable' }, 404)
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    await selectWikiView(container, 'lint')
    await flushUi()
    lintDenied = true
    observer.rereadMountedViews()
    await flushUi()
    expect(container.querySelector('[role="alert"]')?.textContent).toContain('lint denied')
    expect(container.textContent).not.toContain('Lint 보고서 불러오는 중…')

    lintDenied = false
    rereadButton().click()
    await flushUi()
    expect(container.querySelector('[role="alert"]')).toBeNull()
    expect(container.textContent).toContain('Lint 경고가 없습니다')

    await selectWikiView(container, 'log')
    await flushUi()
    expect(container.querySelector('[role="alert"]')?.textContent).toContain('journal unavailable')
    expect(container.textContent).not.toContain('로그 불러오는 중…')
  })

  it('shows an index absence as a Lint error instead of loading forever', async () => {
    globalThis.fetch = vi.fn(async () => jsonResponse({ error: 'wiki index unavailable' }, 404)) as typeof fetch
    render(html`<${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    await vi.waitFor(() => {
      expect(container.querySelector('[role="alert"]')?.textContent).toContain('wiki index unavailable')
    })
    expect(container.textContent).not.toContain('Lint 보고서 불러오는 중…')
  })

  it('retires a successful Lint report when its refresh is absent', async () => {
    let removed = false
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'WikiTabLintQuery' && removed) return jsonResponse({ error: 'wiki index removed' }, 404)
      if (gql?.op === 'WikiTabIndexQuery' || gql?.op === 'WikiTabLintQuery') return gqlWikiIndex([])
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    await selectWikiView(container, 'lint')
    await flushUi()
    expect(container.textContent).toContain('Lint 경고가 없습니다')
    removed = true
    observer.rereadMountedViews()
    await vi.waitFor(() => {
      expect(container.querySelector('[role="alert"]')?.textContent).toContain('wiki index removed')
    })
    expect(container.textContent).not.toContain('Lint 경고가 없습니다')
    expect(container.textContent).not.toContain('Lint 보고서 불러오는 중…')
  })

  it('keeps a valid Lint report when an earlier Pages search fails late', async () => {
    let finishSearch!: (response: Response) => void
    const searchResponse = new Promise<Response>((resolve) => { finishSearch = resolve })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'WikiSearchQuery') return searchResponse
      if ((gql?.op === 'WikiTabIndexQuery' || gql?.op === 'WikiTabLintQuery')) return gqlWikiIndex([])
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    const search = container.querySelector<HTMLInputElement>('input[type="search"]')!
    search.value = 'late'
    search.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi(2)
    search.form!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
    await flushUi(2)

    await selectWikiView(container, 'lint')
    await flushUi()
    expect(container.textContent).toContain('Lint 경고가 없습니다')
    finishSearch(jsonResponse({ error: 'search unavailable' }, 503))
    await flushUi()

    await vi.waitFor(() => {
      expect(container.textContent).toContain('Lint 경고가 없습니다')
      expect(container.querySelector('[role="alert"]')).toBeNull()
    })
    expect(container.textContent).not.toContain('Lint 보고서 조회 실패')
    expect(container.textContent).not.toContain('Wiki 검색 실패')
  })

  it('keeps an index absence visible when an earlier Pages search succeeds late', async () => {
    let finishSearch!: (response: Response) => void
    const searchResponse = new Promise<Response>((resolve) => { finishSearch = resolve })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'WikiSearchQuery') return searchResponse
      if ((gql?.op === 'WikiTabIndexQuery' || gql?.op === 'WikiTabLintQuery')) return jsonResponse({ error: 'wiki index unavailable' }, 404)
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    const search = container.querySelector<HTMLInputElement>('input[type="search"]')!
    search.value = 'late'
    search.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi(2)
    search.form!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
    await flushUi(2)

    await vi.waitFor(() => {
      expect(container.querySelector('[role="alert"]')?.textContent).toContain('wiki index unavailable')
    })
    finishSearch(gqlWikiSearch([]))
    await flushUi()

    await vi.waitFor(() => {
      expect(container.querySelector('[role="alert"]')?.textContent).toContain('wiki index unavailable')
      expect(container.textContent).not.toContain('Lint 보고서 불러오는 중…')
    })
  })

  const duplicateTitleCandidates = [
    { pageA: 'study-ai', titleA: '스터디 — AI 트랙 진도표', pageB: 'study-ml', titleB: '스터디 — ML 트랙 진도표', reason: 'near_duplicate_title' },
    { pageA: 'study-ai', titleA: '스터디 — AI 트랙 진도표', pageB: 'study-rocq', titleB: '스터디 — Rocq 트랙 진도표', reason: 'near_duplicate_title' },
    { pageA: 'study-ml', titleA: '스터디 — ML 트랙 진도표', pageB: 'study-rocq', titleB: '스터디 — Rocq 트랙 진도표', reason: 'near_duplicate_title' },
  ]

  async function mountWikiLint(overrides: Record<string, unknown>): Promise<readonly string[]> {
    const operations: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op) operations.push(gql.op)
      if ((gql?.op === 'WikiTabIndexQuery' || gql?.op === 'WikiTabLintQuery')) {
        const findings = Array.isArray(overrides.findings) ? overrides.findings.length : 0
        return gqlWikiIndex([], { lint: gqlWikiIndexLint({ totalFindings: findings, ...overrides }) })
      }
      if (gql?.op === 'WikiTabLintQuery') return gqlWikiLint(overrides)
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    await selectWikiView(container, 'lint')
    await flushUi()
    return operations
  }

  it('separates informational lint and similar-title candidates from warning badges', async () => {
    const operations = await mountWikiLint({
      counts: [{ kind: 'UNSUPPORTED_LINK', count: 1 }, { kind: 'BROKEN_LINK', count: 1 }],
      duplicateTitleCandidates,
      findings: [
        { kind: 'UNSUPPORTED_LINK', subject: 'study-rocq', page: 'study-rocq', file: null, line: 5, target: '/dashboard#/knowledge/artifacts/artifact-5f2b45304b09a29c0148aea108a73d20', form: 'anchor', reason: null },
        { kind: 'BROKEN_LINK', subject: 'page-a', page: 'page-a', file: null, line: 8, target: 'gone.md', form: null, reason: null },
      ],
    })

    const master = container.querySelector('.md-master')!
    expect(master.querySelector('.kn-chips [title="unsupported_link"]')?.className).toContain('kn-badge--info')
    expect(master.querySelector('.kn-chips [title="duplicate_title_candidates"]')?.className).toContain('kn-badge--info')
    expect(master.querySelector('.kn-chips [title="broken_link"]')?.className).toContain('kn-badge--warn')
    expect(master.querySelector('.kn-card-row [title="unsupported_link"]')?.className).toContain('kn-badge--info')
    expect(master.querySelector('.kn-card-row [title="broken_link"]')?.className).toContain('kn-badge--warn')
    expect(master.querySelector('.kn-notice--info')?.textContent).toContain('중복 제목 후보 3쌍')
    expect(master.querySelector('.kn-notice--warn')).toBeNull()
    expect(operations).toContain('WikiTabLintQuery')
  })

  it('shows similar-title candidates without a contradictory empty-warning notice', async () => {
    const operations = await mountWikiLint({ duplicateTitleCandidates })

    const master = container.querySelector('.md-master')!
    expect(master.querySelector('.kn-notice--info')?.textContent).toContain('중복 제목 후보 3쌍')
    expect(master.querySelector('.kn-notice--warn')).toBeNull()
    expect(master.textContent).not.toContain('Lint 경고가 없습니다')
    expect(operations).toContain('WikiTabLintQuery')
  })

  it('Wiki aborts stale detail fetch on rapid selection switch so an earlier slow response never overwrites current selection', async () => {
    let resolveSlowA!: (resp: Response) => void
    const abortedSignals: string[] = []

    const makePageResponse = (slug: string, title: string, body: string) =>
      gqlWikiPage(slug, { title, summary: `${slug} summary`, bodyMarkdown: body })

    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if ((gql?.op === 'WikiTabIndexQuery' || gql?.op === 'WikiTabLintQuery')) {
        return Promise.resolve(gqlWikiIndex([
          gqlWikiRow('page-a', { title: 'Page A', updated: '2026-11-24T05:01:00Z', sha256: 'sha-a' }),
          gqlWikiRow('page-b', { title: 'Page B', updated: '2026-11-24T05:00:00Z', sha256: 'sha-b' }),
        ]))
      }
      if (gql?.op === 'WikiPageDetailQuery' && gql.vars.slug === 'page-a') {
        init?.signal?.addEventListener('abort', () => abortedSignals.push('page-a'))
        return new Promise<Response>((resolve) => {
          resolveSlowA = resolve
        })
      }
      if (gql?.op === 'WikiPageDetailQuery' && gql.vars.slug === 'page-b') {
        return Promise.resolve(makePageResponse('page-b', 'Page B', 'Fresh Body B'))
      }
      return Promise.resolve(jsonResponse({}))
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(4)

    // Switch immediately to Page B while Page A request is still pending
    const pageBBtn = [...container.querySelectorAll('button.kn-row-btn')].find((b) =>
      b.textContent?.includes('Page B'),
    ) as HTMLButtonElement
    expect(pageBBtn).toBeDefined()
    pageBBtn.click()
    await flushUi(4)

    expect(abortedSignals).toContain('page-a')
    expect(container.textContent).toContain('Fresh Body B')

    // Late resolution of Page A must NOT overwrite Page B
    resolveSlowA(makePageResponse('page-a', 'Page A', 'STALE BODY A'))
    await flushUi(4)
    expect(container.textContent).toContain('Fresh Body B')
    expect(container.textContent).not.toContain('STALE BODY A')
  })

  it.each(['retry unchanged', 'combine both edits', 'keep the server body'])('compares the current Wiki draft before retry (%s)', async mode => {
    const putBodies: unknown[] = []
    let putCount = 0
    let pageVersion = 1
    const serverBody = 'Line 1\nServer Updated Line 2'
    const submitted = 'Line 1\nMy Local Line 2'
    const combining = mode === 'combine both edits'
    const resolved = combining ? 'Line 1\nCombined detail\nServer Updated Line 2'
      : mode === 'keep the server body' ? serverBody : submitted

    const makePage = (rev: number, sha: string, body: string) => ({
      id: btoa('WikiPage:arch-notes'),
      slug: 'arch-notes',
      file: 'arch-notes.md',
      title: 'Architecture Notes',
      summary: 'Core invariants',
      source: 'OBSERVATION',
      author: 'librarian',
      created: '2026-11-20T00:00:00Z',
      updated: '2026-11-24T05:00:00Z',
      revision: rev,
      tags: ['core'],
      sha256: sha,
      detail: { bodyMarkdown: body, outgoingLinks: [], embeds: [], backlinks: [], lintFindings: [] },
    })

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'WikiTabSaveMutation') {
        putCount += 1
        putBodies.push(gql.vars.input)
        if (putCount === 1) {
          pageVersion = 2
          return jsonResponse({
            data: {
              saveWikiPage: {
                __typename: 'SaveWikiPageConflict',
                message: 'expected_sha256 mismatch',
                currentPage: makePage(2, 'sha-v2', serverBody),
              },
            },
          })
        }
        return jsonResponse({
          data: {
            saveWikiPage: {
              __typename: 'SaveWikiPageSuccess',
              action: 'UPDATED',
              slug: 'arch-notes',
              revision: 3,
              sha256: 'sha-v3',
              warnings: [],
              missingMediaRefs: [],
              savedPage: makePage(3, 'sha-v3', resolved),
            },
          },
        })
      }
      if (gql?.op === 'WikiPageDetailQuery' && gql.vars.slug === 'arch-notes') {
        const page = pageVersion === 1
          ? makePage(1, 'sha-v1', 'Line 1\nOriginal Line 2')
          : makePage(2, 'sha-v2', serverBody)
        return jsonResponse({ data: { wikiPage: page } })
      }
      if ((gql?.op === 'WikiTabIndexQuery' || gql?.op === 'WikiTabLintQuery')) {
        return gqlWikiIndex([
          gqlWikiRow('arch-notes', {
            title: 'Architecture Notes',
            summary: 'Core invariants',
            tags: ['core'],
            sourcesCount: 1,
            sha256: 'sha-v1',
          }),
        ])
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi()

    const form = within(container)
    fireEvent.click(form.getByRole('button', { name: '편집' }))
    await flushUi(2)

    const fill = (label: string, value: string) => fireEvent.input(form.getByLabelText(label), { target: { value } })
    const body = 'Markdown 본문 편집기'
    fill(body, submitted)
    await flushUi(2)

    // First mutation sends the original CAS values and returns the latest page in the same response.
    fireEvent.click(form.getByRole('button', { name: '저장' }))
    await flushUi()

    expect(putBodies[0]).toMatchObject({
      expectedSha256: 'sha-v1',
      expectedRevision: 1,
      body: submitted,
    })

    const comparison = () => container.querySelector('.kn-conflict-box')
    expect(comparison()?.textContent).toContain('Server Updated Line 2')
    expect(comparison()?.textContent).toContain('My Local Line 2')
    if (combining) {
      fill('제목', '  Combined notes  ')
      fill('페이지 요약', '  Both drafts  ')
      fill('태그', ' core, , review ')
    } else if (mode === 'keep the server body') {
      fill('태그', '')
    }
    if (resolved !== submitted) fill(body, resolved)
    await flushUi()
    expect(putBodies).toHaveLength(1)
    const shown = comparison()?.textContent
    const metadata = (selector: string) => [...container.querySelectorAll('.kn-conflict-box ' + selector)]
      .map(item => item.textContent)
    const replaced = metadata('del')
    const included = metadata('ins')
    fireEvent.click(form.getByRole('button', { name: /내 수정본 저장/ }))
    await flushUi()

    expect(putBodies).toHaveLength(2)
    expect(putBodies[1]).toMatchObject({
      expectedSha256: 'sha-v2',
      expectedRevision: 2,
      body: resolved,
    })
    if (mode === 'retry unchanged') {
      expect(replaced).toEqual([])
      expect(included).toEqual([])
      return
    }
    expect(shown).not.toContain('My Local Line 2')
    if (combining) {
      expect(shown).toContain('Combined detail')
      expect(shown).toContain('Server Updated Line 2')
      expect(replaced).toEqual(['Architecture Notes', 'Core invariants', 'core'])
      expect(included).toEqual(['Combined notes', 'Both drafts', 'core, review'])
      expect(putBodies[1]).toMatchObject({ title: included[0], summary: included[1], tags: ['core', 'review'] })
    } else {
      expect(replaced).toEqual(['core'])
      expect(putBodies[1]).toMatchObject({ tags: [] })
    }
  })

  it('Lean Artifacts renders HTML inside strict sandbox="" iframe with SHA-256 display', async () => {
    const sha = 'a'.repeat(64)
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isPublishedArtifactsListGqlUrl(url)) {
        return jsonResponse(makePublishedArtifactsListingGqlEnvelope({
          artifacts: [
            {
              id: 'artifact-0123456789abcdef0123456789abcdef',
              revision: 2,
              title: 'Benchmark Report',
              summary: 'Latency chart',
              format: 'html',
              author: 'sangsu',
              created_at: '2026-11-24T05:00:00Z',
              body: { _blob: { sha256: sha, bytes: 1024 } },
              task_id: null,
              goal_id: null,
            },
          ],
          diagnostics: [],
        }))
      }
      if (isPublishedArtifactDetailGqlUrl(url)) {
        return jsonResponse(makePublishedArtifactDocumentGqlEnvelope({
          artifact: {
            id: 'artifact-0123456789abcdef0123456789abcdef',
            revision: 2,
            title: 'Benchmark Report',
            summary: 'Latency chart',
            format: 'html',
            author: 'sangsu',
            created_at: '2026-11-24T05:00:00Z',
            body: { _blob: { sha256: sha, bytes: 1024 } },
            task_id: null,
            goal_id: null,
          },
          content: '<h1>Report</h1><script>alert(1)</script>',
          revisions: [],
        }))
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="artifacts" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi()

    const iframe = container.querySelector('iframe.kn-artifact-frame') as HTMLIFrameElement
    expect(iframe).not.toBeNull()
    expect(iframe.getAttribute('sandbox')).toBe('')
    const shaEl = container.querySelector('[data-testid="artifact-sha256"]')
    expect(shaEl).not.toBeNull()
    expect(shaEl?.textContent).toContain(sha)
    expect(container.querySelector('[data-testid="artifact-sha-copy"]')).toBeNull()
    // Secondary actions (SHA-256 복사, 메타데이터) folded into ⋯ PopoverMenu
    container.querySelector<HTMLButtonElement>('[data-testid="artifact-detail-actions"]')!.click()
    await flushUi()
    expect(container.querySelector('[data-testid="artifact-action-copy-sha"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="artifact-action-metadata"]')).not.toBeNull()
  })

  it('uses the World window end count and keeps dated changes when totals are unavailable', () => {
    const ticks = [
      { rev: 1, fact_id: 'a', recorded_at: '2026-12-01T01:00:00Z', op: 'added' },
      { rev: 2, fact_id: 'b', recorded_at: '2026-12-01T03:00:00Z', op: 'added' },
    ]
    const flow = (range: Record<string, unknown>, revisions = ticks, missing = 0) => {
      const decoded = decodeWorldDiff({
        source: 'world_memory_db', observed_rev: 3,
        range: { window: '24h', from_unix: Date.UTC(2026, 11, 1) / 1000, to_unix: Date.UTC(2026, 11, 2) / 1000, ...range },
        history: { missing_evidence: missing }, unparseable_timestamps: 0,
        counts: { total_claims_now: 3, incomplete_batches: 0, aborted_batches: 0 },
        revisions,
      })
      if (!decoded.ok) throw new Error(decoded.error)
      return buildMemoryFlowSeries(decoded.value)
    }
    expect(flow({ end_total: 2 }).netTotal).toEqual([1, 2])
    expect(flow({ end_total: 0 }, [ticks[0]!, { ...ticks[1]!, op: 'retracted' }]).netTotal).toEqual([1, 0])
    for (const range of [{}, { end_total: null }, { end_total: -1 }, { end_total: 1.5 }, { end_total: '2' }]) {
      expect(flow(range).netTotal).toBeNull()
      expect(flow(range).added).toEqual([1, 1])
    }
    expect(flow({ end_total: 2 }, ticks, 1).netTotal).toBeNull()
    expect(flow({ end_total: 2 }, [ticks[0]!, { ...ticks[1]!, recorded_at: '' }]).netTotal).toBeNull()
    expect(flow({ end_total: 2 }, [ticks[0]!, { ...ticks[1]!, rev: 1 }]).netTotal).toBeNull()
    expect(flow({ end_total: 2 }, [ticks[0]!, { ...ticks[1]!, op: 'unknown' }]).netTotal).toBeNull()
    expect(flow({ end_total: 1 }).netTotal).toBeNull()
    expect(flow({ end_total: 2, from_unix: null }).netTotal).toBeNull()
    expect(flow({ end_total: 2, to_unix: Date.UTC(2026, 11, 1, 2) / 1000 }).netTotal).toBeNull()
    expect(flow({ end_total: 2, from_unix: Date.UTC(2026, 11, 1, 1) / 1000 + 0.75 }).netTotal).toEqual([1, 2])
    // A zero net change within one bucket can hide an impossible interim balance.
    const sameBucket = flow({ end_total: 0 }, [
      { ...ticks[0]!, op: 'retracted' }, { ...ticks[1]!, recorded_at: '2026-12-01T01:00:05Z' },
    ])
    expect(sameBucket.netTotal).toBeNull()
    expect(sameBucket.added).toEqual([1])
    expect(sameBucket.retracted).toEqual([-1])
  })

  it('World Memory passes scope=world synced to timeWindow, shows read-only conflicts, and executes Librarian recovery acts', async () => {
    // 1. Always includes scope=world
    expect(buildWorldMemoryDiffUrl('24h')).toBe('/api/v1/memory/diff?scope=world&window=24h')
    expect(buildWorldMemoryDiffUrl('30d')).toBe('/api/v1/memory/diff?scope=world&window=30d')

    // 2. All 5 Librarian Recovery Act payloads
    expect(buildMemoryRecoveryPayload({ action: 'resume' })).toEqual({ ok: true, value: { action: 'resume' } })
    expect(buildMemoryRecoveryPayload({ action: 'adopt', observed: 'abc123' })).toEqual({ ok: true, value: { action: 'adopt', observed: 'abc123' } })
    expect(buildMemoryRecoveryPayload({ action: 'restart_reading', observed: 'log-1' })).toEqual({ ok: true, value: { action: 'restart_reading', observed: 'log-1' } })
    expect(buildMemoryRecoveryPayload({ action: 'skip_item', turnLog: 'log-1', line: 42, store: 'ordinary', at: 0 })).toEqual({
      ok: true,
      value: { action: 'skip_item', target: { kind: 'head_item', turn_log: 'log-1', line: 42, store: 'ordinary', at: 0 } },
    })
    expect(buildMemoryRecoveryPayload({ action: 'skip_item', turnLog: 'log-1', line: 42, store: 'ordinary' }).ok).toBe(false)
    expect(buildMemoryRecoveryPayload({ action: 'skip_item', turnLog: 'log-1', line: 42, at: 0 }).ok).toBe(false)
    expect(buildMemoryRecoveryPayload({ action: 'skip_item', turnLog: '', line: 0 }).ok).toBe(false)
    expect(buildMemoryRecoveryPayload({ action: 'skip_line', offset: Number.NaN }).ok).toBe(false)
    expect(buildMemoryRecoveryPayload({ action: 'skip_line', offset: '1e3' }).ok).toBe(false)
    expect(buildMemoryRecoveryPayload({ action: 'skip_item', turnLog: 'log-1', line: '0x10' }).ok).toBe(false)
    expect(buildMemoryRecoveryPayload({ action: 'skip_item', turnLog: 'log-1', line: ' 42 ', store: 'ordinary', at: '0' })).toEqual({
      ok: true,
      value: { action: 'skip_item', target: { kind: 'head_item', turn_log: 'log-1', line: 42, store: 'ordinary', at: 0 } },
    })
    expect(buildMemoryRecoveryPayload({ action: 'skip_line', offset: 128 })).toEqual({
      ok: true,
      value: { action: 'skip_line', offset: 128 },
    })

    // 3. Memory Flow series builder
    const flow = buildMemoryFlowSeries({
      window: '24h', rangeEndTotal: 12,
      rangeStartSec: Date.UTC(2026, 10, 24) / 1000, rangeEndSec: Date.UTC(2026, 10, 25) / 1000,
      counts: { totalClaimsNow: 12, added: 2, updated: 0, retracted: 1, incompleteBatches: 0, abortedBatches: 0 },
      retrievalHeat: { hot: 2, warm: 3, cold: 1, neverRetrieved: 6, totalEvents: 10 },
      revisions: [
        { rev: 1, batchId: 'b1', factId: 'f1', recordedAt: '2026-11-24T01:00:00Z', op: 'added' },
        { rev: 2, batchId: 'b1', factId: 'f2', recordedAt: '2026-11-24T01:10:00Z', op: 'added' },
        { rev: 3, batchId: 'b2', factId: 'f3', recordedAt: '2026-11-24T03:00:00Z', op: 'retracted' },
      ],
      added: [],
      updated: [],
      retracted: [],
    })
    expect(flow.added).toEqual([2, 0])
    expect(flow.retracted).toEqual([0, -1])
    expect(flow.netTotal).toEqual([13, 12])

    // 4. Mounted World Memory UI integration: scope=world sync + conflicts read-only + 1-click recovery act
    const fetchedUrls: string[] = []
    const actPosts: { url: string; body: unknown }[] = []
    let failSevenDayRead!: (response: Response) => void
    let worldAvailable = true

    const mvccWorld = {
      schema_version: 1,
      instance_id: 'inst-1',
      generated_at_unix: 1732430000,
      data: {
        source: 'world_memory_db',
        ledger_state: 'available',
        inventory: { ledger_sha256: 'mvcc-sha-1', claims_count: 1, facts_count: 4, conflicts_count: 1, excluded_count: 0 },
        world_mvcc: { digest_revision: 19, digest_sha256: 'dig-1', edges_count: 8, index_count: 4, canonical_count: 3, wiki_count: 2, artifact_count: 1, resource_count: 0 },
        claims: [
          { claim_id: 'c-1', claim: 'main is squash-only', stage: 'canonical', supporting_keepers: ['sangsu'], support_count: 3, has_source_bound: true },
        ],
        active_conflicts: [
          {
            conflict_id: 'cf-1',
            description: 'Competing port numbers',
            member_count: 2,
            competing_claims: [
              { store_kind: 'source_bound', keeper_id: 'sangsu', path: 'docs/a.md', claim_sha256: 'aaa111', resolved: false, claim: 'Port is 8935' },
              { store_kind: 'ordinary', keeper_id: 'dreamer', path: null, claim_sha256: 'bbb222', resolved: false, claim: 'Port is 8080' },
            ],
          },
        ],
        briefing: { status: 'current', text: 'System healthy.', source_ids_count: 1 },
        recent_batches: { status: 'available', error: null, last_committed_seq: 10, committed_changes_count: 2, incomplete_batches_count: 0, aborted_batches_count: 0, recent_changes: [] },
        librarian_writers: {
          writers: 'running',
          error: 1,
          warn: 0,
          keepers: [
            {
              keeper: 'sangsu',
              row: {
                state: 'stopped',
                stop: 'snapshot_mismatch',
                available_acts: ['resume', 'adopt'],
                snapshot_file: { sha: 'snapsha999', bytes: 2048 },
              },
            },
          ],
        },
      },
    }

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      fetchedUrls.push(url)
      if (isWorldMemoryGraphql(input)) {
        return worldAvailable
          ? jsonResponse(worldMemoryGraphqlBody(mvccWorld))
          : jsonResponse({ error: 'world unavailable' }, 500)
      }
      if (url.startsWith('/api/v1/memory/diff')) {
        if (url.includes('window=7d')) return new Promise(resolve => { failSevenDayRead = resolve })
        return jsonResponse({
          schema_version: 1,
          instance_id: 'inst-1',
          generated_at_unix: 1732430000,
          data: {
            scope: { kind: 'world' },
            range: { window: url.includes('7d') ? '7d' : '24h', from_rev: 1, to_rev: 3, from_unix: null, to_unix: null },
            counts: { total_claims_now: 1, added: 1, updated: 0, retracted: 0, incomplete_batches: 0, aborted_batches: 0 },
            retrieval_heat: { status: 'complete', hot: 1, warm: 0, cold: 0, never_retrieved: 0, total_events: 1, unreadable_event_lines: 0 },
            revisions: [],
            added: [{ fact_id: 'c-1' }],
            updated: [],
            retracted: [],
            unparseable_timestamps: 0,
          },
        })
      }
      if (url === '/api/v1/keepers/sangsu/memory/act' && init?.method === 'POST') {
        actPosts.push({ url, body: JSON.parse(String(init.body)) })
        return jsonResponse({ outcome: 'acted', store: 'open' })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="memory" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi()

    within(container).getByText('관계와 상세', { selector: 'button' }).click()
    await flushUi()
    expect(fetchedUrls).toContain('/api/v1/memory/diff?scope=world&window=24h')
    expect(container.textContent).toContain('main is squash-only')

    // Changing global timeWindow automatically re-fetches /api/v1/memory/diff?scope=world&window=7d
    setTimeWindow('7d')
    await flushUi()
    expect(fetchedUrls).toContain('/api/v1/memory/diff?scope=world&window=7d')
    expect(fetchedUrls.filter(url => isWorldMemoryGraphql(url))).toHaveLength(1)
    expect(readState()?.textContent).toContain('불러오는 중')
    expect(container.textContent).not.toContain('+1 / ~0 / -0')
    expect(container.textContent).toContain('main is squash-only')
    failSevenDayRead(jsonResponse({ error: 'diff unavailable' }, 500))
    await vi.waitFor(() => expect(readState()?.textContent).toContain('diff unavailable'))
    expect(container.textContent).toContain('main is squash-only')
    setTimeWindow('24h')
    await flushUi()
    expect(container.textContent).toContain('+1 / ~0 / -0')
    expect(readState()).toBeNull()

    worldAvailable = false
    observer.rereadMountedViews()
    await vi.waitFor(() => expect(readState()?.textContent).toContain('공유 기억 조회 불가'))
    expect(container.textContent).toContain('+1 / ~0 / -0')
    worldAvailable = true
    rereadButton().click()
    await vi.waitFor(() => expect(readState()).toBeNull())
    expect(container.textContent).toContain('main is squash-only')

    // Active Conflicts tab shows side-by-side claims + honest read-only notice
    const conflictsTab = [...container.querySelectorAll('button[role="tab"]')].find((b) =>
      b.textContent?.includes('충돌'),
    ) as HTMLButtonElement
    conflictsTab.click()
    await flushUi(2)
    expect(container.textContent).toContain('읽기 전용 충돌 비교')
    expect(container.textContent).toContain('Port is 8935')
    expect(container.textContent).toContain('Port is 8080')

    // Librarian Writers tab: 1-click resume & adopt fire exact POST /api/v1/keepers/sangsu/memory/act
    const writersTab = [...container.querySelectorAll('button[role="tab"]')].find((b) =>
      b.textContent?.includes('Librarian Writers'),
    ) as HTMLButtonElement
    writersTab.click()
    await flushUi(2)

    const resumeBtn = [...container.querySelectorAll('button')].find((b) => b.textContent?.trim() === 'resume') as HTMLButtonElement
    resumeBtn.click()
    await flushUi()
    expect(actPosts[0]).toEqual({ url: '/api/v1/keepers/sangsu/memory/act', body: { action: 'resume' } })

    const adoptBtn = [...container.querySelectorAll('button')].find((b) => b.textContent?.trim() === 'adopt') as HTMLButtonElement
    adoptBtn.click()
    await flushUi()
    expect(actPosts[1]).toEqual({
      url: '/api/v1/keepers/sangsu/memory/act',
      body: { action: 'adopt', observed: 'snapsha999' },
    })
  })

  it('keeps Wiki filters and links compact and shares the Memory time window', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const gql = parseGraphqlRequest(input, init)
      if ((gql?.op === 'WikiTabIndexQuery' || gql?.op === 'WikiTabLintQuery')) {
        return gqlWikiIndex([
          gqlWikiRow('design-notes', {
            title: 'Design Notes',
            summary: 'Summary',
            author: 'sangsu',
            created: '2026-11-25T00:00:00Z',
            updated: '2026-11-26T00:00:00Z',
            tags: ['ux', 'dashboard'],
            backlinkCount: 1,
            outgoingLinkCount: 1,
            sourcesCount: 1,
            sha256: 'sha-design',
          }),
        ])
      }
      if (gql?.op === 'WikiPageDetailQuery' && gql.vars.slug === 'design-notes') {
        return gqlWikiPage('design-notes', {
          title: 'Design Notes',
          summary: 'Summary',
          author: 'sangsu',
          created: '2026-11-25T00:00:00Z',
          updated: '2026-11-26T00:00:00Z',
          tags: ['ux'],
          sha256: 'sha-design',
          bodyMarkdown: '# Hello Wiki',
          backlinks: ['overview'],
          outgoingLinks: [{ kind: 'PAGE', shape: null, target: 'architecture', text: 'Architecture', raw: 'architecture.md', line: 3, exists: true }],
        })
      }
      if (isWorldMemoryGraphql(input)) {
        return jsonResponse(worldMemoryGraphqlBody({
          schema_version: 1,
          instance_id: 'inst-1',
          generated_at_unix: 1732430000,
          data: {
            source_kind: 'world_memory_db',
            inventory: { ledger_sha256: 'sha-world', claims_count: 1, facts_count: 1, conflicts_count: 0, excluded_count: 0 },
            claims: [],
            active_conflicts: [],
            briefing: { status: 'current', text: 'Briefing', source_ids_count: 1 },
            writers: { mode: 'running', error_count: 0, warn_count: 0, rows: [] },
          },
        }))
      }
      if (url.startsWith('/api/v1/memory/diff')) {
        return jsonResponse({
          schema_version: 1,
          instance_id: 'inst-1',
          generated_at_unix: 1732430000,
          data: {
            range: { window: '24h', from_rev: 1, to_rev: 2, from_unix: null, to_unix: null },
            counts: { added: 1, updated: 0, retracted: 0, incomplete_batches: 0, aborted_batches: 0 },
            retrieval_heat: { status: 'complete', hot: 1, warm: 0, cold: 0, never_retrieved: 0, total_events: 1, unreadable_event_lines: 0 },
            added: [{ claim_id: 'c-1', claim: 'Compact UI saves vertical space' }],
            updated: [],
            retracted: [],
            ticks: [],
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(3)

    const filters = container.querySelector<HTMLDetailsElement>('.kn-wiki-filters')!
    expect(filters.open).toBe(false)
    filters.querySelector('summary')!.click()
    const tagFilter = filters.querySelector<HTMLSelectElement>('[data-testid="wiki-tag-filter"]')!
    expect([...tagFilter.options].map(option => option.value)).toContain('ux')
    const linksDisclosure = await vi.waitFor(() => {
      const links = container.querySelector<HTMLDetailsElement>('[data-testid="wiki-links-disclosure"]')
      expect(links).not.toBeNull()
      return links!
    })
    expect(linksDisclosure?.open).toBe(false)
    expect(linksDisclosure?.querySelector('summary')?.textContent).toContain('Backlinks 1 · Outgoing 1')

    // Memory tab collapses Temporal Diff raw JSON
    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="memory" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(3)

    // One switch on screen picks the period, in the list and in the details.
    const periodSwitches = () => [...container.querySelectorAll('[data-testid="period-switch"]')].filter((el) => !el.closest('[hidden]'))
    expect(periodSwitches()).toHaveLength(1)
    within(container).getByText('관계와 상세', { selector: 'button' }).click()
    await flushUi()
    expect(periodSwitches()).toHaveLength(1)
    const diffTab = [...container.querySelectorAll<HTMLButtonElement>('[role="tab"]')]
      .find((b) => b.textContent?.includes('바뀐 기억'))!
    diffTab.click()
    await flushUi()
    const diffEntry = container.querySelector<HTMLDetailsElement>('[data-testid="memory-diff-entry"]')
    expect(diffEntry).not.toBeNull()
    expect(diffEntry?.open).toBe(false)
    expect(diffEntry?.querySelector('summary')?.textContent).toContain('Compact UI saves vertical space')
  })

  it('Wiki pane switch: "+ 새 페이지" shows the editor, the second time as the first', async () => {
    globalThis.fetch = vi.fn(async () => gqlWikiIndex([])) as typeof fetch

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    const shownPane = () => container.querySelector('.md-split')!.getAttribute('data-pane')
    const paneButtons = () => [...container.querySelectorAll<HTMLButtonElement>('.md-switch-btn')]
    const newPage = () => [...container.querySelectorAll<HTMLButtonElement>('button')].find((b) => b.textContent?.trim() === '+ 새 페이지')!

    // No page yet: the list, and no detail to switch to.
    expect(paneButtons().map((b) => b.textContent)).toEqual(['Wiki 인덱스', 'Wiki 본문'])
    expect(shownPane()).toBe('master')
    expect(paneButtons()[1]!.disabled).toBe(true)

    newPage().click()
    await flushUi(2)
    expect(shownPane()).toBe('detail')
    expect(container.querySelector('.md-detail textarea')).not.toBeNull()

    paneButtons()[0]!.click()
    await flushUi(2)
    expect(shownPane()).toBe('master')

    // The new page is what is selected already: the button still shows it.
    newPage().click()
    await flushUi(2)
    expect(shownPane()).toBe('detail')

    // Given up, it leaves the reader where it was asked for.
    const cancel = [...container.querySelectorAll<HTMLButtonElement>('.md-detail button')].find((b) => b.textContent?.trim() === '취소')!
    cancel.click()
    await flushUi(2)
    expect(shownPane()).toBe('master')
  })

  it('Wiki pane switch: a new page given up shows the list, not the page that was selected before it', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if ((gql?.op === 'WikiTabIndexQuery' || gql?.op === 'WikiTabLintQuery')) {
        return gqlWikiIndex([gqlWikiRow('page-a', { title: 'Page A' })])
      }
      if (gql?.op === 'WikiPageDetailQuery' && gql.vars.slug === 'page-a') {
        return gqlWikiPage('page-a', { title: 'Page A', bodyMarkdown: 'Body of page-a' })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    const shownPane = () => container.querySelector('.md-split')!.getAttribute('data-pane')
    const buttonNamed = (scope: string, label: string) =>
      [...container.querySelectorAll<HTMLButtonElement>(`${scope} button`)].find((b) => b.textContent?.trim() === label)!

    // The first page is selected on load. Nobody picked it.
    expect(shownPane()).toBe('master')
    expect(container.querySelector('.md-detail')!.textContent).toContain('Body of page-a')

    buttonNamed('.md-master', '+ 새 페이지').click()
    await flushUi(2)
    expect(shownPane()).toBe('detail')

    buttonNamed('.md-detail', '취소').click()
    await flushUi(2)
    expect(shownPane()).toBe('master')

    // Giving up an edit of the page is not leaving it.
    container.querySelector<HTMLButtonElement>('.md-master [role="listitem"] button')!.click()
    await flushUi(2)
    expect(shownPane()).toBe('detail')
    buttonNamed('.md-detail', '편집').click()
    await flushUi(2)
    buttonNamed('.md-detail', '취소').click()
    await flushUi(2)
    expect(shownPane()).toBe('detail')
  })

  it('Wiki opens on the detail for a link to one page', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if ((gql?.op === 'WikiTabIndexQuery' || gql?.op === 'WikiTabLintQuery')) {
        return gqlWikiIndex([
          gqlWikiRow('page-a', { title: 'Page A' }),
          gqlWikiRow('page-b', { title: 'Page B' }),
        ])
      }
      if (gql?.op === 'WikiPageDetailQuery' && gql.vars.slug === 'page-b') {
        return gqlWikiPage('page-b', {
          title: 'Page B',
          bodyMarkdown: 'Body of the linked page',
          backlinks: ['page-a'],
        })
      }
      if (gql?.op === 'WikiPageDetailQuery' && gql.vars.slug === 'page-a') {
        return gqlWikiPage('page-a', {
          title: 'Page A',
          bodyMarkdown: 'Body of the page that links to it',
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" entityId="page-b" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const shownPane = () => container.querySelector('.md-split')!.getAttribute('data-pane')

    // As it is first drawn, before anything is read: the page, on its way.
    expect(shownPane()).toBe('detail')
    expect(container.querySelector('.md-detail')!.textContent).toContain('Wiki 페이지 불러오는 중…')

    await flushUi()
    expect(shownPane()).toBe('detail')
    expect(container.querySelector('.md-detail')!.textContent).toContain('Body of the linked page')

    // A backlink followed from the page is read where the page was.
    container.querySelector<HTMLButtonElement>('.md-detail .kn-chips .btn-ghost')!.click()
    await flushUi()
    expect(shownPane()).toBe('detail')
    expect(container.querySelector('.md-detail')!.textContent).toContain('Body of the page that links to it')
  })

  it('Artifacts opens on the detail for a link to one artifact', async () => {
    const artifact = (id: string, title: string) => ({
      id, revision: 1, title, summary: '', format: 'markdown', author: 'sangsu',
      created_at: '2026-11-24T05:00:00Z', body: { _blob: { sha256: 'b'.repeat(64), bytes: 64 } },
      task_id: null, goal_id: null,
    })
    const first = artifact(`artifact-${'1'.repeat(32)}`, 'First report')
    const linked = artifact(`artifact-${'2'.repeat(32)}`, 'Linked report')
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isPublishedArtifactsListGqlUrl(url)) return jsonResponse(makePublishedArtifactsListingGqlEnvelope({ artifacts: [first, linked], diagnostics: [] }))
      if (isPublishedArtifactDetailGqlUrl(url) && parseGqlVariables(url).artifactId === linked.id) {
        return jsonResponse(makePublishedArtifactDocumentGqlEnvelope({ artifact: linked, content: 'Text of the linked report', revisions: [] }))
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="artifacts" entityId=${linked.id} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })

    // As it is first drawn, before anything is read: the artifact, on its way.
    expect(container.querySelector('.md-split')!.getAttribute('data-pane')).toBe('detail')
    expect(container.querySelector('.md-detail')!.textContent).toContain('산출물 본문 불러오는 중…')

    await flushUi()
    expect(container.querySelector('.md-split')!.getAttribute('data-pane')).toBe('detail')
    expect(container.querySelector('.md-detail')!.textContent).toContain('Linked report')
  })

  it('reads World Memory again when the observer says earlier reads may be behind', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const reconnectListeners = new Set<() => void>()
    vi.spyOn(observer, 'subscribeObserverReconnect').mockImplementation((listener) => {
      reconnectListeners.add(listener)
      return () => { reconnectListeners.delete(listener) }
    })
    const frameListeners = new Set<observer.ObserverListener>()
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
      frameListeners.add(listener)
      return () => { frameListeners.delete(listener) }
    })
    const envelope = { schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1732430000 }
    // Bodies that decode, so the reads hold values and a re-read must get past the cache.
    const world = { ...envelope, data: {
      source: 'world_memory_db',
      ledger_state: 'available',
      inventory: { ledger_sha256: 'mvcc-sha-1', claims_count: 1, facts_count: 1, conflicts_count: 0, excluded_count: 0 },
      world_mvcc: { digest_revision: 1, digest_sha256: 'dig-1', edges_count: 0, index_count: 1, canonical_count: 1, wiki_count: 0, artifact_count: 0, resource_count: 0 },
      claims: [{ claim_id: 'c-1', claim: 'main is squash-only', stage: 'canonical', supporting_keepers: ['sangsu'], support_count: 1, has_source_bound: true }],
      active_conflicts: [],
      briefing: { status: 'current', text: 'System healthy.', source_ids_count: 1 },
      recent_batches: { status: 'available', error: null, last_committed_seq: 1, committed_changes_count: 0, incomplete_batches_count: 0, aborted_batches_count: 0, recent_changes: [] },
      librarian_writers: { writers: 'running', error: 0, warn: 0, keepers: [] },
    } }
    const diff = { ...envelope, data: {
      scope: { kind: 'world' },
      range: { window: '24h', from_rev: 1, to_rev: 1, from_unix: null, to_unix: null },
      counts: { total_claims_now: 1, added: 0, updated: 0, retracted: 0, incomplete_batches: 0, aborted_batches: 0 },
      retrieval_heat: { status: 'complete', hot: 0, warm: 0, cold: 0, never_retrieved: 1, total_events: 0, unreadable_event_lines: 0 },
      revisions: [], added: [], updated: [], retracted: [], unparseable_timestamps: 0,
    } }
    const fetchedUrls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      fetchedUrls.push(url)
      if (isWorldMemoryGraphql(input)) return jsonResponse(worldMemoryGraphqlBody(world))
      if (url.startsWith('/api/v1/memory/diff')) return jsonResponse(diff)
      return jsonResponse({})
    }) as typeof fetch
    const worldReads = () => fetchedUrls.filter(url => isWorldMemoryGraphql(url)).length
    const reads = (path: string) => fetchedUrls.filter(url => url.startsWith(path)).length

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="memory" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    expect([worldReads(), reads('/api/v1/memory/diff')]).toEqual([1, 1])
    expect(container.textContent).not.toContain('조회 실패')
    expect(reconnectListeners.size).toBeGreaterThan(0)

    // What the observer does on a stream that may have left readers behind.
    resourceCache.invalidateAll()
    for (const listener of reconnectListeners) listener()
    await flushUi()
    expect([worldReads(), reads('/api/v1/memory/diff')]).toEqual([2, 2])

    // The server names the shared memory twice at once. One more read answers both.
    resourceCache.invalidateTopic('world_memory')
    for (let i = 0; i < 2; i++) {
      for (const listener of frameListeners) {
        listener({ event: 'message', id: null, data: { type: 'workspace_dataset_changed', dataset: 'world_memory' }, raw: '' })
      }
    }
    await vi.waitFor(() => expect([worldReads(), reads('/api/v1/memory/diff')]).toEqual([3, 3]))
    await flushUi()
    expect([worldReads(), reads('/api/v1/memory/diff')]).toEqual([3, 3])
  })

  describe('a link to one item, and the list read again', () => {
    const wikiFetch = (slugs: readonly string[]) => vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if ((gql?.op === 'WikiTabIndexQuery' || gql?.op === 'WikiTabLintQuery')) {
        return gqlWikiIndex(slugs.map((slug) => gqlWikiRow(slug, { title: `Title of ${slug}` })))
      }
      if (gql?.op === 'WikiPageDetailQuery' && typeof gql.vars.slug === 'string') {
        return slugs.includes(gql.vars.slug)
          ? gqlWikiPage(gql.vars.slug, { title: `Title of ${gql.vars.slug}` })
          : jsonResponse({ errors: [{ message: 'no such page' }] })
      }
      if (gql?.op === 'WikiTabLinkedPageQuery' && typeof gql.vars.slug === 'string') {
        return jsonResponse({
          data: {
            wikiPages: slugs.includes(gql.vars.slug) ? [gqlWikiRow(gql.vars.slug)] : [null],
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch
    const artifact = (digit: string, title: string) => ({
      id: `artifact-${digit.repeat(32)}`, revision: 1, title, summary: '', format: 'markdown', author: 'sangsu',
      created_at: '2026-11-24T05:00:00Z', body: { _blob: { sha256: 'b'.repeat(64), bytes: 64 } },
      task_id: null, goal_id: null,
    })
    const artifactFetch = (artifacts: readonly ReturnType<typeof artifact>[]) => vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isPublishedArtifactsListGqlUrl(url)) return jsonResponse(makePublishedArtifactsListingGqlEnvelope({ artifacts, diagnostics: [] }))
      if (isPublishedArtifactDetailGqlUrl(url)) {
        const id = parseGqlVariables(url).artifactId
        const found = artifacts.find((one) => one.id === id)
        if (found) return jsonResponse(makePublishedArtifactDocumentGqlEnvelope({ artifact: found, content: `Text of ${found.title}`, revisions: [] }))
        if (typeof id === 'string') {
          return jsonResponse({
            data: { publishedArtifact: { __typename: 'PublishedArtifactNotFound', artifactId: id } },
          })
        }
      }
      return jsonResponse({})
    }) as typeof fetch
    const detail = () => container.querySelector('.md-detail')!
    const selectedRows = () => [...container.querySelectorAll('.kn-row-btn[data-selected="true"]')]

    it('Wiki says a linked page is not in the list, and shows no other page in its place', async () => {
      globalThis.fetch = wikiFetch(['page-a'])
      render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" entityId="page-gone" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await flushUi()

      expect(container.querySelector('.md-split')!.getAttribute('data-pane')).toBe('detail')
      const absent = detail().querySelector('[data-testid="linked-item-absent"]')
      expect(absent?.textContent?.replace(/\s+/g, ' ').trim()).toBe('이 링크가 가리키는 Wiki 페이지(page-gone)가 목록에 없습니다.')
      // Why the page could not be read stays beside it.
      expect(detail().querySelector('[role="alert"]')).not.toBeNull()
      expect(detail().textContent).not.toContain('Body of page-a')
      expect(selectedRows()).toHaveLength(0)
    })

    it('Wiki keeps the page picked after a link when the index is read again', async () => {
      globalThis.fetch = wikiFetch(['page-a', 'page-b'])
      render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" entityId="page-b" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await flushUi()
      expect(detail().textContent).toContain('Body of page-b')

      const rowOfA = [...container.querySelectorAll<HTMLButtonElement>('button.kn-row-btn')]
        .find((button) => button.textContent?.includes('Title of page-a'))!
      rowOfA.click()
      await flushUi()
      expect(detail().textContent).toContain('Body of page-a')

      observer.rereadMountedViews()
      await flushUi()
      expect(detail().textContent).toContain('Body of page-a')
      expect(selectedRows().map((row) => row.textContent)).toEqual([expect.stringContaining('Title of page-a')])
    })

    it('Artifacts says a linked artifact is not in the list, and shows no other in its place', async () => {
      const first = artifact('1', 'First report')
      const gone = `artifact-${'9'.repeat(32)}`
      globalThis.fetch = artifactFetch([first])
      render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="artifacts" entityId=${gone} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await flushUi()

      expect(container.querySelector('.md-split')!.getAttribute('data-pane')).toBe('detail')
      const absent = detail().querySelector('[data-testid="linked-item-absent"]')
      expect(absent?.textContent?.replace(/\s+/g, ' ').trim()).toBe(`이 링크가 가리키는 산출물(${gone})가 목록에 없습니다.`)
      expect(detail().querySelector('[role="alert"]')).not.toBeNull()
      expect(detail().textContent).not.toContain('First report')
      expect(selectedRows()).toHaveLength(0)
    })

    it('Artifacts keeps the artifact picked after a link when the list is read again', async () => {
      const first = artifact('1', 'First report')
      const linked = artifact('2', 'Linked report')
      globalThis.fetch = artifactFetch([first, linked])
      render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="artifacts" entityId=${linked.id} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await flushUi()
      expect(detail().textContent).toContain('Text of Linked report')

      const rowOfFirst = [...container.querySelectorAll<HTMLButtonElement>('button.kn-row-btn')]
        .find((button) => button.textContent?.includes('First report'))!
      rowOfFirst.click()
      await flushUi()
      expect(detail().textContent).toContain('Text of First report')

      observer.rereadMountedViews()
      await flushUi()
      expect(detail().textContent).toContain('Text of First report')
      expect(selectedRows().map((row) => row.textContent)).toEqual([expect.stringContaining('First report')])
    })
  })

  it('Wiki pane switch: a search result, a lint finding and a log entry each show their page, picked again or not', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'WikiSearchQuery') {
        return gqlWikiSearch([
          {
            slug: 'page-b',
            title: 'Page B',
            summary: '',
            source: 'OBSERVATION',
            updated: '2026-11-24T05:00:00Z',
            revision: 1,
            tags: [],
            score: 1,
            matchTier: 'WHOLE_QUERY',
            snippets: [],
          },
        ], { query: 'b' })
      }
      if (gql?.op === 'WikiLogPanelQuery') {
        return gqlWikiLog([
          { idx: 0, writtenAt: 1732430000, action: 'updated', revision: 1, page: 'page-b', author: 'librarian', note: null },
        ])
      }
      if ((gql?.op === 'WikiTabIndexQuery' || gql?.op === 'WikiTabLintQuery')) {
        return gqlWikiIndex(
          [gqlWikiRow('page-a', { title: 'Page A' }), gqlWikiRow('page-b', { title: 'Page B' })],
          { lint: gqlWikiIndexLint({
            totalFindings: 1,
            counts: [{ kind: 'BROKEN_LINK', count: 1 }],
            findings: [{ kind: 'BROKEN_LINK', subject: 'page-a', page: 'page-a', file: null, line: null, target: null, form: null, reason: 'Link to a page that is not there' }],
          }) },
        )
      }
      if (gql?.op === 'WikiPageDetailQuery' && gql.vars.slug === 'page-a') return gqlWikiPage('page-a', { title: 'Page A' })
      if (gql?.op === 'WikiPageDetailQuery' && gql.vars.slug === 'page-b') return gqlWikiPage('page-b', { title: 'Page B' })
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    const shownPane = () => container.querySelector('.md-split')!.getAttribute('data-pane')
    const toList = async () => {
      container.querySelector<HTMLButtonElement>('.md-switch-btn')!.click()
      await flushUi(2)
      expect(shownPane()).toBe('master')
    }
    const detailText = () => container.querySelector('.md-detail')!.textContent

    expect(shownPane()).toBe('master')

    const search = container.querySelector<HTMLInputElement>('.md-master input[type="search"]')!
    search.value = 'b'
    search.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi(2)
    search.form!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
    await flushUi()
    const result = () => container.querySelector<HTMLButtonElement>('.kn-search-results .kn-row-btn')!
    result().click()
    await flushUi()
    expect(shownPane()).toBe('detail')
    expect(detailText()).toContain('Body of page-b')

    // The page of the result is the selected one now: picking it again shows it again.
    await toList()
    result().click()
    await flushUi(2)
    expect(shownPane()).toBe('detail')

    await toList()
    await selectWikiView(container, 'lint')
    await flushUi()
    container.querySelector<HTMLButtonElement>('.md-master .kn-card-row')!.click()
    await flushUi()
    expect(shownPane()).toBe('detail')
    expect(detailText()).toContain('Body of page-a')

    await toList()
    await selectWikiView(container, 'log')
    await flushUi()
    container.querySelector<HTMLButtonElement>('.md-master .kn-card-row')!.click()
    await flushUi()
    expect(shownPane()).toBe('detail')
    expect(detailText()).toContain('Body of page-b')
  })

  it('hides Wiki create/edit controls for non-admin workers and hides create hint on empty index', async () => {
    authSession.value = makeSignedInSession({
      accountId: 'u-worker',
      email: 'worker@example.com',
      displayName: 'Worker',
      role: 'worker',
      csrfToken: 'csrf-worker',
    })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'WikiPageDetailQuery' && gql.vars.slug === 'ops-runbook') {
        return gqlWikiPage('ops-runbook', {
          title: 'Ops Runbook',
          summary: 'Summary',
          author: 'sangsu',
          created: '2026-11-25T00:00:00Z',
          updated: '2026-11-26T00:00:00Z',
          tags: ['ops'],
          sha256: 'sha-1',
          bodyMarkdown: 'Read-only body',
        })
      }
      if ((gql?.op === 'WikiTabIndexQuery' || gql?.op === 'WikiTabLintQuery')) {
        return gqlWikiIndex([
          gqlWikiRow('ops-runbook', {
            title: 'Ops Runbook',
            summary: 'Summary',
            author: 'sangsu',
            tags: ['ops'],
            updated: '2026-11-26T00:00:00Z',
            sha256: 'sha-1',
          }),
        ])
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(3)

    expect(container.textContent).toContain('Ops Runbook')
    const writeButtons = [...container.querySelectorAll('button')].filter((b) =>
      b.textContent?.includes('+ 새 페이지') || b.textContent?.trim() === '편집',
    )
    expect(writeButtons).toHaveLength(0)

    // Empty index hides "+ 새 페이지" hint for workers
    render(null, { container })
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    globalThis.fetch = vi.fn(async () => gqlWikiIndex([])) as typeof fetch
    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(3)
    expect(container.textContent).toContain('등록된 Wiki 페이지가 없습니다.')
    expect(container.textContent).not.toContain('+ 새 페이지')
  })

  it('surfaces explicit decode errors for malformed non-array Wiki payloads instead of showing empty states', async () => {
    let indexAttempts = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'WikiTabIndexQuery') {
        indexAttempts += 1
        return jsonResponse({
          data: {
            wikiIndex: {
              pagesTotal: 0, pagesReadable: 0, pagesUnreadable: 0,
              pages: indexAttempts === 1 ? 'oops' : [],
              lint: gqlWikiIndexLint(),
            },
          },
        })
      }
      if (gql?.op === 'WikiTabLintQuery') {
        return jsonResponse({
          data: {
            wikiIndex: {
              pagesTotal: 0, pagesReadable: 0, pagesUnreadable: 0,
              pages: [],
              lint: gqlWikiIndexLint({ findings: { bad: true } }),
            },
          },
        })
      }
      if (gql?.op === 'WikiLogPanelQuery') {
        return jsonResponse({
          data: {
            wikiLog: { totalLines: 0, unknownAction: 0, unreadableLine: 0, limit: 100, entries: 'not-an-array' },
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      const indexAlert = container.querySelector('[role="alert"]')
      expect(indexAlert?.textContent).toContain('pages')
    })
    expect(container.textContent).not.toContain('등록된 Wiki 페이지가 없습니다.')

    rereadButton().click()
    await flushUi()
    await selectWikiView(container, 'lint')
    observer.rereadMountedViews()
    await vi.waitFor(() => {
      expect(container.textContent).toContain('Lint 보고서 조회 불가')
      expect(container.textContent).toContain('findings')
    })
    expect(container.textContent).not.toContain('Lint 경고가 없습니다')

    await selectWikiView(container, 'log')
    await vi.waitFor(() => {
      expect(container.textContent).toContain('Wiki 로그 조회 불가')
      expect(container.textContent).toContain('entries')
    })
    expect(container.textContent).not.toContain('기록된 Wiki 로그가 없습니다.')
  })

  it('rejects non-object Wiki search items', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'WikiSearchQuery') {
        return jsonResponse({
          data: {
            wikiSearch: { query: 'ops', limit: 30, results: ['oops'] },
          },
        })
      }
      if (gql?.op === 'WikiPageDetailQuery' && gql.vars.slug === 'ops-runbook') {
        return gqlWikiPage('ops-runbook', {
          title: 'Ops Runbook',
          summary: 'Summary',
          author: 'sangsu',
          created: '2026-11-25T00:00:00Z',
          updated: '2026-11-26T00:00:00Z',
          tags: ['ops'],
          sha256: 'sha-1',
          bodyMarkdown: 'Good body',
        })
      }
      if ((gql?.op === 'WikiTabIndexQuery' || gql?.op === 'WikiTabLintQuery')) {
        return gqlWikiIndex([
          gqlWikiRow('ops-runbook', {
            title: 'Ops Runbook',
            summary: 'Summary',
            tags: ['ops'],
            updated: '2026-11-26T00:00:00Z',
            sha256: 'sha-1',
          }),
        ])
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.textContent).toContain('Good body')
    })

    const searchInput = container.querySelector<HTMLInputElement>('input[type="search"]')!
    searchInput.value = 'ops'
    searchInput.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi(5)
    const searchForm = searchInput.closest('form')!
    searchForm.querySelector<HTMLButtonElement>('button[type="submit"]')!.click()
    await vi.waitFor(() => {
      expect(container.textContent).toContain('Wiki 검색 실패')
    })
  })

  it('surfaces a null Wiki index page as a decode error', async () => {
    // Wiki index pages: [null] must surface explicit decode alert instead of crashing or coercing to empty
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (parseGraphqlRequest(input, init)?.op === 'WikiTabIndexQuery') {
        return jsonResponse({
          data: {
            wikiIndex: {
              pagesTotal: 1,
              pagesReadable: 1,
              pagesUnreadable: 0,
              pages: [null],
              lint: gqlWikiIndexLint(),
            },
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch
    render(null, { container })
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      const alert = container.querySelector('[role="alert"]')
      expect(alert?.textContent).toContain('pages[0]')
    })
  })

  it('lets an Admin and a Worker read Artifacts and Memory, and a Player neither', async () => {
    const seenUrls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      seenUrls.push(url)
      if (isWorldMemoryGraphql(input)) {
        return jsonResponse({ error: { code: 'not_found', message: 'not found' } }, 404)
      }
      if (url.startsWith('/api/v1/memory/diff')) {
        return jsonResponse({
          schema_version: 2,
          instance_id: 'i1',
          generated_at_unix: 1,
          data: { scope: 'world', window: '24h', buckets: [], summary: { promoted: 0, retracted: 0, net_total: 0 } },
        })
      }
      if (isPublishedArtifactsListGqlUrl(url)) {
        return jsonResponse(makePublishedArtifactsListingGqlEnvelope({ artifacts: [], diagnostics: [] }))
      }
      return jsonResponse({ error: 'unexpected' }, 404)
    }) as typeof fetch

    // 1. Admin: Artifacts reads GraphQL PublishedArtifactsListQuery; Memory reads GraphQL WorldMemory without legacy fallback
    authSession.value = makeSignedInSession({ role: 'admin' })
    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="artifacts" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(8)
    expect(seenUrls.some((u) => isPublishedArtifactsListGqlUrl(u))).toBe(true)

    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="memory" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(8)
    expect(seenUrls.some((u) => isWorldMemoryGraphql(u))).toBe(true)

    // 2. Worker: reads Artifacts
    authSession.value = makeSignedInSession({ role: 'worker' })
    seenUrls.length = 0
    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="artifacts" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(10)
    expect(seenUrls.some((u) => isPublishedArtifactsListGqlUrl(u))).toBe(true)

    // 3. Player: denied Artifacts, Memory, and Wiki (0 fetches)
    seenUrls.length = 0
    render(null, { container })
    resourceCache.clearAll()
    authSession.value = makePlayerSession()
    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="artifacts" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(10)
    expect(container.querySelector('[data-testid="artifacts-admin-locked"]')).not.toBeNull()
    expect(seenUrls).toEqual([])

    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="memory" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(10)
    expect(seenUrls).toEqual([])

    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" entityId="index" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(10)
    expect(seenUrls).toEqual([])
  })

  it('marks the search of the Wiki and of Artifacts for the search shortcut', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (graphqlOperation(url, init) === 'WikiTabIndexQuery') {
        return jsonResponse({
          data: {
            wikiIndex: {
              pagesTotal: 0,
              pagesReadable: 0,
              pagesUnreadable: 0,
              pages: [],
              tags: [],
              lint: gqlWikiIndexLint(),
            },
          },
        })
      }
      if (isPublishedArtifactsListGqlUrl(url)) {
        return jsonResponse(makePublishedArtifactsListingGqlEnvelope({ artifacts: [], diagnostics: [] }))
      }
      return jsonResponse({})
    }) as typeof fetch

    // WikiTab tags WikiSearchResults search input.
    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelector('input[type="search"][data-shortcut-search="true"]')).not.toBeNull()
    })

    // ArtifactsTab marks its search input with data-shortcut-search="true".
    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="artifacts" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelector('input[type="search"][data-shortcut-search="true"]')).not.toBeNull()
    })
  })
})

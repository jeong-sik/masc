// @vitest-environment jsdom
// jsdom: DOMPurify fails its smoke test under happy-dom and the renderer then
// escapes the whole body, so no link would reach the DOM.

import { graphqlOperation } from '../../test-support/graphql-request'
import { html } from '../../lib/html'
import { viewportWidth } from '../../shell/shell-state'
import { render, act, fireEvent, within } from '@testing-library/react'
import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resetObserverStateForTests } from '../../core/observer'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { isWorldMemoryGraphql, worldMemoryGraphqlBody } from '../../test-support/world-memory-graphql'
import { normalizeWikiGraphqlFixture } from '../../test-support/wiki-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { KnowledgeWorkspace, preloadKnowledgeSubroute } from './index'
import * as wikiRead from './wiki-read'

function jsonResponse(body: unknown): Response {
  return new Response(JSON.stringify(normalizeWikiGraphqlFixture(body)), { status: 200, headers: { 'content-type': 'application/json' } })
}

// React runs the effects of an update made inside act() when that act() scope ends,
// so each round lets fetches settle and then flushes the effects they caused.
async function settle(rounds = 8): Promise<void> {
  for (let i = 0; i < rounds; i++) {
    await act(async () => {
      await new Promise((resolve) => setTimeout(resolve, 0))
    })
  }
}

const emptyIndexLint = {
  totalFindings: 0,
  logHoleSuppressed: false,
  orphans: [],
  counts: [],
  duplicateTitleCandidates: [],
  findings: [],
}

describe('WikiTab body links', () => {
  let container: HTMLDivElement
  const origFetch = globalThis.fetch

  // KnowledgeWorkspace loads WikiTab via a lazy chunk inside <Suspense fallback={null}>;
  // preload before running tests so settle() does not race Vite's cold dynamic-import transform.
  beforeAll(async () => {
    await preloadKnowledgeSubroute('wiki')
  })

  beforeEach(() => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin' })
    bumpSessionEpoch()
    resetObserverStateForTests()
    resetRelayEnvironmentForTest()
    resourceCache.clearAll()
    vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockReturnValue(480)
    vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockReturnValue(600)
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
    resetAuthStateForTests()
    resetObserverStateForTests()
  })

  const indexPage = (slug: string, title: string, summary: string, updated = '2026-11-24T05:00:00Z') => ({
    id: btoa(`WikiPage:${slug}`),
    slug, file: `${slug}.md`, title, summary, source: 'OBSERVATION',
    author: 'librarian', created: '2026-11-20T00:00:00Z', updated,
    revision: 1, tags: [], backlinkCount: 0, outgoingLinkCount: 0, sourcesCount: 0, hearsayCount: 0, sha256: `sha-${slug}`,
  })
  const pageData = (slug: string, body: string, outgoingLinks: unknown[], lintFindings: unknown[] = []) => ({
    id: btoa(`WikiPage:${slug}`),
    slug,
    file: `${slug}.md`,
    title: slug,
    summary: `Summary of ${slug}`,
    source: 'OBSERVATION',
    author: 'librarian',
    created: '2026-11-20T00:00:00Z',
    updated: '2026-11-24T05:00:00Z',
    revision: 1,
    tags: [],
    sha256: `sha-${slug}`,
    detail: {
      bodyMarkdown: body,
      outgoingLinks,
      embeds: [],
      backlinks: [],
      lintFindings,
    },
  })
  const link = (text: string, kind: string, target: string, raw: string, exists: boolean | null, shape: string | null = null) =>
    ({ text, kind, target, raw, line: 1, exists, shape })

  function parseGraphqlReq(url: string, init?: RequestInit): { op: string; variables: Record<string, unknown> } | null {
    if (!url.startsWith('/graphql')) return null
    const parsed = new URL(url, 'http://localhost')
    if (typeof init?.body === 'string') {
      const body = JSON.parse(init.body) as { operationName?: string; variables?: Record<string, unknown> }
      return { op: body.operationName ?? '', variables: body.variables ?? {} }
    }
    const rawVars = parsed.searchParams.get('variables')
    return {
      op: parsed.searchParams.get('operationName') ?? '',
      variables: rawVars ? (JSON.parse(rawVars) as Record<string, unknown>) : {},
    }
  }

  // Page A links to page B, to a missing page and to a site; page B has no links.
  const pageABody = 'See [B](page-b.md), [gone](page-gone.md) and [site](https://example.com).'
  async function openWikiWithPageA(pageALinks: unknown[], body = pageABody, pageALint: unknown[] = []): Promise<void> {
    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const gql = parseGraphqlReq(url, init)
      if ((gql?.op === 'WikiTabIndexQuery' || gql?.op === 'WikiTabLintQuery')) {
        return Promise.resolve(jsonResponse({
          data: {
            wikiIndex: {
              pagesTotal: 2, pagesReadable: 2, pagesUnreadable: 0,
              pages: [indexPage('page-a', 'Page A', ''), indexPage('page-b', 'Page B', 'The second page')],
              lint: emptyIndexLint,
            },
          },
        }))
      }
      if (gql?.op === 'WikiPageDetailQuery' && gql.variables.slug === 'page-a') {
        return Promise.resolve(jsonResponse({ data: { wikiPage: pageData('page-a', body, pageALinks, pageALint) } }))
      }
      if (gql?.op === 'WikiPageDetailQuery' && gql.variables.slug === 'page-b') {
        return Promise.resolve(jsonResponse({ data: { wikiPage: pageData('page-b', 'Body of page B', []) } }))
      }
      return Promise.resolve(jsonResponse({}))
    }) as typeof fetch

    act(() => {
      render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    })
    await settle()
  }
  const pageALinks = [
    link('B', 'PAGE', 'page-b', 'page-b.md', true),
    link('gone', 'PAGE', 'page-gone', 'page-gone.md', false),
    link('site', 'EXTERNAL', 'https://example.com', 'https://example.com', null),
  ]
  const byText = (text: string) =>
    [...container.querySelectorAll<HTMLAnchorElement>('.kn-md-panel a')].find((a) => a.textContent === text)

  it('Wiki body links to existing pages open the page in the tab, with the target summary as title', async () => {
    // The tab opens on its bare route, which names no page.
    window.history.replaceState(null, '', '#/knowledge/wiki')
    await openWikiWithPageA(pageALinks)

    expect(byText('B')?.getAttribute('href')).toBe('#/knowledge/wiki/page-b')
    expect(byText('B')?.hasAttribute('target')).toBe(false)
    expect(byText('B')?.getAttribute('title')).toBe('The second page')
    expect(byText('gone')?.getAttribute('href')).toBe('page-gone.md')
    expect(byText('site')?.getAttribute('target')).toBe('_blank')

    // A modified click is left to the browser (new tab); jsdom's own
    // navigation is stopped at the window so only the tab's handling shows.
    const stopBrowser = (event: Event) => event.preventDefault()
    window.addEventListener('click', stopBrowser)
    act(() => {
      byText('B')?.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, ctrlKey: true }))
    })
    window.removeEventListener('click', stopBrowser)
    await settle()
    expect(container.textContent).not.toContain('Body of page B')
    expect(window.location.hash).toBe('#/knowledge/wiki')

    act(() => {
      byText('B')?.click()
    })
    await settle()
    expect(container.textContent).toContain('Body of page B')
    expect(window.location.hash).toBe('#/knowledge/wiki/page-b')

    // Back returns to an entry that names the page the link was followed from.
    const back = new Promise((resolve) => window.addEventListener('popstate', resolve, { once: true }))
    window.history.back()
    await back
    expect(window.location.hash).toBe('#/knowledge/wiki/page-a')
  })

  it('retains the cached Wiki page when its tab is reopened and releases it on close', async () => {
    const answers = vi.spyOn(wikiRead, 'WikiAnswer')
    const current = () => {
      const ref = answers.mock.calls.map(([props]) => props.read.queryRef)
        .filter(ref => ref?.name === 'WikiPageDetailQuery').at(-1)
      if (!ref) throw new Error('The Wiki did not draw a page')
      return ref
    }
    await openWikiWithPageA(pageALinks)
    const first = current()
    expect(first.variables.slug).toBe('page-a')
    expect(first.isDisposed).toBe(false)

    const linkToB = byText('B')
    if (!linkToB) throw new Error('Page A has no link to page B')
    fireEvent.click(linkToB)
    await settle()
    const second = current()
    expect(container.textContent).toContain('Body of page B')
    expect(second.variables.slug).toBe('page-b')
    expect(second.isDisposed).toBe(false)
    expect(first.isDisposed).toBe(true)

    fireEvent.click(within(container).getByTestId('doc-tab-page-a'))
    await settle()
    const returned = current()
    expect(byText('B')).toBeDefined()
    expect(returned.variables.slug).toBe('page-a')
    expect(second.isDisposed).toBe(true)
    expect(returned.isDisposed).toBe(false)
    render(null, { container })
    expect(returned.isDisposed).toBe(true)
  })

  it('A page whose link kind the tab does not know is reported, not shown', async () => {
    await openWikiWithPageA([link('B', 'PAGE_OR_FILE', 'page-b', 'page-b.md', true)])

    expect(container.querySelector('.kn-md-panel')).toBeNull()
    expect(container.querySelector('.md-detail [role="alert"]')?.textContent).toContain('PAGE_OR_FILE')
  })

  it('A page names its lint findings by kind in Korean, and a kind the tab does not know by its wire name', async () => {
    await openWikiWithPageA(pageALinks, pageABody, [
      { kind: 'MISSING_SOURCES', subject: 'page-a', page: 'page-a', file: null, line: null, target: null, form: null, reason: null },
      { kind: 'BROKEN_MEDIA_EMBED', subject: 'page-a', page: 'page-a', file: null, line: 3, target: 'media:0001', form: null, reason: null },
      { kind: 'KIND_FROM_A_NEWER_SERVER', subject: 'page-a', page: 'page-a', file: null, line: null, target: null, form: null, reason: null },
    ])

    const notice = container.querySelector('.md-detail .kn-notice--warn')?.textContent?.replace(/\s+/g, ' ').trim()
    expect(notice).toContain('3건')
    expect(notice).toContain('kind_from_a_newer_server')
  })

  it('keeps unsupported-link diagnostics out of page warnings and summarizes their count', async () => {
    const artifactLinks = Array.from({ length: 72 }, (_, index) => ({
      kind: 'UNSUPPORTED_LINK',
      subject: 'page-a',
      page: 'page-a',
      file: null,
      line: index + 5,
      target: `/dashboard#/knowledge/artifacts/artifact-${String(index).padStart(32, '0')}`,
      form: 'anchor',
      reason: null,
    }))
    await openWikiWithPageA(pageALinks, pageABody, [
      { kind: 'MISSING_SOURCES', subject: 'page-a', page: 'page-a', file: null, line: null, target: null, form: null, reason: null },
      ...artifactLinks,
    ])

    const warning = container.querySelector('.md-detail .kn-notice--warn')?.textContent?.replace(/\s+/g, ' ').trim()
    const information = container.querySelector('.md-detail .kn-notice--info')?.textContent?.replace(/\s+/g, ' ').trim()
    expect(warning).toBe('이 페이지에 Lint 경고 1건이 있습니다: 출처 없음')
    expect(information).toBe('정보성 Lint 진단 72건은 전체 Lint에서 확인할 수 있습니다.')
  })

  it('keeps unconfirmed orphan candidates out of page warnings and summarizes them as information', async () => {
    await openWikiWithPageA(pageALinks, pageABody, [
      { kind: 'ORPHAN_UNCONFIRMED', subject: 'page-a', page: 'page-a', file: null, line: null, target: null, form: null, reason: null },
    ])

    const information = container.querySelector('.md-detail .kn-notice--info')?.textContent?.replace(/\s+/g, ' ').trim()
    expect(container.querySelector('.md-detail .kn-notice--warn')).toBeNull()
    expect(information).toBe('정보성 Lint 진단 1건은 전체 Lint에서 확인할 수 있습니다.')
  })

  it('counts repeated warning kinds once instead of repeating their labels', async () => {
    const repeated = (kind: string) => ({ kind, subject: 'page-a', page: 'page-a', file: null, line: null, target: null, form: null, reason: null })
    await openWikiWithPageA(pageALinks, pageABody, [repeated('MISSING_SOURCES'), repeated('BROKEN_LINK'), repeated('MISSING_SOURCES')])

    const warning = container.querySelector('.md-detail .kn-notice--warn')?.textContent?.replace(/\s+/g, ' ').trim()
    expect(warning).toBe('이 페이지에 Lint 경고 3건이 있습니다: 출처 없음 2건, 깨진 링크')
  })

  it('A phone opens one page at a time: no strip of open pages, and no content hash', async () => {
    await openWikiWithPageA([])
    const strip = () => container.querySelector('[role="tablist"][aria-label="열린 Wiki 문서 탭"]')
    // The line of facts above the page's title.
    const meta = () => container.querySelector('h2.kn-heading')?.previousElementSibling?.textContent ?? ''
    expect(strip()).not.toBeNull()
    expect(meta()).toContain('sha256:')

    const width = viewportWidth.value
    try {
      await act(async () => { viewportWidth.value = 428 })
      expect(container.querySelector('h2.kn-heading')?.textContent).toBe('page-a')
      expect(strip()).toBeNull()
      expect(meta()).toContain('rev 1')
      expect(meta()).not.toContain('sha256:')
    } finally {
      await act(async () => { viewportWidth.value = width })
    }
  })

  it('A phone keeps an unsaved edit with its page, and marks its row in the list', async () => {
    const width = viewportWidth.value
    try {
      await act(async () => { viewportWidth.value = 428 })
      await openWikiWithPageA([])
      const pane = () => container.querySelector('.md-split')?.getAttribute('data-pane')
      const row = (title: string) => [...container.querySelectorAll<HTMLButtonElement>('.kn-row-btn')]
        .find((b) => b.querySelector('.kn-row-title')?.textContent?.endsWith(title))!
      const back = () => container.querySelector<HTMLButtonElement>('.md-switch-btn')!
      const edit = () => [...container.querySelectorAll<HTMLButtonElement>('button')].find((b) => b.textContent?.trim() === '편집')!

      act(() => row('page-a').click()); await settle()
      act(() => edit().click()); await settle()
      fireEvent.input(container.querySelector<HTMLInputElement>('#wiki-title')!, { target: { value: 'Edited A' } }); await settle()
      act(() => back().click()); await settle()
      expect(pane()).toBe('master')
      expect(row('page-a').querySelector('[data-testid="row-dirty-page-a"]')?.textContent).toBe('저장되지 않은 변경')
      expect(row('Page B').querySelector('.kn-row-dirty')).toBeNull()

      act(() => row('Page B').click()); await settle()
      expect(container.textContent).toContain('Body of page B')
      act(() => back().click()); await settle()
      act(() => row('page-a').click()); await settle()
      expect(pane()).toBe('detail')
      expect(container.querySelector<HTMLInputElement>('#wiki-title')!.value).toBe('Edited A')
    } finally {
      await act(async () => { viewportWidth.value = width })
    }
  })

  it('A phone marks the + while a new page waits unsaved, and + brings the draft back', async () => {
    const width = viewportWidth.value
    try {
      await act(async () => { viewportWidth.value = 428 })
      await openWikiWithPageA([])
      const create = () => container.querySelector<HTMLButtonElement>('.kn-wiki-head button[data-opens-detail]')!
      const back = () => container.querySelector<HTMLButtonElement>('.md-switch-btn')!
      const slug = () => container.querySelector<HTMLInputElement>('#wiki-slug')
      expect(create().getAttribute('data-unsaved')).toBeNull()

      act(() => create().click()); await settle()
      fireEvent.input(slug()!, { target: { value: 'draft-x' } }); await settle()
      act(() => back().click()); await settle()
      expect(create().getAttribute('data-unsaved')).toBe('true')
      expect(create().getAttribute('aria-label')).toBe('새 페이지 · 저장되지 않은 초안')

      act(() => create().click()); await settle()
      expect(slug()!.value).toBe('draft-x')
      const cancel = [...container.querySelectorAll<HTMLButtonElement>('button')].find((b) => b.textContent?.trim() === '취소')!
      act(() => cancel.click()); await settle()
      expect(create().getAttribute('data-unsaved')).toBeNull()
      expect(create().getAttribute('aria-label')).toBe('새 페이지')
    } finally {
      await act(async () => { viewportWidth.value = width })
    }
  })

  it('A page lists its body headings in a table of contents that scrolls the body to each', async () => {
    const scrolled: Element[] = []
    // jsdom has no scrollIntoView.
    Element.prototype.scrollIntoView = function (this: Element) { scrolled.push(this) }
    try {
      await openWikiWithPageA([], '## Setup\n\nText.\n\n### Keys\n\nMore.\n\n## Use')
      const entries = [...container.querySelectorAll<HTMLButtonElement>('nav[aria-label="목차"] button')]
      expect(entries.map((entry) => entry.textContent?.trim())).toEqual(['Setup', 'Keys', 'Use'])

      scrolled.length = 0
      act(() => entries[1]!.click())
      expect(scrolled).toEqual([container.querySelector('.kn-md-panel h3')])
    } finally {
      Reflect.deleteProperty(Element.prototype, 'scrollIntoView')
    }
  })

  it('replaces typed /<query> slash trigger cleanly without leaving /table text in the body', async () => {
    await openWikiWithPageA([], 'Intro line')
    const editBtn = [...container.querySelectorAll<HTMLButtonElement>('button')]
      .find((b) => b.textContent?.trim() === '편집')
    expect(editBtn).toBeDefined()
    act(() => editBtn!.click())
    await settle()

    const textarea = container.querySelector<HTMLTextAreaElement>('textarea[aria-label="Markdown 본문 편집기"]')
    expect(textarea).not.toBeNull()
    act(() => {
      textarea!.value = 'Intro line\n/table'
      textarea!.setSelectionRange(textarea!.value.length, textarea!.value.length)
      textarea!.dispatchEvent(new Event('input', { bubbles: true }))
    })
    await settle()

    expect(container.querySelector('[data-testid="slash-command-menu"]')).not.toBeNull()
    act(() => {
      textarea!.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }))
    })
    await settle()

    expect(textarea!.value).toContain('| 항목 | 값 |')
    expect(textarea!.value).not.toContain('/table')
    expect(textarea!.value.startsWith('Intro line\n')).toBe(true)
  })

  it('preserves edited fields and original CAS expectedSha/expectedRev when switching Wiki tabs', async () => {
    let pageBRev = 1
    let pageBSha = 'sha-page-b-rev1'
    let pageBBody = 'Body of page B rev 1'
    let capturedPutBody: Record<string, unknown> | null = null

    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const gql = parseGraphqlReq(url, init)
      if ((gql?.op === 'WikiTabIndexQuery' || gql?.op === 'WikiTabLintQuery')) {
        return Promise.resolve(jsonResponse({
          data: {
            wikiIndex: {
              pagesTotal: 3, pagesReadable: 3, pagesUnreadable: 0,
              pages: [
                indexPage('page-a', 'Page A', '', '2026-11-24T05:02:00Z'),
                indexPage('page-b', 'Page B', 'The second page', '2026-11-24T05:01:00Z'),
                indexPage('constructor', 'Constructor Guide', 'Prototype key check', '2026-11-24T05:00:00Z'),
              ],
              lint: emptyIndexLint,
            },
          },
        }))
      }
      if (gql?.op === 'WikiPageDetailQuery' && gql.variables.slug === 'page-a') {
        return Promise.resolve(jsonResponse({ data: { wikiPage: pageData('page-a', 'Body of page A', []) } }))
      }
      if (gql?.op === 'WikiPageDetailQuery' && gql.variables.slug === 'constructor') {
        return Promise.resolve(jsonResponse({ data: { wikiPage: pageData('constructor', 'Body of constructor page', []) } }))
      }
      if (gql?.op === 'WikiTabSaveMutation') {
        capturedPutBody = gql.variables.input as Record<string, unknown>
        const latest = pageData('page-b', 'Server v2 body', [])
        latest.revision = pageBRev
        latest.sha256 = pageBSha
        return Promise.resolve(jsonResponse({
          data: {
            saveWikiPage: {
              __typename: 'SaveWikiPageConflict',
              message: 'revision mismatch',
              currentPage: latest,
            },
          },
        }))
      }
      if (gql?.op === 'WikiPageDetailQuery' && gql.variables.slug === 'page-b') {
        const page = pageData('page-b', pageBBody, [])
        page.sha256 = pageBSha
        page.revision = pageBRev
        return Promise.resolve(jsonResponse({ data: { wikiPage: page } }))
      }
      return Promise.resolve(jsonResponse({}))
    }) as typeof fetch

    act(() => {
      render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    })
    await settle()

    // Opening a slug named "constructor" must stay in read mode (Map lookup, never Object.prototype).
    const ctorRow = [...container.querySelectorAll<HTMLButtonElement>('.kn-row-btn')]
      .find((btn) => btn.textContent?.includes('Constructor Guide'))
    expect(ctorRow).toBeDefined()
    act(() => ctorRow!.click())
    await settle()
    expect(container.querySelector('.kn-md-panel')?.textContent).toContain('Body of constructor page')
    expect(container.querySelector('textarea[aria-label="Markdown 본문 편집기"]')).toBeNull()
    expect(container.querySelector('[data-testid="doc-tab-dirty-constructor"]')).toBeNull()

    // Open page B from the sidebar so both page-a and page-b tabs exist.
    const pageBRow = [...container.querySelectorAll<HTMLButtonElement>('.kn-row-btn')]
      .find((btn) => btn.textContent?.includes('Page B'))
    expect(pageBRow).toBeDefined()
    act(() => pageBRow!.click())
    await settle()

    expect(container.querySelector('[data-testid="doc-tab-page-a"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="doc-tab-page-b"]')).not.toBeNull()

    // Enter edit mode on page B and modify every editable field.
    const editBtn = [...container.querySelectorAll<HTMLButtonElement>('button')]
      .find((b) => b.textContent?.trim() === '편집')
    expect(editBtn).toBeDefined()
    act(() => editBtn!.click())
    await settle()

    const setInput = (el: HTMLInputElement | HTMLTextAreaElement, value: string) => {
      el.value = value
      el.dispatchEvent(new Event('input', { bubbles: true }))
    }
    act(() => {
      setInput(container.querySelector<HTMLInputElement>('#wiki-title')!, 'Edited Title B')
      setInput(container.querySelector<HTMLInputElement>('input[aria-label="페이지 요약"]')!, 'Edited Summary B')
      const sourceSelect = container.querySelector<HTMLSelectElement>('#wiki-source')!
      sourceSelect.value = 'research'
      sourceSelect.dispatchEvent(new Event('change', { bubbles: true }))
      setInput(container.querySelector<HTMLInputElement>('input[aria-label="태그"]')!, 'ops, cas')
      setInput(container.querySelector<HTMLInputElement>('input[aria-label="변경 메모"]')!, 'switch tab note')
      setInput(container.querySelector<HTMLTextAreaElement>('textarea[aria-label="Markdown 본문 편집기"]')!, 'Edited body of page B')
    })
    await settle()

    expect(container.querySelector('[data-testid="doc-tab-dirty-page-b"]')).not.toBeNull()

    // Simulate another author advancing page B on the server while user inspects tab A.
    pageBRev = 2
    pageBSha = 'sha-page-b-rev2'
    pageBBody = 'Server v2 body'

    // Switch to tab A via DocumentTabs onSelect.
    act(() => container.querySelector<HTMLButtonElement>('[data-testid="doc-tab-page-a"]')!.click())
    await settle()

    expect(container.querySelector('.kn-md-panel')?.textContent).toContain('Body of page A')
    expect(container.querySelector('[data-testid="doc-tab-dirty-page-b"]')).not.toBeNull()

    // Return to tab B via DocumentTabs onSelect — editor restores all fields & original CAS lock.
    act(() => container.querySelector<HTMLButtonElement>('[data-testid="doc-tab-page-b"]')!.click())
    await settle()

    expect(container.querySelector<HTMLInputElement>('#wiki-title')?.value).toBe('Edited Title B')
    expect(container.querySelector<HTMLInputElement>('input[aria-label="페이지 요약"]')?.value).toBe('Edited Summary B')
    expect(container.querySelector<HTMLSelectElement>('#wiki-source')?.value).toBe('research')
    expect(container.querySelector<HTMLInputElement>('input[aria-label="태그"]')?.value).toBe('ops, cas')
    expect(container.querySelector<HTMLInputElement>('input[aria-label="변경 메모"]')?.value).toBe('switch tab note')
    expect(container.querySelector<HTMLTextAreaElement>('textarea[aria-label="Markdown 본문 편집기"]')?.value)
      .toBe('Edited body of page B')
    expect(container.textContent).toContain('rev 1 · sha256 sha-page-b-r')

    // Saving uses original rev 1 / sha-page-b-rev1 so the intervening rev 2 surfaces as 409 conflict_cas.
    const saveBtn = [...container.querySelectorAll<HTMLButtonElement>('button')]
      .find((b) => b.textContent?.trim() === '저장')
    expect(saveBtn).toBeDefined()
    act(() => saveBtn!.click())
    await settle()

    expect(capturedPutBody).toMatchObject({
      title: 'Edited Title B',
      summary: 'Edited Summary B',
      source: 'RESEARCH',
      tags: ['ops', 'cas'],
      body: 'Edited body of page B',
      note: 'switch tab note',
      expectedSha256: 'sha-page-b-rev1',
      expectedRevision: 1,
    })
    expect(container.querySelector('.kn-conflict-box')).not.toBeNull()
  })

  it('keeps unsaved Wiki drafts while another screen is open, and settles a save that ends there', async () => {
    let answerSave: (response: Response) => void = () => undefined
    await openWikiWithPageA([], 'Body of page A')
    const readPages = globalThis.fetch
    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      if (parseGraphqlReq(String(input), init)?.op === 'WikiTabSaveMutation') {
        return new Promise<Response>((resolve) => { answerSave = resolve })
      }
      return readPages(input, init)
    }) as typeof fetch
    const button = (text: string) => [...container.querySelectorAll<HTMLButtonElement>('button')]
      .find((b) => b.textContent?.includes(text))!
    const body = () => container.querySelector<HTMLTextAreaElement>('textarea[aria-label="Markdown 본문 편집기"]')
    const type = (el: HTMLInputElement | HTMLTextAreaElement, value: string) => act(() => {
      el.value = value
      el.dispatchEvent(new Event('input', { bubbles: true }))
    })
    const asksBeforeLeaving = () => {
      const event = new Event('beforeunload', { cancelable: true })
      window.dispatchEvent(event)
      return event.defaultPrevented
    }
    const leave = () => act(() => { render(null, { container }) })
    // As the menu does: the address names no page.
    const comeBack = async () => {
      act(() => {
        render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      })
      await settle()
    }

    // Page B is the second in the list, so finding it open again is not the list's default.
    act(() => [...container.querySelectorAll<HTMLButtonElement>('.kn-row-btn')]
      .find((row) => row.textContent?.includes('Page B'))!.click())
    await settle()
    act(() => button('편집').click())
    await settle()
    expect(asksBeforeLeaving()).toBe(false)
    type(body()!, 'Unsaved body of page B')
    await settle()
    expect(asksBeforeLeaving()).toBe(true)

    leave()
    expect(asksBeforeLeaving()).toBe(true)
    await comeBack()
    expect(body()?.value).toBe('Unsaved body of page B')

    act(() => button('저장').click())
    await settle()
    leave()
    const saved = pageData('page-b', 'Unsaved body of page B', [])
    saved.revision = 2
    saved.sha256 = 'sha-page-b-2'
    answerSave(jsonResponse({
      data: {
        saveWikiPage: {
          __typename: 'SaveWikiPageSuccess', action: 'UPDATED', slug: 'page-b', revision: 2,
          sha256: saved.sha256, warnings: [], missingMediaRefs: [], savedPage: saved,
        },
      },
    }))
    await settle()
    expect(asksBeforeLeaving()).toBe(false)
    await comeBack()
    expect(body()).toBeNull()

    act(() => button('+ 새 페이지').click())
    await settle()
    type(container.querySelector<HTMLInputElement>('#wiki-slug')!, 'new-guide')
    await settle()
    leave()
    expect(asksBeforeLeaving()).toBe(true)
    await comeBack()
    expect(container.querySelector<HTMLInputElement>('#wiki-slug')?.value).toBe('new-guide')
  })

  it('preserves a new Wiki page draft when switching to an existing tab and guards closing it', async () => {
    await openWikiWithPageA([], 'Body of page A')

    const newPageBtn = [...container.querySelectorAll<HTMLButtonElement>('button')]
      .find((b) => b.textContent?.includes('+ 새 페이지'))
    expect(newPageBtn).toBeDefined()
    act(() => newPageBtn!.click())
    await settle()

    expect(container.querySelector('[data-testid="doc-tab-__new__"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="doc-tab-dirty-__new__"]')).not.toBeNull()

    const setInput = (el: HTMLInputElement | HTMLTextAreaElement, value: string) => {
      el.value = value
      el.dispatchEvent(new Event('input', { bubbles: true }))
    }
    act(() => {
      setInput(container.querySelector<HTMLInputElement>('#wiki-slug')!, 'new-guide')
      setInput(container.querySelector<HTMLInputElement>('#wiki-title')!, 'New Guide')
      setInput(container.querySelector<HTMLInputElement>('input[aria-label="페이지 요약"]')!, 'Draft summary')
      const sourceSelect = container.querySelector<HTMLSelectElement>('#wiki-source')!
      sourceSelect.value = 'experiment'
      sourceSelect.dispatchEvent(new Event('change', { bubbles: true }))
      setInput(container.querySelector<HTMLInputElement>('input[aria-label="태그"]')!, 'draft')
      setInput(container.querySelector<HTMLInputElement>('input[aria-label="변경 메모"]')!, 'initial draft')
      setInput(container.querySelector<HTMLTextAreaElement>('textarea[aria-label="Markdown 본문 편집기"]')!, 'Unsaved new page body')
    })
    await settle()

    // Switch to existing tab A via DocumentTabs.
    act(() => container.querySelector<HTMLButtonElement>('[data-testid="doc-tab-page-a"]')!.click())
    await settle()

    expect(container.querySelector('.kn-md-panel')?.textContent).toContain('Body of page A')
    expect(container.querySelector('[data-testid="doc-tab-__new__"]')?.textContent).toContain('New Guide')
    expect(container.querySelector('[data-testid="doc-tab-dirty-__new__"]')).not.toBeNull()

    // Return via the new-page tab — every field is preserved.
    act(() => container.querySelector<HTMLButtonElement>('[data-testid="doc-tab-__new__"]')!.click())
    await settle()

    expect(container.querySelector<HTMLInputElement>('#wiki-slug')?.value).toBe('new-guide')
    expect(container.querySelector<HTMLInputElement>('#wiki-title')?.value).toBe('New Guide')
    expect(container.querySelector<HTMLInputElement>('input[aria-label="페이지 요약"]')?.value).toBe('Draft summary')
    expect(container.querySelector<HTMLSelectElement>('#wiki-source')?.value).toBe('experiment')
    expect(container.querySelector<HTMLInputElement>('input[aria-label="태그"]')?.value).toBe('draft')
    expect(container.querySelector<HTMLInputElement>('input[aria-label="변경 메모"]')?.value).toBe('initial draft')
    expect(container.querySelector<HTMLTextAreaElement>('textarea[aria-label="Markdown 본문 편집기"]')?.value)
      .toBe('Unsaved new page body')

    // Switch to tab A again and click "+ 새 페이지" — resumes existing draft without clearing it.
    act(() => container.querySelector<HTMLButtonElement>('[data-testid="doc-tab-page-a"]')!.click())
    await settle()
    act(() => newPageBtn!.click())
    await settle()
    expect(container.querySelector<HTMLInputElement>('#wiki-slug')?.value).toBe('new-guide')
    expect(container.querySelector<HTMLTextAreaElement>('textarea[aria-label="Markdown 본문 편집기"]')?.value)
      .toBe('Unsaved new page body')

    // Closing the new-page tab prompts confirmation; canceling keeps draft, confirming discards it.
    act(() => container.querySelector<HTMLButtonElement>('[data-testid="doc-tab-close-__new__"]')!.click())
    await settle()
    expect(container.querySelector('[data-testid="doc-tab-close-confirm"]')).not.toBeNull()
    act(() => container.querySelector<HTMLButtonElement>('[data-testid="doc-tab-close-cancel"]')!.click())
    await settle()
    expect(container.querySelector<HTMLInputElement>('#wiki-slug')?.value).toBe('new-guide')

    act(() => container.querySelector<HTMLButtonElement>('[data-testid="doc-tab-close-__new__"]')!.click())
    await settle()
    act(() => container.querySelector<HTMLButtonElement>('[data-testid="doc-tab-close-confirm-btn"]')!.click())
    await settle()
    expect(container.querySelector('[data-testid="doc-tab-__new__"]')).toBeNull()

    // Opening "+ 새 페이지" after confirming close starts a fresh empty draft.
    act(() => newPageBtn!.click())
    await settle()
    expect(container.querySelector<HTMLInputElement>('#wiki-slug')?.value).toBe('')
    expect(container.querySelector<HTMLTextAreaElement>('textarea[aria-label="Markdown 본문 편집기"]')?.value).toBe('')
  })

  it('enables attachment upload controls alongside CAS Markdown editing & WikiEmbedPicker for Admin', async () => {
    authSession.value = makeSignedInSession({ accountId: 'acc-admin', email: 'admin@example.com', displayName: 'Admin', role: 'admin', csrfToken: 'csrf-ma-admin' })

    const writes: unknown[] = []
    // The index, linked page and detail share this node in Relay. All
    // three reads must see the same version, regardless of arrival order.
    let page = {
      ...pageData('page-a', 'Initial body', []),
      ...indexPage('page-a', 'Page A', 'Attachment notes'),
    }
    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const gql = parseGraphqlReq(url, init)
      if ((gql?.op === 'WikiTabIndexQuery' || gql?.op === 'WikiTabLintQuery')) {
        return Promise.resolve(jsonResponse({
          data: {
            wikiIndex: {
              pagesTotal: 1, pagesReadable: 1, pagesUnreadable: 0,
              pages: [page],
              lint: emptyIndexLint,
            },
          },
        }))
      }
      if (gql?.op === 'WikiTabLinkedPageQuery' && gql.variables.slug === 'page-a') {
        return Promise.resolve(jsonResponse({ data: { wikiPages: [{ id: page.id }] } }))
      }
      if (gql?.op === 'WikiPageDetailQuery' && gql.variables.slug === 'page-a') {
        return Promise.resolve(jsonResponse({ data: { wikiPage: page } }))
      }
      if (gql?.op === 'WikiTabSaveMutation') {
        writes.push(gql.variables.input)
        page = {
          ...page, revision: 2, sha256: 'sha-page-a-2',
          detail: { ...page.detail, bodyMarkdown: 'Updated in Admin' },
        }
        return Promise.resolve(jsonResponse({
          data: {
            saveWikiPage: {
              __typename: 'SaveWikiPageSuccess',
              action: 'UPDATED',
              slug: page.slug,
              revision: page.revision,
              sha256: page.sha256,
              warnings: [],
              missingMediaRefs: [],
              savedPage: page,
            },
          },
        }))
      }
      return Promise.resolve(jsonResponse({ schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1732430000, data: {} }))
    }) as typeof fetch

    act(() => {
      render(
        html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" entityId="page-a" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
        { container },
      )
    })
    await settle()

    const editBtn = [...container.querySelectorAll<HTMLButtonElement>('button')]
      .find((b) => b.textContent?.trim() === '편집')
    expect(editBtn).toBeDefined()
    act(() => editBtn!.click())
    await settle()

    // Attachment upload UI, WikiEmbedPicker & EditorFormatBar are all available for Admin
    expect(container.querySelector('[data-testid="wiki-editor-upload-btn"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="wiki-editor-file-input"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="wiki-embed-picker-trigger"]')).not.toBeNull()

    // CAS GraphQL mutation works for Admin
    const textarea = container.querySelector<HTMLTextAreaElement>('textarea[aria-label="Markdown 본문 편집기"]')!
    act(() => {
      textarea.value = 'Updated in Admin'
      textarea.dispatchEvent(new Event('input', { bubbles: true }))
    })
    await settle()
    const saveBtn = [...container.querySelectorAll<HTMLButtonElement>('button')]
      .find((b) => b.textContent?.trim() === '저장')
    expect(saveBtn).toBeDefined()
    act(() => saveBtn!.click())
    await settle()
    expect(writes).toMatchObject([{
      slug: 'page-a', title: 'Page A', summary: 'Attachment notes', body: 'Updated in Admin',
      expectedRevision: 1, expectedSha256: 'sha-page-a',
    }])
    expect(container.querySelector('.kn-md-panel')?.textContent).toContain('Updated in Admin')
  })

  it('uses Relay Connection variables for facets, sorting and filtering', async () => {
    let indexFetches = 0
    const allPages = [
      {
        ...indexPage('z-page', 'Zeta Guide', '', '2026-11-24T03:00:00Z'),
        source: 'RESEARCH',
        tags: ['ops', 'core'],
        backlinkCount: 5,
      },
      {
        ...indexPage('a-page', 'Alpha Note', '', '2026-11-24T01:00:00Z'),
        source: 'OBSERVATION',
        tags: ['core'],
        backlinkCount: 1,
      },
      {
        ...indexPage('m-page', 'Mid Spec', '', '2026-11-24T02:00:00Z'),
        source: 'OBSERVATION',
        tags: ['Ops'],
        backlinkCount: 9,
      },
    ]
    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const gql = parseGraphqlReq(url, init)
      if (gql?.op === 'WikiTabIndexQuery') {
        indexFetches += 1
        const wantedTag = typeof gql.variables.tag === 'string' ? gql.variables.tag.toLowerCase() : ''
        const wantedSource = typeof gql.variables.source === 'string' ? gql.variables.source : ''
        const rows = allPages
          .filter((page) => !wantedTag || (page.tags as string[]).some((tag) => tag.toLowerCase() === wantedTag))
          .filter((page) => !wantedSource || page.source === wantedSource)
        if (gql.variables.sort === 'TITLE') rows.sort((a, b) => a.title.localeCompare(b.title))
        if (gql.variables.sort === 'RANK') rows.sort((a, b) => b.backlinkCount - a.backlinkCount)
        if (gql.variables.sort === 'UPDATED') rows.sort((a, b) => b.updated.localeCompare(a.updated))
        return Promise.resolve(jsonResponse({
          data: {
            wikiIndex: {
              pagesTotal: 3,
              pagesReadable: 3,
              pagesUnreadable: 0,
              pages: rows,
              lint: emptyIndexLint,
            },
          },
        }))
      }
      if (gql?.op === 'WikiPageDetailQuery' && typeof gql.variables.slug === 'string') {
        const summary = allPages.find((page) => page.slug === gql.variables.slug)
        return Promise.resolve(jsonResponse({
          data: {
            wikiPage: {
              ...pageData(gql.variables.slug, `Body ${gql.variables.slug}`, []),
              title: summary?.title ?? gql.variables.slug,
            },
          },
        }))
      }
      return Promise.resolve(jsonResponse({}))
    }) as typeof fetch

    act(() => {
      render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    })
    await settle()

    const visibleTitles = () =>
      [...container.querySelectorAll<HTMLButtonElement>('.kn-row-btn .kn-row-title')].map((el) => el.textContent?.trim())

    // Default sort is updated DESC
    expect(visibleTitles()).toEqual(['Zeta Guide', 'Mid Spec', 'Alpha Note'])
    expect(indexFetches).toBe(1)

    // Switch sort to title ASC (case-insensitive)
    const sortSelect = container.querySelector<HTMLSelectElement>('select[aria-label="페이지 정렬"]')!
    act(() => {
      sortSelect.value = 'title'
      sortSelect.dispatchEvent(new Event('change', { bubbles: true }))
    })
    await settle()
    expect(visibleTitles()).toEqual(['Alpha Note', 'Mid Spec', 'Zeta Guide'])

    // Switch sort to rank (backlink_count DESC)
    act(() => {
      sortSelect.value = 'rank'
      sortSelect.dispatchEvent(new Event('change', { bubbles: true }))
    })
    await settle()
    expect(visibleTitles()).toEqual(['Mid Spec', 'Zeta Guide', 'Alpha Note'])

    // Filter by tag (case-insensitive match on 'ops' matches both 'ops' and 'Ops')
    const tagSelect = container.querySelector<HTMLSelectElement>('[data-testid="wiki-tag-filter"]')!
    expect([...tagSelect.options].map((o) => o.value)).toContain('core')
    act(() => {
      tagSelect.value = 'ops'
      tagSelect.dispatchEvent(new Event('change', { bubbles: true }))
    })
    await settle()
    expect(visibleTitles()).toEqual(['Mid Spec', 'Zeta Guide'])

    // Filter by source narrows further
    const sourceSelect = container.querySelector<HTMLSelectElement>('select[aria-label="출처 필터"]')!
    act(() => {
      sourceSelect.value = 'research'
      sourceSelect.dispatchEvent(new Event('change', { bubbles: true }))
    })
    await settle()
    expect(visibleTitles()).toEqual(['Zeta Guide'])

    expect(indexFetches).toBe(5)
  })
})

describe('Knowledge unified RBAC (Wiki & Memory)', () => {
  let container: HTMLDivElement
  const origFetch = globalThis.fetch
  const requested: string[] = []

  beforeAll(async () => {
    await Promise.all([preloadKnowledgeSubroute('wiki'), preloadKnowledgeSubroute('memory')])
  })

  beforeEach(() => {
    resetAuthStateForTests()
    resetObserverStateForTests()
    resetRelayEnvironmentForTest()
    resourceCache.clearAll()
    vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockReturnValue(480)
    vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockReturnValue(600)
    container = document.createElement('div')
    document.body.appendChild(container)
    window.history.replaceState(null, '', '#/knowledge/wiki')
    requested.length = 0
    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      requested.push(url)
      if (url.startsWith('/graphql') && /Wiki(?:TabIndex|TabLint|EmbedIndex)Query/.test(url)) {
        return Promise.resolve(jsonResponse({
          data: {
            wikiIndex: {
              pagesTotal: 1,
              pagesReadable: 1,
              pagesUnreadable: 0,
              pages: [{
                slug: 'page-a',
                file: 'page-a.md',
                title: 'Page A',
                summary: 'Summary A',
                source: 'OBSERVATION',
                author: 'librarian',
                created: '2026-11-20T00:00:00Z',
                updated: '2026-11-26T00:00:00Z',
                revision: 2,
                tags: ['x'],
                backlinkCount: 1,
                outgoingLinkCount: 0,
                sourcesCount: 0,
                hearsayCount: 0,
                sha256: 'a'.repeat(64),
              }],
              lint: emptyIndexLint,
            },
          },
        }))
      }
      if (graphqlOperation(url, init) === 'WikiPageDetailQuery') {
        return Promise.resolve(jsonResponse({
          data: {
            wikiPage: {
              slug: 'page-a',
              file: 'page-a.md',
              title: 'Page A',
              summary: 'Summary A',
              source: 'OBSERVATION',
              author: 'librarian',
              created: '2026-11-20T00:00:00Z',
              updated: '2026-11-26T00:00:00Z',
              revision: 2,
              tags: ['x'],
              sha256: 'a'.repeat(64),
              bodyMarkdown: 'Body content for page A.',
              outgoingLinks: [],
              backlinks: [],
              lintFindings: [],
            },
          },
        }))
      }
      if (isWorldMemoryGraphql(input)) {
        return Promise.resolve(jsonResponse(worldMemoryGraphqlBody({
          schema_version: 1,
          instance_id: 'inst-1',
          generated_at_unix: 1732430000,
          data: {
            source_kind: 'world_memory_db',
            ledger_state: 'present',
            claims_count: 0,
            facts_count: 0,
            conflicts_count: 0,
            claims: [],
            active_conflicts: [],
            briefing: { status: 'missing', text: null, source_ids_count: 0 },
            writers_mode: 'running',
            writers: [],
          },
        })))
      }
      if (url.startsWith('/api/v1/memory/diff')) {
        return Promise.resolve(jsonResponse({
          schema_version: 1,
          instance_id: 'inst-1',
          generated_at_unix: 1732430000,
          data: {
            window: '24h',
            revisions: [],
            added: [],
            updated: [],
            retracted: [],
            counts: { added: 0, updated: 0, retracted: 0, incomplete_batches: 0, aborted_batches: 0 },
          },
        }))
      }
      return Promise.resolve(jsonResponse({}))
    }) as typeof fetch
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    globalThis.fetch = origFetch
    vi.restoreAllMocks()
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    resetAuthStateForTests()
    resetObserverStateForTests()
  })

  async function openKnowledge(subroute: string): Promise<void> {
    act(() => {
      render(html`<${RoutedScreen} screen=${KnowledgeWorkspace} subroute=${subroute} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    })
    await settle()
  }

  const buttonLabels = () =>
    [...container.querySelectorAll('button')].map((button) => (button.textContent ?? '').replace(/\s+/g, ' ').trim())
  const viewOptions = () =>
    [...container.querySelectorAll<HTMLOptionElement>('select[aria-label="Wiki 보기"] option')].map((o) => o.value)

  it('gives Worker read-only Wiki with full Lint/Log/filters and mounts Memory normally (no shared-source banner)', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    await openKnowledge('wiki')

    expect(container.querySelector('.kn-root > [role="note"]')).toBeNull()
    const labels = buttonLabels()
    expect(labels).not.toContain('+ 새 페이지')
    expect(labels).not.toContain('편집')
    expect(viewOptions()).toEqual(['pages', 'lint', 'log'])
    expect(container.querySelector('select[aria-label="출처 필터"]')).not.toBeNull()

    render(null, { container })
    await openKnowledge('memory')
    expect(requested.some((url) => isWorldMemoryGraphql(url))).toBe(true)
  })

  it('gives Admin full Wiki create and CAS edit controls', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    await openKnowledge('wiki')

    const labels = buttonLabels()
    expect(labels).toContain('+ 새 페이지')
    expect(labels).toContain('편집')
  })

  it('opens a shared Wiki page without showing editor or unsupported diagnostics', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', contentAccess: 'shared_read_only' })
    await openKnowledge('wiki')

    expect(container.textContent).toContain('Body content for page A.')
    expect(buttonLabels().some((label) => label.includes('새 페이지') || label === '편집')).toBe(false)
    expect(viewOptions()).toEqual(['pages'])
    expect(requested.some((url) => /\/api\/v1\/wiki\/(lint|log)(?:\?|$)/.test(url) || graphqlOperation(url) === 'WikiTabLintQuery' || graphqlOperation(url) === 'WikiLogPanelQuery')).toBe(false)
  })
})

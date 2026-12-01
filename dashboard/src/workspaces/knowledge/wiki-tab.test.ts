// @vitest-environment jsdom
// jsdom: DOMPurify fails its smoke test under happy-dom and the renderer then
// escapes the whole body, so no link would reach the DOM.

import { html } from 'htm/preact'
import { render } from 'preact'
import { act } from 'preact/test-utils'
import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetObserverStateForTests } from '../../core/observer'
import { resourceCache } from '../../core/resource-cache'
import { KnowledgeWorkspace, preloadKnowledgeSubroute } from './index'

function jsonResponse(body: unknown): Response {
  return new Response(JSON.stringify(body), { status: 200, headers: { 'content-type': 'application/json' } })
}

// Under jsdom, Preact runs after-paint effects only when an act() scope ends,
// so each round lets fetches settle and then flushes the effects they caused.
async function settle(rounds = 8): Promise<void> {
  for (let i = 0; i < rounds; i++) {
    await act(async () => {
      await new Promise((resolve) => setTimeout(resolve, 0))
    })
  }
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
    authSession.value = {
      kind: 'single_user_local',
      mode: 'single_user',
      tokenPresent: true,
      role: 'admin',
      canTokenAdmin: true,
      authMethods: { google: false, github: false, dev_token: false },
      workspaceId: 'default',
    }
    resetObserverStateForTests()
    resourceCache.clearAll()
    vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockReturnValue(480)
    vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockReturnValue(600)
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, container)
    container.remove()
    globalThis.fetch = origFetch
    vi.restoreAllMocks()
    resourceCache.clearAll()
    resetAuthStateForTests()
    resetObserverStateForTests()
  })

  const indexPage = (slug: string, title: string, summary: string) => ({
    slug, file: `${slug}.md`, title, summary, source: 'observation',
    author: 'librarian', created: '2026-11-20T00:00:00Z', updated: '2026-11-24T05:00:00Z',
    revision: 1, tags: [], backlink_count: 0, outgoing_link_count: 0, sources_count: 0, hearsay_count: 0, sha256: `sha-${slug}`,
  })
  const pageEnvelope = (slug: string, body: string, outgoing_links: unknown[], lint_findings: unknown[] = []) => ({
    schema_version: 1,
    instance_id: 'inst-1',
    generated_at_unix: 1732430000,
    data: {
      page: slug,
      slug,
      file: `${slug}.md`,
      frontmatter: {
        title: slug, summary: '', source: 'observation', author: 'librarian',
        created: '2026-11-20T00:00:00Z', updated: '2026-11-24T05:00:00Z', revision: 1, tags: [],
      },
      sha256: `sha-${slug}`,
      body_markdown: body,
      outgoing_links,
      backlinks: [],
      sources: { references: [], hearsay: [] },
      lint_findings,
    },
  })
  const link = (text: string, kind: string, target: string, raw: string, exists: boolean | null) =>
    ({ text, kind, target, raw, line: 1, exists })

  // Page A links to page B, to a missing page and to a site; page B has no links.
  const pageABody = 'See [B](page-b.md), [gone](page-gone.md) and [site](https://example.com).'
  async function openWikiWithPageA(pageALinks: unknown[], body = pageABody, pageALint: unknown[] = []): Promise<void> {
    globalThis.fetch = vi.fn((input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/wiki?')) {
        return Promise.resolve(jsonResponse({
          schema_version: 1,
          instance_id: 'inst-1',
          generated_at_unix: 1732430000,
          data: {
            pages_total: 2, pages_readable: 2, pages_unreadable: 0,
            pages: [indexPage('page-a', 'Page A', ''), indexPage('page-b', 'Page B', 'The second page')],
            unreadable_pages: [], tags: [], sources: { observation: 2 },
            lint: { total_findings: 0, counts: {}, log_hole_suppressed: false, orphans: [], duplicate_title_candidates: [], findings: [] },
          },
        }))
      }
      if (url === '/api/v1/wiki/page-a') {
        return Promise.resolve(jsonResponse(pageEnvelope('page-a', body, pageALinks, pageALint)))
      }
      if (url === '/api/v1/wiki/page-b') {
        return Promise.resolve(jsonResponse(pageEnvelope('page-b', 'Body of page B', [])))
      }
      return Promise.resolve(jsonResponse({}))
    }) as typeof fetch

    act(() => {
      render(html`<${KnowledgeWorkspace} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, container)
    })
    await settle()
  }
  const pageALinks = [
    link('B', 'page', 'page-b', 'page-b.md', true),
    link('gone', 'page', 'page-gone', 'page-gone.md', false),
    link('site', 'external', 'https://example.com', 'https://example.com', null),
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

  it('A page whose link kind the tab does not know is reported, not shown', async () => {
    await openWikiWithPageA([link('B', 'page_or_file', 'page-b', 'page-b.md', true)])

    expect(container.querySelector('.kn-md-panel')).toBeNull()
    expect(container.querySelector('.kn-notice--err[role="alert"]')).not.toBeNull()
  })

  it('A page names its lint findings by kind in Korean, and a kind the tab does not know by its wire name', async () => {
    await openWikiWithPageA(pageALinks, pageABody, [
      { kind: 'missing_sources', subject: 'page-a', page: 'page-a' },
      { kind: 'broken_media_embed', subject: 'page-a', page: 'page-a', line: 3, target: 'media:0001' },
      { kind: 'kind_from_a_newer_server', subject: 'page-a', page: 'page-a' },
    ])

    const notice = container.querySelector('.md-detail .kn-notice--warn')?.textContent?.replace(/\s+/g, ' ').trim()
    expect(notice).toBe('이 페이지에 Lint 경고 3건이 있습니다: 출처 없음, 없는 그림 임베드, kind_from_a_newer_server')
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
})

describe('Knowledge reading a shared source', () => {
  let container: HTMLDivElement
  const origFetch = globalThis.fetch
  const requested: string[] = []
  const pageABody = 'See [B](page-b.md) and [gone](page-gone.md).'
  // What the source answers for page-a: a body, or null for a page it no longer shares.
  let sourcePageABody: string | null = pageABody

  beforeAll(async () => {
    await preloadKnowledgeSubroute('wiki')
  })

  beforeEach(() => {
    resetAuthStateForTests()
    // An account admin: the editor stays closed because of the source, not the role.
    authSession.value = {
      kind: 'multi_account_signed_in',
      mode: 'multi_account',
      accountId: 'acct-admin',
      email: null,
      displayName: 'admin',
      role: 'admin',
      csrfToken: 'csrf',
      authMethods: { google: true, github: false, dev_token: false },
      workspaceId: 'default',
      readsSharedSource: true,
    }
    resetObserverStateForTests()
    resourceCache.clearAll()
    vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockReturnValue(480)
    vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockReturnValue(600)
    container = document.createElement('div')
    document.body.appendChild(container)
    window.history.replaceState(null, '', '#/knowledge/wiki')
    requested.length = 0
    sourcePageABody = pageABody
    globalThis.fetch = vi.fn((input: RequestInfo | URL) => {
      const url = String(input)
      requested.push(url)
      if (url.startsWith('/api/v1/wiki?')) {
        const tag = new URL(url, 'http://dashboard').searchParams.get('tag')
        // The columns the shared routes send, and no others (RFC 3.3).
        const rows = [
          { slug: 'page-a', title: 'Page A', summary: '', revision: 2, tags: ['x'] },
          { slug: 'page-b', title: 'Page B', summary: 'The second page', revision: 1, tags: [] as string[] },
        ]
        return Promise.resolve(jsonResponse(sharedEnvelope({
          pages: tag === null ? rows : rows.filter((row) => row.tags.includes(tag)),
          tags: [{ tag: 'x', count: 1 }],
        })))
      }
      if (url === '/api/v1/wiki/page-a') {
        if (sourcePageABody === null) {
          return Promise.resolve(new Response(JSON.stringify({ error: 'not_found' }), { status: 404 }))
        }
        return Promise.resolve(jsonResponse(sharedEnvelope({
          slug: 'page-a',
          sha256: 'a'.repeat(64),
          body_markdown: sourcePageABody,
          frontmatter: { title: 'Page A', revision: 2, tags: ['x'] },
          media_refs: [],
        })))
      }
      return Promise.resolve(jsonResponse({}))
    }) as typeof fetch
  })

  afterEach(() => {
    render(null, container)
    container.remove()
    globalThis.fetch = origFetch
    vi.restoreAllMocks()
    resourceCache.clearAll()
    resetAuthStateForTests()
    resetObserverStateForTests()
  })

  const sharedEnvelope = (data: unknown) =>
    ({ schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1732430000, data })

  async function openKnowledge(subroute: string): Promise<void> {
    act(() => {
      render(html`<${KnowledgeWorkspace} subroute=${subroute} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, container)
    })
    await settle()
  }

  const byText = (text: string) =>
    [...container.querySelectorAll<HTMLAnchorElement>('.kn-md-panel a')].find((a) => a.textContent === text)
  const buttonLabels = () =>
    [...container.querySelectorAll('button')].map((button) => (button.textContent ?? '').replace(/\s+/g, ' ').trim())

  it('shows only what the source sends, read only, and opens links to listed pages in the tab', async () => {
    await openKnowledge('wiki')

    expect(container.querySelector('.kn-root > [role="note"]')?.textContent?.trim())
      .toBe('다른 설치를 읽기 전용으로 보는 중입니다.')
    expect(container.querySelector('.kn-md-panel')).not.toBeNull()
    const labels = buttonLabels()
    for (const label of ['+ 새 페이지', 'CAS 편집', 'Log']) expect(labels).not.toContain(label)
    expect(labels.some((label) => label.startsWith('Lint'))).toBe(false)
    expect(container.querySelector('select[aria-label="출처 필터"]')).toBeNull()
    expect(container.querySelector('select[aria-label="페이지 정렬"]')).toBeNull()
    const rowText = [...container.querySelectorAll('.kn-row-btn')].map((row) => row.textContent).join(' ')
    expect(rowText).toContain('rev 2')
    expect(rowText).not.toContain('←')
    expect(container.textContent).not.toContain('수정:')
    expect(container.querySelector('[data-testid="wiki-links-disclosure"]')).toBeNull()

    expect(byText('B')?.getAttribute('href')).toBe('#/knowledge/wiki/page-b')
    expect(byText('B')?.getAttribute('title')).toBe('The second page')
    expect(byText('B')?.hasAttribute('target')).toBe(false)
    expect(byText('gone')?.getAttribute('href')).toBe('page-gone.md')
    expect(requested.filter((url) => /\/api\/v1\/wiki\/(lint|log)/.test(url))).toEqual([])
  })

  it('keeps a body link in the tab when a tag filter leaves its page out of the list', async () => {
    await openKnowledge('wiki')

    act(() => container.querySelector<HTMLElement>('[data-testid="wiki-tag-filter"]')!.click())
    await settle()
    act(() => document.querySelector<HTMLElement>('[data-testid="wiki-tag-x"]')!.click())
    await settle()

    expect(requested.some((url) => url.startsWith('/api/v1/wiki?') && url.includes('tag=x'))).toBe(true)
    const rowTitles = [...container.querySelectorAll('.kn-row-title')].map((title) => title.textContent)
    expect(rowTitles).toEqual(['Page A'])
    expect(byText('B')?.getAttribute('href')).toBe('#/knowledge/wiki/page-b')
  })

  it('reads the open page again on a manual refresh, and under a tag filter every page too', async () => {
    await openKnowledge('wiki')
    act(() => container.querySelector<HTMLElement>('[data-testid="wiki-tag-filter"]')!.click())
    await settle()
    act(() => document.querySelector<HTMLElement>('[data-testid="wiki-tag-x"]')!.click())
    await settle()
    requested.length = 0

    sourcePageABody = 'Changed at the source.'
    act(() => container.querySelector<HTMLButtonElement>('.refresh-btn')!.click())
    await settle()

    const lists = requested.filter((url) => url.startsWith('/api/v1/wiki?'))
    expect(lists.some((url) => url.includes('tag=x'))).toBe(true)
    expect(lists.some((url) => !url.includes('tag='))).toBe(true)
    expect(requested).toContain('/api/v1/wiki/page-a')
    expect(container.querySelector('.kn-md-panel')?.textContent).toContain('Changed at the source.')
  })

  it('keeps the open page and says why when a manual refresh cannot read it again', async () => {
    await openKnowledge('wiki')

    sourcePageABody = null
    act(() => container.querySelector<HTMLButtonElement>('.refresh-btn')!.click())
    await settle()

    expect(container.querySelector('.kn-md-panel')?.textContent).toContain('See')
    expect([...container.querySelectorAll('[role="alert"]')].some((alert) => alert.textContent?.includes('404'))).toBe(true)
  })

  it("does not mount Memory, which would show this server's own records", async () => {
    await openKnowledge('memory')

    expect(container.textContent).toContain('다른 설치를 읽는 동안에는 이 서버의 Memory 를 보여 주지 않습니다.')
    expect(requested.filter((url) => url.includes('memory'))).toEqual([])
  })
})

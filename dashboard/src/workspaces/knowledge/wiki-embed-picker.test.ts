import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { ReactNode } from 'react'
import { html } from '../../lib/html'
import { act, fireEvent, render } from '@testing-library/react'
import { RelayEnvironmentProvider } from 'react-relay'
import { axe } from 'jest-axe'
import { authSession, bumpSessionEpoch } from '../../core/auth'
import { getRelayEnvironment, resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import {
  isPublishedArtifactsListGqlUrl,
  makePublishedArtifactsListingGqlEnvelope,
} from '../../test-support/published-artifacts-graphql'
import {
  WikiEmbedPicker,
  formatArtifactEmbed,
  formatWikiEmbed,
  type WikiEmbedPage,
  type WikiEmbedPages,
} from './wiki-embed-picker'

const SAMPLE_PAGES: readonly WikiEmbedPage[] = [
  {
    slug: 'architecture-notes',
    title: 'Architecture Notes',
    revision: 3,
    tags: ['core', 'design'],
  },
  {
    slug: 'media-pipeline',
    title: 'Media Pipeline',
    revision: 1,
    tags: ['media'],
  },
]

const READY_PAGES: WikiEmbedPages = { kind: 'ready', pages: SAMPLE_PAGES }

const ARTIFACT_ID = 'artifact-0123456789abcdef0123456789abcdef'

const ARTIFACT_ROW = {
  id: ARTIFACT_ID,
  revision: 1,
  title: 'Latency Benchmark',
  summary: '',
  format: 'markdown',
  author: 'sangsu',
  created_at: '2026-11-26T00:00:00Z',
}

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

async function flushUi(ticks = 4): Promise<void> {
  for (let i = 0; i < ticks; i += 1) {
    await new Promise((r) => setTimeout(r, 0))
  }
}

function RelayEnvironmentWrapper({ children }: { readonly children: ReactNode }) {
  return html`<${RelayEnvironmentProvider} environment=${getRelayEnvironment()}>${children}<//>`
}

describe('WikiEmbedPicker', () => {
  let container: HTMLDivElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    authSession.value = makeSignedInSession({ role: 'admin' })
  })

  afterEach(() => {
    render(null, { container, wrapper: RelayEnvironmentWrapper })
    document.body.removeChild(container)
    resourceCache.clearAll()
    vi.restoreAllMocks()
  })

  it('formats canonical wiki and artifact embeds', () => {
    expect(formatWikiEmbed('architecture-notes')).toBe('![[wiki:architecture-notes]]')
    expect(formatArtifactEmbed(ARTIFACT_ID)).toBe(`![[artifact:${ARTIFACT_ID}]]`)
  })

  it('filters wiki pages and inserts ![[wiki:<slug>]] with one click', async () => {
    const onInsertEmbed = vi.fn()
    render(
      html`<${WikiEmbedPicker}
        wikiPages=${READY_PAGES}
        onLoadWikiPages=${vi.fn()}
        currentSlug="architecture-notes"
        onInsertEmbed=${onInsertEmbed}
      />`,
      { container, wrapper: RelayEnvironmentWrapper },
    )

    const trigger = container.querySelector<HTMLButtonElement>('[data-testid="wiki-embed-picker-trigger"]')!
    trigger.click()
    await flushUi()

    expect(container.querySelector('[data-testid="wiki-embed-picker-popover"]')).not.toBeNull()
    expect(container.textContent).toContain('(현재 페이지)')

    const search = container.querySelector<HTMLInputElement>('[data-testid="wiki-embed-picker-search"]')!
    search.value = 'media'
    search.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi()

    expect(container.querySelector('[data-testid="wiki-embed-option-wiki-architecture-notes"]')).toBeNull()
    const option = container.querySelector<HTMLButtonElement>('[data-testid="wiki-embed-option-wiki-media-pipeline"]')!
    option.click()
    await flushUi()

    expect(onInsertEmbed).toHaveBeenCalledWith('![[wiki:media-pipeline]]')
    expect(container.querySelector('[data-testid="wiki-embed-picker-popover"]')).toBeNull()
  })

  it('lazily loads published artifacts for an admin session and inserts ![[artifact:<id>]]', async () => {
    const fetchMock = vi.fn<typeof fetch>(async (input) => {
      expect(isPublishedArtifactsListGqlUrl(String(input))).toBe(true)
      return jsonResponse(makePublishedArtifactsListingGqlEnvelope({
        artifacts: [
          {
            id: ARTIFACT_ID,
            revision: 2,
            title: 'Latency Benchmark',
            summary: 'P99 report',
            format: 'html',
            author: 'sangsu',
            created_at: '2026-11-26T00:00:00Z',
            body: { _blob: { sha256: 'c'.repeat(64), bytes: 1024 } },
          },
        ],
        diagnostics: [],
      }))
    })
    globalThis.fetch = fetchMock

    const onInsertEmbed = vi.fn()
    render(
      html`<${WikiEmbedPicker} wikiPages=${READY_PAGES} onLoadWikiPages=${vi.fn()} onInsertEmbed=${onInsertEmbed} />`,
      { container, wrapper: RelayEnvironmentWrapper },
    )

    container.querySelector<HTMLButtonElement>('[data-testid="wiki-embed-picker-trigger"]')!.click()
    await flushUi()
    const wiki = container.querySelector<HTMLButtonElement>('[data-testid="wiki-embed-tab-wiki"]')!
    const artifacts = container.querySelector<HTMLButtonElement>('[data-testid="wiki-embed-tab-artifact"]')!
    act(() => { wiki.focus() })
    fireEvent.keyDown(wiki, { key: 'ArrowRight' })
    expect(document.activeElement).toBe(artifacts)
    expect(wiki.getAttribute('aria-selected')).toBe('true')
    expect(wiki.tabIndex).toBe(-1)
    expect(artifacts.tabIndex).toBe(0)
    expect(fetchMock).not.toHaveBeenCalled()

    fireEvent.click(artifacts)
    await flushUi(6)

    const panel = document.getElementById(artifacts.getAttribute('aria-controls')!)
    expect(panel?.getAttribute('aria-labelledby')).toBe(artifacts.id)
    expect(fetchMock).toHaveBeenCalledTimes(1)
    const option = container.querySelector<HTMLButtonElement>(`[data-testid="wiki-embed-option-artifact-${ARTIFACT_ID}"]`)!
    expect(option).not.toBeNull()
    option.click()
    await flushUi()

    expect(onInsertEmbed).toHaveBeenCalledWith(`![[artifact:${ARTIFACT_ID}]]`)
  })

  it('lists published artifacts for a signed-in worker member', async () => {
    authSession.value = makeSignedInSession({
      accountId: 'acc-2',
      email: 'worker@example.com',
      displayName: 'Worker',
      role: 'worker',
      csrfToken: 'csrf-2',
    })
    const fetchMock = vi.fn<typeof fetch>(async (input) => {
      expect(isPublishedArtifactsListGqlUrl(String(input))).toBe(true)
      return jsonResponse(makePublishedArtifactsListingGqlEnvelope({
        artifacts: [
          {
            id: ARTIFACT_ID,
            revision: 1,
            title: 'Shared Runbook',
            summary: 'published for the workspace',
            format: 'markdown',
            author: 'sangsu',
            created_at: '2026-11-26T00:00:00Z',
            body: { _blob: { sha256: 'd'.repeat(64), bytes: 64 } },
          },
        ],
        diagnostics: [],
      }))
    })
    globalThis.fetch = fetchMock

    render(
      html`<${WikiEmbedPicker} wikiPages=${READY_PAGES} onLoadWikiPages=${vi.fn()} onInsertEmbed=${vi.fn()} />`,
      { container, wrapper: RelayEnvironmentWrapper },
    )

    container.querySelector<HTMLButtonElement>('[data-testid="wiki-embed-picker-trigger"]')!.click()
    await flushUi()
    container.querySelector<HTMLButtonElement>('[data-testid="wiki-embed-tab-artifact"]')!.click()
    await flushUi(6)

    expect(fetchMock).toHaveBeenCalledTimes(1)
    expect(container.querySelector(`[data-testid="wiki-embed-option-artifact-${ARTIFACT_ID}"]`)).not.toBeNull()
  })

  it('clears artifact list cleanly on workspace epoch change', async () => {
    globalThis.fetch = vi.fn<typeof fetch>(async () =>
      jsonResponse(makePublishedArtifactsListingGqlEnvelope({
        artifacts: [
          {
            id: ARTIFACT_ID,
            revision: 1,
            title: 'Old Workspace Artifact',
            summary: '',
            format: 'markdown',
            author: 'sangsu',
            created_at: '2026-11-26T00:00:00Z',
          },
        ],
        diagnostics: [],
      })),
    )

    render(
      html`<${WikiEmbedPicker} wikiPages=${READY_PAGES} onLoadWikiPages=${vi.fn()} onInsertEmbed=${vi.fn()} />`,
      { container, wrapper: RelayEnvironmentWrapper },
    )
    container.querySelector<HTMLButtonElement>('[data-testid="wiki-embed-picker-trigger"]')!.click()
    await flushUi()
    container.querySelector<HTMLButtonElement>('[data-testid="wiki-embed-tab-artifact"]')!.click()
    await flushUi(6)
    expect(container.textContent).toContain('Old Workspace Artifact')

    resourceCache.clearAll()
    globalThis.fetch = vi.fn<typeof fetch>(async () => jsonResponse(makePublishedArtifactsListingGqlEnvelope({ artifacts: [], diagnostics: [] })))
    bumpSessionEpoch()
    await flushUi(6)
    expect(container.textContent).not.toContain('Old Workspace Artifact')
  })

  it('uses the loaded Connection and refreshes it only from the retry button after a failed read', async () => {
    const onLoadWikiPages = vi.fn()
    render(
      html`<${WikiEmbedPicker}
        wikiPages=${{ kind: 'failed', message: 'wiki index unavailable' }}
        onLoadWikiPages=${onLoadWikiPages}
        onInsertEmbed=${vi.fn()}
      />`,
      { container, wrapper: RelayEnvironmentWrapper },
    )
    container.querySelector<HTMLButtonElement>('[data-testid="wiki-embed-picker-trigger"]')!.click()
    await flushUi()

    expect(onLoadWikiPages).not.toHaveBeenCalled()
    const wikiErr = container.querySelector<HTMLElement>('[data-testid="wiki-embed-picker-wiki-error"]')!
    expect(wikiErr).not.toBeNull()
    expect(wikiErr.getAttribute('role')).toBeNull()
    const wikiErrAlert = wikiErr.querySelector<HTMLElement>('[role="alert"]')!
    expect(wikiErrAlert.textContent).toContain('wiki index unavailable')
    expect(container.querySelector('[role="list"]')).toBeNull()

    const wikiRetryBtn = container.querySelector<HTMLButtonElement>('[data-testid="wiki-embed-picker-wiki-error-retry"]')!
    expect(wikiErrAlert.contains(wikiRetryBtn)).toBe(false)
    wikiRetryBtn.click()
    expect(onLoadWikiPages).toHaveBeenLastCalledWith('manual')
  })

  it('shows an artifact list read that ends without a list and reads it again from the retry button', async () => {
    let calls = 0
    const fetchMock = vi.fn<typeof fetch>(async () => {
      calls += 1
      if (calls === 1) return jsonResponse({ error: 'not_found', message: 'no published artifacts route' }, 404)
      return jsonResponse(makePublishedArtifactsListingGqlEnvelope({ artifacts: [ARTIFACT_ROW], diagnostics: [] }))
    })
    globalThis.fetch = fetchMock

    render(
      html`<${WikiEmbedPicker} wikiPages=${READY_PAGES} onLoadWikiPages=${vi.fn()} onInsertEmbed=${vi.fn()} />`,
      { container, wrapper: RelayEnvironmentWrapper },
    )
    container.querySelector<HTMLButtonElement>('[data-testid="wiki-embed-picker-trigger"]')!.click()
    await flushUi()
    container.querySelector<HTMLButtonElement>('[data-testid="wiki-embed-tab-artifact"]')!.click()
    await flushUi(6)

    expect(fetchMock).toHaveBeenCalledTimes(1)
    expect(container.querySelector('[data-testid="wiki-embed-picker-artifact-error"]')).not.toBeNull()
    expect(container.querySelector(`[data-testid="wiki-embed-option-artifact-${ARTIFACT_ID}"]`)).toBeNull()

    container.querySelector<HTMLButtonElement>('[data-testid="wiki-embed-picker-artifact-error-retry"]')!.click()
    await flushUi(6)

    expect(fetchMock).toHaveBeenCalledTimes(2)
    expect(container.querySelector('[data-testid="wiki-embed-picker-artifact-error"]')).toBeNull()
    expect(container.querySelector(`[data-testid="wiki-embed-option-artifact-${ARTIFACT_ID}"]`)).not.toBeNull()
  })

  it('passes axe accessibility checks in open list and empty-search states', async () => {
    render(
      html`<${WikiEmbedPicker}
        wikiPages=${READY_PAGES}
        onLoadWikiPages=${vi.fn()}
        currentSlug="architecture-notes"
        onInsertEmbed=${vi.fn()}
      />`,
      { container, wrapper: RelayEnvironmentWrapper },
    )
    container.querySelector<HTMLButtonElement>('[data-testid="wiki-embed-picker-trigger"]')!.click()
    await flushUi()
    expect(await axe(container)).toHaveNoViolations()

    const search = container.querySelector<HTMLInputElement>('[data-testid="wiki-embed-picker-search"]')!
    search.value = 'no-match-xyz'
    search.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi()
    expect(container.querySelector('[role="list"]')).toBeNull()
    expect(await axe(container)).toHaveNoViolations()
  })

  it('shows overflow indicator when more than 40 wiki pages match', async () => {
    const manyPages: WikiEmbedPage[] = Array.from({ length: 45 }, (_, idx) => ({
      slug: `page-${String(idx + 1).padStart(2, '0')}`,
      title: `Page ${idx + 1}`,
      revision: 1,
      tags: [],
    }))
    render(
      html`<${WikiEmbedPicker} wikiPages=${{ kind: 'ready', pages: manyPages }} onLoadWikiPages=${vi.fn()} onInsertEmbed=${vi.fn()} />`,
      { container, wrapper: RelayEnvironmentWrapper },
    )
    container.querySelector<HTMLButtonElement>('[data-testid="wiki-embed-picker-trigger"]')!.click()
    await flushUi()

    expect(container.querySelectorAll('[role="listitem"]').length).toBe(40)
    const overflow = container.querySelector('[data-testid="wiki-embed-picker-overflow"]')
    expect(overflow?.textContent).toContain('+5건 더 있음')
    expect(await axe(container)).toHaveNoViolations()
  })
})

// @vitest-environment happy-dom
import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'
import {
  authSession,
  bumpSessionEpoch,
  currentSessionEpoch,
  resetAuthStateForTests,
} from '../../core/auth'
import { clearWorkspaceMediaCache } from '../../lib/workspace-media-cache'
import { hydrateWorkspaceMediaSlots } from './markdown-embed-runtime'

const DEFAULT_AUTH_METHODS = { google: true, github: true, dev_token: false } as const
const SHA = 'a'.repeat(64)
const ATT_PATH = `/api/v1/attachments/att_${SHA}`

describe('markdown-embed-runtime shared-source RBAC zero-404', () => {
  let container: HTMLDivElement

  beforeAll(async () => {
    // Preload dynamic attachment-cards chunk so cold Vite transform never races waitFor().
    await import('../attachments/attachment-cards')
  })

  beforeEach(() => {
    vi.stubGlobal('IntersectionObserver', undefined)
    vi.stubGlobal('URL', Object.assign(URL, {
      createObjectURL: vi.fn(() => 'blob:test-media'),
      revokeObjectURL: vi.fn(),
    }))
    resetAuthStateForTests()
    clearWorkspaceMediaCache()
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    container.remove()
    vi.unstubAllGlobals()
    vi.restoreAllMocks()
    clearWorkspaceMediaCache()
    resetAuthStateForTests()
  })

  it('skips GET /api/v1/attachments/<id>/meta (0x 404) on readsSharedSource=true and synthesizes typed attachment cards directly', async () => {
    authSession.value = {
      kind: 'multi_account_signed_in',
      mode: 'multi_account',
      accountId: 'acc-shared',
      email: 'shared@example.com',
      displayName: 'Shared Reader',
      role: 'worker',
      csrfToken: 'csrf-shared',
      authMethods: DEFAULT_AUTH_METHODS,
      workspaceId: 'default',
      readsSharedSource: true,
    }
    const epoch = bumpSessionEpoch()

    const calledUrls: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      calledUrls.push(url)
      if (url.endsWith('/meta')) {
        return new Response(JSON.stringify({ error: 'not_shared' }), {
          status: 404,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      if (url.includes(ATT_PATH)) {
        return new Response(new Uint8Array([0x25, 0x50, 0x44, 0x46]), {
          status: 200,
          headers: { 'Content-Type': 'application/pdf' },
        })
      }
      return new Response(null, { status: 404 })
    }) as typeof fetch)

    const slot = document.createElement('span')
    slot.className = 'masc-media-slot'
    slot.setAttribute('data-masc-media-src', ATT_PATH)
    slot.setAttribute('data-masc-media-alt', 'quarterly-report.pdf')
    container.appendChild(slot)

    const dispose = hydrateWorkspaceMediaSlots(container, epoch, vi.fn())
    try {
      await vi.waitFor(() => {
        expect(slot.getAttribute('data-masc-media-state')).toBe('ready')
        expect(slot.getAttribute('data-masc-media-kind')).toBe('document')
      })
      expect(calledUrls.some((u) => u.endsWith('/meta'))).toBe(false)
      expect(slot.textContent).toContain('quarterly-report.pdf')
    } finally {
      dispose()
    }
  })

  it.each([
    ['attachment; filename="score.mid"', 'score.mid'],
    ["attachment; filename=\"score.mid\"; filename*=UTF-8''%EC%95%85%EA%B5%AC.mid", '악구.mid'],
    ["attachment; filename=\"score.mid\"; filename*=UTF-8''%Q2", 'score.mid'],
    [null, `att_${SHA.slice(0, 12)}.mid`],
  ])('downloads shared MIDI with its filename or MIDI suffix (%s)', async (disposition, expectedName) => {
    authSession.value = {
      kind: 'multi_account_signed_in', mode: 'multi_account',
      accountId: 'shared-reader', email: 'reader@example.com', displayName: 'Reader',
      role: 'worker', csrfToken: 'csrf', authMethods: DEFAULT_AUTH_METHODS,
      workspaceId: 'default', readsSharedSource: true,
    }
    const epoch = bumpSessionEpoch()
    const requests: string[] = []
    const midi = new Uint8Array([
      0x4d, 0x54, 0x68, 0x64, 0, 0, 0, 6, 0, 0, 0, 1, 0, 96,
      0x4d, 0x54, 0x72, 0x6b, 0, 0, 0, 12, 0, 0x90, 60, 96, 96, 0x80, 60, 0, 0, 0xff, 0x2f, 0,
    ])
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      requests.push(String(input))
      const headers = new Headers({ 'Content-Type': 'audio/midi' })
      if (disposition) headers.set('Content-Disposition', disposition)
      return new Response(midi, { headers })
    }))
    const names: string[] = []
    vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(function (this: HTMLAnchorElement) {
      names.push(this.download)
    })
    const slot = document.createElement('span')
    slot.className = 'masc-media-slot'
    slot.setAttribute('data-masc-media-src', ATT_PATH)
    slot.setAttribute('data-masc-media-alt', 'Phrase for the second player')
    container.appendChild(slot)
    const dispose = hydrateWorkspaceMediaSlots(container, epoch, vi.fn())
    try {
      await vi.waitFor(() => expect(slot.getAttribute('data-masc-media-kind')).toBe('midi'))
      expect(slot.textContent).toContain('Phrase for the second player')
      const download = Array.from(slot.querySelectorAll('button')).find(button => button.textContent === '다운로드')
      expect(download).toBeDefined()
      download!.click()
      await vi.waitFor(() => expect(names).toEqual([expectedName]))
      expect(requests.some(url => url.includes('download=1'))).toBe(true)
      expect(requests.some(url => url.endsWith('/meta'))).toBe(false)
    } finally {
      dispose()
    }
  })

  it('still fetches /meta when readsSharedSource is false to enrich typed attachment metadata', async () => {
    authSession.value = {
      kind: 'single_user_local',
      mode: 'single_user',
      tokenPresent: true,
      role: 'admin',
      canTokenRead: true,
      canTokenAdmin: true,
      authMethods: DEFAULT_AUTH_METHODS,
      workspaceId: 'default',
    }
    const epoch = currentSessionEpoch()

    const calledUrls: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      calledUrls.push(url)
      if (url.endsWith(`${ATT_PATH}/meta`)) {
        return new Response(JSON.stringify({
          id: `att_${SHA}`,
          attachment_id: `att_${SHA}`,
          sha256: SHA,
          url: ATT_PATH,
          mime_type: 'application/pdf',
          kind: 'document',
          bytes: 2048,
          filename: 'server-meta-report.pdf',
          caption: 'Server Meta Caption',
        }), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      if (url.includes(ATT_PATH)) {
        return new Response(new Uint8Array([0x25, 0x50, 0x44, 0x46]), {
          status: 200,
          headers: { 'Content-Type': 'application/pdf' },
        })
      }
      return new Response(null, { status: 404 })
    }) as typeof fetch)

    const slot = document.createElement('span')
    slot.className = 'masc-media-slot'
    slot.setAttribute('data-masc-media-src', ATT_PATH)
    slot.setAttribute('data-masc-media-alt', 'fallback-alt.pdf')
    container.appendChild(slot)

    const dispose = hydrateWorkspaceMediaSlots(container, epoch, vi.fn())
    try {
      await vi.waitFor(() => {
        expect(slot.getAttribute('data-masc-media-state')).toBe('ready')
        expect(slot.getAttribute('data-masc-media-kind')).toBe('document')
      })
      expect(calledUrls.some((u) => u.endsWith(`${ATT_PATH}/meta`))).toBe(true)
      expect(slot.textContent).toContain('server-meta-report.pdf')
    } finally {
      dispose()
    }
  })
})

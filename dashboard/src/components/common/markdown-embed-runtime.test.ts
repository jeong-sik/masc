// @vitest-environment happy-dom
import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'
import {
  authSession,
  bumpSessionEpoch,
  currentSessionEpoch,
  resetAuthStateForTests,
} from '../../core/auth'
import { clearWorkspaceMediaCache } from '../../lib/workspace-media-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { hydrateWorkspaceMediaSlots } from './markdown-embed-runtime'

const SHA = 'a'.repeat(64)
const ATT_PATH = `/api/v1/attachments/att_${SHA}`

describe('markdown-embed-runtime typed attachment hydration', () => {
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

  it.each([
    ['falls back to a typed attachment when local metadata returns 404', false],
    ['renders a shared attachment from its MIME type without requesting metadata', true],
  ] as const)('%s', async (_description, sharedReadOnly) => {
    const session = makeSignedInSession({ accountId: 'acc-worker', role: 'worker' })
    authSession.value = sharedReadOnly ? { ...session, contentAccess: 'shared_read_only' } : session
    const epoch = bumpSessionEpoch()

    const calledUrls: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      calledUrls.push(url)
      if (url.endsWith('/meta')) {
        return new Response(JSON.stringify({ error: 'not_found' }), {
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
      expect(calledUrls.some((u) => u.endsWith('/meta'))).toBe(!sharedReadOnly)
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
  ])('downloads MIDI with its Content-Disposition filename or MIDI suffix when /meta is absent (%s)', async (disposition, expectedName) => {
    authSession.value = makeSignedInSession({ accountId: 'acc-worker', role: 'worker' })
    const epoch = bumpSessionEpoch()
    const requests: string[] = []
    const midi = new Uint8Array([
      0x4d, 0x54, 0x68, 0x64, 0, 0, 0, 6, 0, 0, 0, 1, 0, 96,
      0x4d, 0x54, 0x72, 0x6b, 0, 0, 0, 12, 0, 0x90, 60, 96, 96, 0x80, 60, 0, 0, 0xff, 0x2f, 0,
    ])
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      requests.push(url)
      if (url.endsWith('/meta')) {
        return new Response(JSON.stringify({ error: 'not_found' }), {
          status: 404,
          headers: { 'Content-Type': 'application/json' },
        })
      }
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
    } finally {
      dispose()
    }
  })

  it('fetches /meta to enrich typed attachment metadata', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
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

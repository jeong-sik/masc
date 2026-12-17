// @vitest-environment jsdom

import { act, cleanup, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { AddonScreen } from './addon-screen'
import { SCREEN_POLL_MS } from './addon-screen-facts'

function jsonRes(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
}

const originalFetch = globalThis.fetch

function requestedUrl(input: RequestInfo | URL): URL {
  return new URL(typeof input === 'string' ? input : input instanceof URL ? input.href : input.url, 'http://localhost')
}

function screen(line: number, text: string, ink: string | null = null, generation = 1): Record<string, unknown> {
  return { id: `inst-1/${generation}/line-${line}`, lane_id: 'inst-1/trpg/screen', fields: { campaign: 'c-1', line, text, ink }, observed_at: generation }
}

function slice(observationSeq: number, rows: unknown[], complete = true, coverage: unknown[] = []): Record<string, unknown> {
  return { instance_id: 'inst-1', observation_seq: observationSeq, complete, coverage, rows }
}

describe('<AddonScreen>', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin' })
    // jsdom draws nothing on a canvas; the component must not depend on it.
    vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockReturnValue(null)
  })

  afterEach(() => {
    cleanup()
    globalThis.fetch = originalFetch
    vi.restoreAllMocks()
    vi.useRealTimers()
    resetAuthStateForTests()
  })

  it('reads the screen under its instance when it opens, shows its lines top first, and reads it again', async () => {
    vi.useFakeTimers()
    const answers = [
      slice(1, [screen(3, '성공', 'green'), screen(1, 'TRPG 탁자', 'cyan'), screen(2, 'd20 17 +2 = 19')]),
      slice(2, [screen(1, 'TRPG 탁자  ·  라운드 2', 'cyan', 2)]),
    ]
    const fetchMock = vi.fn(async (_input: RequestInfo | URL) => jsonRes(answers.shift()))
    globalThis.fetch = fetchMock as typeof fetch

    const { container, unmount } = render(html`<${AddonScreen} instanceId="inst-1" runId="trpg-table" lane="trpg/screen" />`)
    expect(container.querySelector('[data-testid="addon-screen"]')!.getAttribute('data-state')).toBe('reading')

    await act(async () => {})
    expect(fetchMock).toHaveBeenCalledTimes(1)
    const url = requestedUrl(fetchMock.mock.calls[0]![0])
    expect(url.pathname.endsWith('/api/v1/lane-addons/slice')).toBe(true)
    expect(url.search).toBe('?run_id=trpg-table&lane_id=inst-1%2Ftrpg%2Fscreen&instance_id=inst-1&latest=true')
    const element = container.querySelector('[data-testid="addon-screen"]')!
    expect(element.getAttribute('data-state')).toBe('live')
    expect(element.getAttribute('data-lines')).toBe('3')
    expect(container.querySelector('[data-testid="addon-screen-text"]')!.textContent).toBe('TRPG 탁자\nd20 17 +2 = 19\n성공')
    expect(container.querySelector('[data-testid="addon-screen-status"]')!.textContent).toBe('')
    expect(container.querySelector('canvas')!.getAttribute('role')).toBe('img')

    // The rows change with what the package observes, so the screen is read again.
    await act(async () => { await vi.advanceTimersByTimeAsync(SCREEN_POLL_MS - 1) })
    expect(fetchMock).toHaveBeenCalledTimes(1)
    await act(async () => { await vi.advanceTimersByTimeAsync(1) })
    expect(fetchMock).toHaveBeenCalledTimes(2)
    expect(container.querySelector('[data-testid="addon-screen-text"]')!.textContent).toBe('TRPG 탁자  ·  라운드 2')

    unmount()
    await act(async () => { await vi.advanceTimersByTimeAsync(SCREEN_POLL_MS * 3) })
    expect(fetchMock).toHaveBeenCalledTimes(2)
  })

  it('says so when a read fails, keeps the last lines, and reads again', async () => {
    vi.useFakeTimers()
    let fail = true
    const fetchMock = vi.fn(async () => fail
      ? jsonRes({ error: 'unavailable' }, 503)
      : jsonRes(slice(1, [screen(1, 'a line')])))
    globalThis.fetch = fetchMock as typeof fetch

    const { container } = render(html`<${AddonScreen} instanceId="inst-1" runId="trpg-table" lane="trpg/screen" />`)
    await act(async () => {})
    const element = container.querySelector('[data-testid="addon-screen"]')!
    expect(element.getAttribute('data-state')).toBe('failed')
    expect(container.querySelector('[data-testid="addon-screen-status"]')!.textContent).toBe('화면을 받아오지 못했습니다. 다시 읽습니다.')

    fail = false
    await act(async () => { await vi.advanceTimersByTimeAsync(SCREEN_POLL_MS) })
    expect(element.getAttribute('data-state')).toBe('live')
    expect(element.getAttribute('data-lines')).toBe('1')

    // An answer that is not a slice is a failed read too, and the lines stay.
    fetchMock.mockImplementation(async () => jsonRes({ instance_id: 'inst-1', observation_seq: 1, complete: true, coverage: [], rows: { not: 'a list' } }) as unknown as Response)
    await act(async () => { await vi.advanceTimersByTimeAsync(SCREEN_POLL_MS) })
    expect(element.getAttribute('data-state')).toBe('failed')
    expect(element.getAttribute('data-lines')).toBe('1')
  })

  it('keeps the last complete screen and fails when the retained slice is truncated', async () => {
    vi.useFakeTimers()
    const answers = [
      slice(1, [screen(1, '완전한 첫 행'), screen(2, '완전한 둘째 행')]),
      {
        instance_id: 'inst-1', observation_seq: 2, complete: false,
        coverage: [{
          source_id: 'retained:inst-1', incarnation: 'inst-1', cursor: 'scanned:1/of:2',
          complete: false, detail: 'matching row records omitted by byte envelope',
        }],
        rows: [screen(1, '오래된 첫 행')],
      },
    ]
    const fetchMock = vi.fn(async () => jsonRes(answers.shift()))
    globalThis.fetch = fetchMock as typeof fetch

    const { container } = render(html`<${AddonScreen} instanceId="inst-1" runId="trpg-table" lane="trpg/screen" />`)
    await act(async () => {})
    const element = container.querySelector('[data-testid="addon-screen"]')!
    expect(element.getAttribute('data-state')).toBe('live')
    expect(element.getAttribute('data-lines')).toBe('2')

    await act(async () => { await vi.advanceTimersByTimeAsync(SCREEN_POLL_MS) })
    expect(element.getAttribute('data-state')).toBe('failed')
    expect(element.getAttribute('data-lines')).toBe('2')
    expect(container.querySelector('[data-testid="addon-screen-text"]')!.textContent).toBe('완전한 첫 행\n완전한 둘째 행')
  })
})

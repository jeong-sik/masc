import { html } from '../../lib/html'
import { render, act } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import * as observer from '../../core/observer'
import { resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { RoutedScreen } from '../../test-support/routed-screen'
import { MusicStudio } from './music-studio'

const built = 'a'.repeat(64)
const other = 'b'.repeat(64)
let capability: Record<string, unknown> = {}
let container: HTMLDivElement

beforeEach(() => {
  authSession.value = makeSignedInSession({ role: 'admin' })
  container = document.createElement('div')
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) =>
    Response.json(String(input) === '/api/v1/music/capabilities' ? capability : {})))
  vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation(() => () => {})
  vi.spyOn(observer, 'subscribeObserverReconnect').mockImplementation(() => () => {})
  vi.spyOn(observer, 'subscribeObserverResync').mockImplementation(() => () => {})
})

afterEach(() => {
  render(null, { container })
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
  resourceCache.clearAll()
  resetAuthStateForTests()
})

// An installed companion with no running Lane, so the studio module is not
// imported and the screen shows what the capability says.
const installed = (revision: string, companion: Record<string, unknown>) => ({
  protocol: 1, installed: true, revision, lanes: [], companion_revision: companion,
})

async function show(wire: Record<string, unknown>) {
  render(null, { container })
  resourceCache.clearAll()
  capability = wire
  await act(() => render(html`<${RoutedScreen} screen=${MusicStudio} installationId="music-studio" />`, { container }))
  await vi.waitFor(() => expect(container.textContent).not.toContain('Music 설치 확인 중'))
  return container.querySelector('[data-testid="music-companion-revision"]')?.textContent ?? null
}

describe('Music Studio companion revision (#57537)', () => {
  it('says nothing when the companion is the revision the server was built from', async () => {
    expect(await show(installed(built, { state: 'matches', revision: built }))).toBeNull()
    expect(container.textContent).toContain(`Music Studio 동반 프로그램(${built.slice(0, 12)})은 준비되었으나`)
  })

  it('names both revisions when they differ and still shows the studio state', async () => {
    const notice = await show(installed(other, { state: 'differs', expected: built, actual: other }))
    expect(notice).toContain(`설치된 Music 동반 프로그램은 ${other.slice(0, 12)}이고`)
    expect(notice).toContain(`서버가 기대하는 리비전은 ${built.slice(0, 12)}입니다.`)
    expect(container.textContent).toContain(`Music Studio 동반 프로그램(${other.slice(0, 12)})은 준비되었으나`)
  })

  it('says why it could not read the revision instead of naming one', async () => {
    const notice = await show({
      protocol: 1, installed: false, lanes: [],
      companion_revision: { state: 'unknown', expected: built, reason: 'not_revisioned', detail: '/opt/alphatex' },
    })
    expect(notice).toBe(`Music 동반 프로그램 폴더에 리비전 이름이 없습니다(/opt/alphatex). 서버가 기대하는 리비전은 ${built.slice(0, 12)}입니다.`)
    const unresolved = await show({
      protocol: 1, installed: false, lanes: [],
      companion_revision: { state: 'unknown', expected: built, reason: 'unresolved', detail: 'Permission denied' },
    })
    expect(unresolved).toContain('리비전을 읽지 못했습니다(Permission denied)')
  })

  it('leaves a companion missing from PATH to the install message', async () => {
    expect(await show({
      protocol: 1, installed: false, lanes: [],
      companion_revision: { state: 'unknown', expected: built, reason: 'not_on_path' },
    })).toBeNull()
    expect(container.textContent).toContain('Music Studio companion을 설치한 뒤')
  })

  it('refuses a revision state it cannot read rather than filling one in', async () => {
    expect(await show(installed(other, { state: 'differs', expected: built }))).toBeNull()
    expect(container.textContent).toContain('Music Add-on 을 확인할 수 없습니다.')
  })
})

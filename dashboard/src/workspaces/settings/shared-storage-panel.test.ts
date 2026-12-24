import { cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { observerHeaders } from '../../../fixtures/observer/headers'
import { html } from '../../lib/html'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resetObserverStateForTests, startObserverStream } from '../../core/observer'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { RoutedScreen } from '../../test-support/routed-screen'
import { keeperPath, ROUTE, sharedStoragePath } from '../../routes/paths'
import { currentRoute, navigate, resetRouterForTests, resolveRoute } from '../../routes/router'
import { KeeperFilesTab } from '../keepers/keeper-files-tab'
import { loadSharedStorage, type SharedFolder } from '../shared-storage'
import { SettingsWorkspace } from './index'

const studio: SharedFolder = {
  backend: 'LOCAL',
  s3: null,
  laneGrants: [], volume: null,
  name: 'studio',
  path: '/Volumes/팀 자료/Dropbox/Studio',
  revision: 'studio-first',
  directoryVerified: true,
  grants: [
    { keeperName: 'audio-author', access: 'READ_WRITE', identity: 'CURRENT' },
    { keeperName: 'audio-listener', access: 'READ', identity: 'CURRENT' },
  ],
}

const other: SharedFolder = {
  backend: 'LOCAL',
  s3: null,
  laneGrants: [], volume: null,
  name: 'reference',
  path: '/Volumes/Google Drive/Reference',
  revision: 'reference-first',
  directoryVerified: false,
  grants: [
    { keeperName: 'audio-guest', access: 'READ', identity: 'UNVERIFIED' },
    { keeperName: 'audio-editor', access: 'READ_WRITE', identity: 'REPLACED' },
  ],
}

function response(payload: unknown, status = 200) {
  return new Response(JSON.stringify(payload), { status, headers: { 'content-type': 'application/json' } })
}

function serve(inventory: () => Response | Promise<Response>) {
  const reads: string[] = []
  vi.stubGlobal('fetch', async (request: RequestInfo | URL) => {
    const url = new URL(String(request), 'http://localhost')
    if (url.pathname === '/graphql') {
      if (url.searchParams.get('operationName') === 'KeeperRosterNamesQuery') {
        return response({}, 503)
      }
      reads.push(url.searchParams.get('query') ?? '')
      return inventory()
    }
    if (url.pathname === '/api/v1/workspace/children') return response([])
    return response({}, 503)
  })
  return reads
}

function settings(keeper?: string) {
  const route = resolveRoute(sharedStoragePath(keeper))
  resetRouterForTests(sharedStoragePath(keeper))
  return render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute=${route.subroute} onNavigate=${navigate} onInspect=${vi.fn()} />`)
}

describe('Shared folder inventory', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession()
  })

  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
    resetObserverStateForTests()
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    resetAuthStateForTests()
    resetRouterForTests('/lanes')
  })

  it('reads the admin registry without a runtime schema, linking only verified Keeper identities', async () => {
    const reads = serve(() => response({ data: { sharedStorageAddons: [], sharedStoragePresets: [], sharedStorage: [studio, other] } }))
    const view = settings()
    const active = within(await view.findByRole('article', { name: studio.name }))
    expect(reads).toHaveLength(1)
    expect(reads[0]).toContain('sharedStorage')
    expect(active.getByText(studio.path)).toBeTruthy()
    expect(active.getByRole('link', { name: 'audio-author' }).getAttribute('href'))
      .toBe('#' + keeperPath('audio-author', 'files'))
    expect(active.getByText('읽기 · 추가').closest('li')?.textContent).toContain('audio-author')
    expect(active.getByText('읽기').closest('li')?.textContent).toContain('audio-listener')
    const unavailable = within(view.getByRole('article', { name: other.name }))
    expect(unavailable.queryByRole('link')).toBeNull()
    expect(unavailable.getByText(/동명 Keeper/).closest('li')?.textContent).toContain('audio-editor')
    expect(unavailable.getByText(/ID 확인 불가/).closest('li')?.textContent).toContain('audio-guest')
    expect(unavailable.getByText('경로 확인 필요')).toBeTruthy()
  })

  it('shows the folders there are before the ways to connect one, and explains paths only beside a folder', async () => {
    let folders = [studio]
    serve(() => response({ data: { sharedStorageAddons: [], sharedStoragePresets: [], sharedStorage: folders } }))
    const view = settings()
    const folder = await view.findByRole('article', { name: studio.name })
    const connect = view.getByRole('heading', { name: '폴더 연결하기' })
    const bucket = view.getByRole('button', { name: /버킷 연결 추가/ })
    expect(folder.compareDocumentPosition(connect) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy()
    expect(connect.compareDocumentPosition(bucket) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy()
    expect(view.getByText(/경로 상태는 서버의 로컬 폴더를/)).toBeTruthy()

    folders = []
    fireEvent.click(view.getByRole('button', { name: /새로고침/ }))
    expect(await view.findByText('아직 등록된 공유 폴더가 없습니다.')).toBeTruthy()
    expect(view.queryByText(/경로 상태는 서버의 로컬 폴더를/)).toBeNull()
  })

  it('meters a verified folder\'s disk, says why it cannot read one and leaves a bucket unmetered', async () => {
    const measured: SharedFolder = {
      ...studio,
      volume: {
        totalBytes: String(4 * 1024 ** 4), availableBytes: String(128 * 1024 ** 3),
        usedPercent: 96.875, level: 'CRITICAL', sharesWorkspaceDisk: true,
      },
    }
    const unknownLevel: SharedFolder = {
      ...other, directoryVerified: true,
      volume: { ...measured.volume!, level: '%future added value', sharesWorkspaceDisk: false },
    }
    const bucket: SharedFolder = {
      ...other, name: 'bucket', backend: 'S3', path: 's3://bucket', directoryVerified: true, volume: null,
      s3: {
        provider: 'CLOUDFLARE_R2', endpoint: 'https://account.r2.cloudflarestorage.com', region: 'auto',
        bucket: 'bucket', prefix: null, pathStyle: true, accessKeyHint: '****0001',
      },
    }
    serve(() => response({ data: { sharedStorageAddons: [], sharedStoragePresets: [], sharedStorage: [measured, unknownLevel, bucket] } }))
    const view = settings()
    const card = within(await view.findByRole('article', { name: studio.name }))
    const meter = card.getByRole('meter', { name: `${studio.name} 디스크 사용률` })
    expect(meter.getAttribute('aria-valuetext')).toBe('96.9%')
    expect(meter.firstElementChild?.getAttribute('data-tone')).toBe('bad')
    expect(card.getByText('128.0 GiB 사용 가능')).toBeTruthy()
    expect(card.getByText(/MASC 작업 공간과 같은 디스크입니다/)).toBeTruthy()
    const unread = within(view.getByRole('article', { name: other.name }))
    expect(unread.queryByRole('meter')).toBeNull()
    expect(unread.getByText('서버가 보낸 디스크 용량 값을 해석하지 못했습니다.')).toBeTruthy()
    const remote = within(view.getByRole('article', { name: bucket.name }))
    expect(remote.queryByRole('meter')).toBeNull()
    expect(remote.queryByText(/디스크 용량/)).toBeNull()
  })

  it('scopes the Files link to one name, separately from an empty sandbox tree', async () => {
    serve(() => response({ data: { sharedStorageAddons: [], sharedStoragePresets: [], sharedStorage: [studio, other] } }))
    const files = render(html`<${KeeperFilesTab} keeperName="audio-author" />`)
    await files.findByText(/studio/)
    expect(files.queryByText(/reference/)).toBeNull()
    expect(files.container.textContent).not.toContain(studio.path)
    const link = files.getByRole('link', { name: /Storage/ }).getAttribute('href')
    expect(link).toBe('#' + sharedStoragePath('audio-author'))
    files.unmount()
    const filtered = settings('audio-author')
    await filtered.findByRole('article', { name: studio.name })
    expect(filtered.queryByRole('article', { name: other.name })).toBeNull()
    expect(filtered.getByRole('link', { name: '전체 폴더 보기' }).getAttribute('href')).toBe('#' + ROUTE.sharedStorage)
  })

  it('removes the Keeper filter and keeps the next selected settings section in the address', async () => {
    serve(() => response({ data: { sharedStorageAddons: [], sharedStoragePresets: [], sharedStorage: [studio] } }))
    resetRouterForTests(sharedStoragePath('audio-author'))
    function RoutedSettings() {
      return html`<${RoutedScreen} screen=${SettingsWorkspace} subroute=${currentRoute.value.subroute} onNavigate=${navigate} onInspect=${vi.fn()} />`
    }
    const view = render(html`<${RoutedSettings} />`)
    await view.findByText(studio.path)
    const nav = within(view.getByRole('navigation', { name: '설정 카테고리' }))
    fireEvent.click(nav.getByRole('button', { name: /Keeper/ }))
    await waitFor(() => expect(currentRoute.value.query).toEqual({ section: 'keepers' }))
    expect(view.queryByText(studio.path)).toBeNull()
    fireEvent.click(nav.getByRole('button', { name: /샌드박스|Sandbox/ }))
    expect(currentRoute.value.query).toEqual({ section: 'sandbox' })
    // The settings address without a section opens the summary.
    navigate(ROUTE.settings)
    await waitFor(() => expect(nav.getByRole('button', { name: '요약' }).getAttribute('aria-current')).toBe('page'))
  })

  it('moves focus to the shared folder heading when the command removes the search input', async () => {
    serve(() => response({ data: { sharedStorageAddons: [], sharedStoragePresets: [], sharedStorage: [studio] } }))
    resetRouterForTests(ROUTE.settings)
    function RoutedSettings() {
      return html`<${RoutedScreen} screen=${SettingsWorkspace} subroute=${currentRoute.value.subroute} onNavigate=${navigate} onInspect=${vi.fn()} />`
    }
    const view = render(html`<${RoutedSettings} />`)
    const search = await view.findByRole('combobox', { name: '설정 키 검색' })
    search.focus()
    fireEvent.input(search, { target: { value: '/storage' } })
    fireEvent.keyDown(search, { key: 'Enter' })
    await view.findByText(studio.path)
    expect(document.activeElement).toBe(view.getByRole('heading', { level: 1 }))
  })

  it('keeps a transient failure distinct from a revoked or empty registry', async () => {
    let answer = () => response({ data: { sharedStorageAddons: [], sharedStoragePresets: [], sharedStorage: [studio] } })
    serve(() => answer())
    const view = settings()
    await view.findByText(studio.path)
    answer = () => response({}, 503)
    fireEvent.click(view.getByRole('button', { name: '새로고침' }))
    await view.findByText(/마지막 조회.*갱신 실패/)
    expect(view.getByText(studio.path)).toBeTruthy()
    answer = () => response({ errors: [{ message: 'Cannot read declarations' }], data: null })
    await loadSharedStorage('manual')
    await waitFor(() => expect(view.queryByText(studio.path)).toBeNull())
    expect(view.getByRole('alert').textContent).toContain('Cannot read declarations')
    expect(view.queryByText(/아직 등록된/)).toBeNull()
    answer = () => response({ data: { sharedStorageAddons: [], sharedStoragePresets: [], sharedStorage: [] } })
    await loadSharedStorage('manual')
    await view.findByText(/아직 등록된/)
    expect(view.queryByRole('alert')).toBeNull()
  })

  it('rechecks after observer invalidation and drops a pre-reconnect read that arrives late', async () => {
    const reconnect = () => startObserverStream({
      autoReconnect: false,
      fetchImpl: async () => new Response(': fresh\n\n', { headers: observerHeaders }),
    })
    let answer: () => Response | Promise<Response> = () => response({ data: { sharedStorageAddons: [], sharedStoragePresets: [], sharedStorage: [studio] } })
    const reads = serve(() => answer())
    const view = settings()
    await view.findByText(studio.path)
    answer = () => response({ data: { sharedStorageAddons: [], sharedStoragePresets: [], sharedStorage: [other] } })
    await reconnect()
    await view.findByText(other.path)

    let resolveOld!: (value: Response) => void
    const delayed = new Promise<Response>(resolve => { resolveOld = resolve })
    answer = () => delayed
    const old = loadSharedStorage('manual')
    await waitFor(() => expect(reads).toHaveLength(3))
    answer = () => response({ data: { sharedStorageAddons: [], sharedStoragePresets: [], sharedStorage: [] } })
    await reconnect()
    await view.findByText(/아직 등록된/)
    resolveOld(response({ data: { sharedStorageAddons: [], sharedStoragePresets: [], sharedStorage: [studio] } }))
    await old
    expect(view.queryByRole('article')).toBeNull()
    expect(view.queryByText(/마지막 조회/)).toBeNull()
    view.unmount()
    await reconnect()
    expect(reads).toHaveLength(4)
  })

  it('drops the admin inventory at a session change and sends no storage query for workers', async () => {
    const reads = serve(() => response({ data: { sharedStorageAddons: [], sharedStoragePresets: [], sharedStorage: [studio] } }))
    const view = render(html`<${KeeperFilesTab} keeperName="audio-author" />`)
    await view.findByText(/studio/)
    authSession.value = makeSignedInSession({ role: 'worker' })
    bumpSessionEpoch()
    await waitFor(() => expect(view.queryByRole('link', { name: /Storage/ })).toBeNull())
    expect(view.queryByText(/studio/)).toBeNull()
    expect((await loadSharedStorage('manual')).kind).toBe('absent')
    expect(reads).toHaveLength(1)
    expect(resolveRoute(sharedStoragePath()).access).toBe('admin')
  })
})

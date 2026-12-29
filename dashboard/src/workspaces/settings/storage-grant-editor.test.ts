import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { loadSharedStorage, type SharedFolder, type StorageGrant, type StorageAddon } from '../shared-storage'
import { SharedStoragePanel } from './shared-storage-panel'
import { saveGrant, type GrantEdit } from './storage-grants'

const keeper = { keeperName: 'composer', keeperRevision: 'composer-1' }
const addon = { installationId: 'shared-folders', workerRevision: 'worker-1' }
const reader: StorageGrant = { keeperName: keeper.keeperName, access: 'READ', identity: 'CURRENT' }
const studio: SharedFolder = {
  backend: 'LOCAL',
  s3: null,
  laneGrants: [], volume: null,
  name: 'studio', path: '/Volumes/Dropbox/Studio', revision: 'r1', directoryVerified: true, grants: [],
}

function reply(data: unknown, status = 200) {
  return new Response(JSON.stringify({ data }), { status, headers: { 'Content-Type': 'application/json' } })
}

function host(folder: SharedFolder = studio) {
  const state = {
    folder,
    reads: 0,
    candidateReads: 0,
    candidates: [keeper, { keeperName: 'reviewer', keeperRevision: 'reviewer-1' }],
    candidatesReply: (): Response => reply({ sharedStorageCandidates: state.candidates }),
    addons: [] as StorageAddon[],
    writes: [] as GrantEdit[],
    tokens: [] as (string | null)[],
    inventory: (): Response => reply({ sharedStorageAddons: state.addons, sharedStoragePresets: [], sharedStorage: [state.folder] }),
    change: (): Response | Promise<Response> => reply({ changeSharedStorageGrant: 'SAVED' }),
  }
  vi.stubGlobal('fetch', async (request: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(String(request), 'http://localhost')
    if (url.pathname !== '/graphql') return reply(null, 404)
    if (init?.method === 'POST') {
      const body = JSON.parse(String(init.body))
      state.tokens.push(new Headers(init.headers).get('x-masc-csrf-token'))
      state.writes.push(body.variables)
      return state.change()
    }
    if (url.searchParams.get('operationName') === 'KeeperRosterNamesQuery') {
      return reply(null, 404)
    }
    if (url.searchParams.get('operationName') === 'StorageGrantsCandidatesQuery') {
      state.candidateReads++
      return state.candidatesReply()
    }
    state.reads++
    return state.inventory()
  })
  return state
}

function panel() {
  return render(html`<${SharedStoragePanel} />`)
}

async function choose(view: ReturnType<typeof panel>) {
  fireEvent.click(await view.findByRole('button', { name: 'Keeper 할당' }))
  await view.findByRole('option', { name: 'composer' })
  fireEvent.change(view.getByRole('combobox'), { target: { value: keeper.keeperRevision } })
}

describe('Shared storage assignments', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession()
  })
  afterEach(() => {
    vi.useRealTimers()
    cleanup()
    vi.unstubAllGlobals()
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    resetAuthStateForTests()
  })

  it('sends one identified read grant and changes just that grant using the new revision', async () => {
    const server = host()
    const view = panel()
    await view.findByText(studio.path)
    expect(server.candidateReads).toBe(0)
    await choose(view)
    server.folder = { ...studio, revision: 'r2', grants: [reader] }
    fireEvent.click(view.getByRole('button', { name: '할당 저장' }))
    await view.findByText(/composer 권한을 저장했습니다/)
    expect(server.writes).toEqual([{ ...keeper, storage: 'studio', expectedRevision: 'r1', action: 'ALLOW_READ' }])
    expect(server.tokens).toEqual(['csrf-test-token'])
    expect(server.reads).toBe(2)
    fireEvent.click(view.getByRole('button', { name: 'Keeper 할당' }))
    await view.findByRole('option', { name: 'reviewer' })
    expect(view.queryByRole('option', { name: 'composer' })).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '취소' }))
    fireEvent.click(view.getByRole('button', { name: 'composer 권한 변경' }))
    fireEvent.click(await view.findByRole('radio', { name: /읽기 · 추가/ }))
    server.folder = { ...studio, revision: 'r3', grants: [{ ...reader, access: 'READ_WRITE' }] }
    fireEvent.click(view.getByRole('button', { name: '변경 저장' }))
    await view.findByText(/composer 권한을 저장했습니다/)
    expect(server.writes[1]).toEqual({ ...keeper, storage: 'studio', expectedRevision: 'r2', action: 'ALLOW_READ_WRITE' })
    expect(server.reads).toBe(3)
  })

  it('assigns an opted-in installation with read access and verifies the stored worker revision', async () => {
    const server = host({ ...studio, grants: [reader] })
    server.addons = [addon]
    server.change = () => reply({ changeSharedStorageAddonGrant: 'SAVED' })
    const view = panel()
    fireEvent.click(await view.findByRole('button', { name: 'Add-on 할당' }))
    fireEvent.change(view.getByRole('combobox', { name: '할당할 Add-on' }), { target: { value: addon.workerRevision } })
    server.folder = { ...server.folder, revision: 'r2', laneGrants: [{ ...addon, access: 'READ' }] }
    fireEvent.click(view.getByRole('button', { name: '할당 저장' }))
    await view.findByText(/Add-on shared-folders 권한을 저장했습니다/)
    expect(view.getByRole('link', { name: 'shared-folders' }).getAttribute('href')).toBe('#/lanes/addons/shared-folders')
    expect(server.writes).toEqual([{ ...addon, storage: studio.name, expectedRevision: 'r1', action: 'ALLOW_READ' }])
    expect(server.candidateReads).toBe(0)
    expect(view.getByRole('button', { name: 'composer 권한 변경' })).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: 'Add-on shared-folders 권한 변경' }))
    fireEvent.click(view.getByRole('radio', { name: /읽기 · 추가/ }))
    server.addons = [{ ...addon, workerRevision: 'worker-2' }]
    server.folder = { ...server.folder, revision: 'r3', laneGrants: [{ ...addon, access: 'READ_WRITE' }] }
    fireEvent.click(view.getByRole('button', { name: '변경 저장' }))
    await view.findByText(/저장 후 권한이 달라졌습니다/)
    expect(view.queryByRole('button', { name: 'Add-on shared-folders 권한 변경' })).toBeNull()
    expect(server.writes[1]).toEqual({ ...addon, storage: 'studio', expectedRevision: 'r2', action: 'ALLOW_READ_WRITE' })
  })

  it('connects only the selected Lane and refuses to silently switch to its replacement', async () => {
    const server = host({ ...studio, grants: [reader] })
    server.addons = [addon, { installationId: 'other', workerRevision: 'worker-2' }]
    const view = render(html`<${SharedStoragePanel} addon=${addon} />`)
    fireEvent.click(await view.findByRole('button', { name: 'studio 폴더 연결' }))
    expect(view.queryByRole('combobox')).toBeNull()
    expect(view.queryByText('composer')).toBeNull()
    fireEvent.click(view.getByRole('radio', { name: /읽기 · 추가/ }))
    server.change = () => reply({ changeSharedStorageAddonGrant: 'ADDON_CHANGED' })
    server.addons = [{ ...addon, workerRevision: 'worker-3' }]
    fireEvent.click(view.getByRole('button', { name: '할당 저장' }))
    await view.findByText(/Add-on이 중지됐거나/)
    expect(view.queryByRole('button', { name: 'studio 폴더 연결' })).toBeNull()
    expect(server.writes).toEqual([{ ...addon, storage: 'studio', expectedRevision: 'r1', action: 'ALLOW_READ_WRITE' }])
  })

  it('revokes an uninstalled Add-on on an offline folder while preserving the registration', async () => {
    const server = host({ ...studio, directoryVerified: false, laneGrants: [{ ...addon, access: 'READ' }] })
    server.change = () => reply({ changeSharedStorageAddonGrant: 'SAVED' })
    const view = panel()
    fireEvent.click(await view.findByRole('button', { name: 'Add-on shared-folders 권한 회수' }))
    server.folder = { ...server.folder, revision: 'r2', laneGrants: [] }
    fireEvent.click(view.getByRole('button', { name: '회수 확인' }))
    await view.findByText(/Add-on shared-folders 권한을 회수했습니다/)
    expect(server.writes).toEqual([{ installationId: addon.installationId, workerRevision: null,
      storage: 'studio', expectedRevision: 'r1', action: 'REVOKE' }])
    expect(view.getByText(studio.path)).toBeTruthy()
  })

  it('allows explicit revocation without resolving a retired Keeper or an offline directory', async () => {
    const server = host({ ...studio, directoryVerified: false, grants: [{ ...reader, identity: 'REPLACED' }] })
    const view = panel()
    fireEvent.click(await view.findByRole('button', { name: 'composer 권한 회수' }))
    expect(view.queryByRole('button', { name: /변경|할당/ })).toBeNull()
    expect(server.writes).toEqual([])
    server.folder = { ...server.folder, revision: 'r2', grants: [] }
    fireEvent.click(view.getByRole('button', { name: '회수 확인' }))
    await view.findByText(/composer 권한을 회수했습니다/)
    expect(server.candidateReads).toBe(0)
    expect(server.writes).toEqual([{
      storage: 'studio', expectedRevision: 'r1', keeperName: 'composer', keeperRevision: null, action: 'REVOKE',
    }])
    expect(view.getByText(studio.path)).toBeTruthy()
  })

  it('does not submit retained data or claim a write when the latest inventory is unavailable', async () => {
    const server = host()
    const view = panel()
    await choose(view)
    server.inventory = () => reply(null, 503)
    fireEvent.click(view.getByRole('button', { name: '할당 저장' }))
    await view.findByText(/최신 목록을 확인하지 못했습니다/)
    fireEvent.click(view.getByRole('button', { name: 'Keeper 할당' }))
    expect(view.queryByRole('form')).toBeNull()
    expect(server.writes).toHaveLength(1)
  })

  it('discards the selection on refresh even when only the Keeper roster changed', async () => {
    const server = host()
    const view = panel()
    await choose(view)
    server.candidates = [{ keeperName: 'newcomer', keeperRevision: 'newcomer-1' }]
    fireEvent.click(view.getByRole('button', { name: '새로고침' }))
    const add = await view.findByRole('button', { name: 'Keeper 할당' })
    await waitFor(() => expect(add.hasAttribute('disabled')).toBe(false))
    fireEvent.click(add)
    await view.findByRole('option', { name: 'newcomer' })
    expect(view.queryByRole('option', { name: 'composer' })).toBeNull()
    expect(view.getByRole('button', { name: '할당 저장' }).hasAttribute('disabled')).toBe(true)
    expect(server.writes).toEqual([])
  })

  it('stops modifying an old identity on a background read but keeps revocation available', async () => {
    const server = host({ ...studio, grants: [reader] })
    const view = panel()
    fireEvent.click(await view.findByRole('button', { name: 'composer 권한 변경' }))
    await view.findByRole('radio', { name: /읽기 · 추가/ })
    server.folder = { ...studio, grants: [{ ...reader, identity: 'REPLACED' }] }
    await loadSharedStorage('sse')
    await view.findByRole('button', { name: 'composer 권한 회수' })
    expect(view.queryByRole('form')).toBeNull()
    expect(server.writes).toEqual([])
  })

  it.each([
    ['REGISTRATION_CHANGED', /다른 변경/],
    ['KEEPER_CHANGED', /ID 또는 도구 설정/],
    ['DIRECTORY_UNAVAILABLE', /등록된 폴더를 확인/],
    ['SAVED', /저장 후 권한이 달라졌습니다/],
  ] as const)('checks the inventory after %s and never replays the edit', async (outcome, message) => {
    const server = host()
    server.change = () => reply({ changeSharedStorageGrant: outcome })
    const view = panel()
    await choose(view)
    fireEvent.click(view.getByRole('button', { name: '할당 저장' }))
    expect((await view.findByRole('alert')).textContent).toMatch(message)
    expect(server.reads).toBe(2)
    expect(server.writes).toHaveLength(1)
  })

  it('sends once while pending and shows the new inventory even if the reply was lost', async () => {
    const server = host()
    let finish!: (response: Response) => void
    const pending = new Promise<Response>(resolve => { finish = resolve })
    server.change = () => pending
    const view = panel()
    await choose(view)
    const form = view.getByRole('form')
    fireEvent.submit(form)
    fireEvent.submit(form)
    await waitFor(() => expect(server.writes).toHaveLength(1))
    server.folder = { ...studio, revision: 'r2', grants: [reader] }
    finish(reply(null, 503))
    await view.findByText(/저장 결과를 확인할 수 없습니다/)
    expect(view.getByRole('link', { name: 'composer' })).toBeTruthy()
    expect(server.writes).toHaveLength(1)
  })

  it('leaves a timed-out mutation unconfirmed and reads back once without submitting twice', async () => {
    const server = host({ ...studio, grants: [reader] })
    server.change = () => new Promise<Response>(() => {})
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    const receipt = saveGrant({ storage: 'studio', expectedRevision: 'r1', keeperName: 'composer', action: 'REVOKE' })
    await vi.advanceTimersByTimeAsync(DEFAULT_POST_TIMEOUT_MS)
    expect(await receipt).toMatchObject({ saved: false, text: expect.stringContaining('저장 결과를 확인할 수 없습니다') })
    expect(server.writes).toHaveLength(1)
    expect(server.reads).toBe(1)
  })

  it('keeps a shared account read-only and rejects a worker edit before dispatch', async () => {
    authSession.value = makeSignedInSession({ contentAccess: 'shared_read_only' })
    const server = host({ ...studio, grants: [reader] })
    const view = panel()
    await view.findByText(studio.path)
    expect(view.queryByRole('button', { name: /권한|할당/ })).toBeNull()
    const edit: GrantEdit = { storage: 'studio', expectedRevision: 'r1', keeperName: 'composer', action: 'REVOKE' }
    expect(await saveGrant(edit)).toBeNull()
    authSession.value = makeSignedInSession({ role: 'worker' })
    bumpSessionEpoch()
    expect(await saveGrant(edit)).toBeNull()
    expect(server.writes).toHaveLength(0)
    expect(server.candidateReads).toBe(0)
  })

  it('scopes keeper-list load error role="alert" to the message text, leaving the retry button outside', async () => {
    const server = host()
    server.candidatesReply = () => reply(null, 500)
    const view = panel()
    fireEvent.click(await view.findByRole('button', { name: 'Keeper 할당' }))

    const alert = await view.findByRole('alert')
    const retryBtn = view.getByRole('button', { name: '다시 불러오기' })
    expect(alert.textContent).toContain('Keeper 목록을 읽지 못했습니다.')
    expect(alert.contains(retryBtn)).toBe(false)

    server.candidatesReply = () => reply({ sharedStorageCandidates: server.candidates })
    fireEvent.click(retryBtn)
    await view.findByRole('option', { name: 'composer' })
    expect(server.candidateReads).toBe(2)
  })
})

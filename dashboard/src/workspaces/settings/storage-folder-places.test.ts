import { cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { loadSharedStorage, type SharedFolder, type StoragePreset } from '../shared-storage'
import { SharedStoragePanel } from './shared-storage-panel'
import { registerPresetFolder, removeSharedFolder } from './storage-grants'

const icloudPreset: StoragePreset = {
  presetId: 'icloud',
  provider: 'ICLOUD',
  accountLabel: null,
  defaultName: 'icloud',
  targetPath: '/Users/operator/Library/Mobile Documents/com~apple~CloudDocs/MASC',
  directoryExists: false,
  registeredName: null,
  defaultNameTaken: false,
}

const localPreset: StoragePreset = {
  presetId: 'local',
  provider: 'LOCAL',
  accountLabel: null,
  defaultName: 'shared',
  targetPath: '/Users/operator/MASC-Shared',
  directoryExists: true,
  registeredName: null,
  defaultNameTaken: false,
}

const gdrivePreset: StoragePreset = {
  presetId: 'google-drive',
  provider: 'GOOGLE_DRIVE',
  accountLabel: 'team@example.com',
  defaultName: 'gdrive',
  targetPath: '/Users/operator/Library/CloudStorage/GoogleDrive-team@example.com/My Drive/MASC',
  directoryExists: false,
  registeredName: null,
  defaultNameTaken: false,
}

function reply(data: unknown, status = 200) {
  return new Response(JSON.stringify({ data }), { status, headers: { 'Content-Type': 'application/json' } })
}

function setupHost(initialFolders: SharedFolder[] = [], initialPresets: StoragePreset[] = [icloudPreset, localPreset]) {
  const state = {
    folders: [...initialFolders],
    presets: [...initialPresets],
    writes: [] as Array<{ readonly op: string; readonly variables: Record<string, unknown> }>,
    tokens: [] as Array<string | null>,
    registerReply: () => reply({ registerSharedStoragePreset: 'REGISTERED' }),
    removeReply: () => reply({ removeSharedStorage: 'REMOVED' }),
  }
  vi.stubGlobal('fetch', async (request: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(String(request), 'http://localhost')
    if (url.pathname !== '/graphql') return reply(null, 404)
    if (init?.method === 'POST') {
      const body = JSON.parse(String(init.body)) as {
        readonly query?: string
        readonly variables: Record<string, unknown>
      }
      state.tokens.push(new Headers(init.headers).get('x-masc-csrf-token'))
      if (body.query?.includes('removeSharedStorage')) {
        state.writes.push({ op: 'remove', variables: body.variables })
        return state.removeReply()
      }
      state.writes.push({ op: 'register', variables: body.variables })
      return state.registerReply()
    }
    return reply({
      sharedStorage: state.folders,
      sharedStorageAddons: [],
      sharedStoragePresets: state.presets,
    })
  })
  return state
}

describe('The places a shared folder can be connected in, and disconnecting one', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession()
  })

  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    resetAuthStateForTests()
  })

  it('connects a detected cloud preset in one click and updates both registered list and preset badge', async () => {
    const server = setupHost([], [icloudPreset, gdrivePreset, localPreset])
    server.registerReply = () => {
      server.folders = [{
        backend: 'LOCAL',
        s3: null,
        name: 'icloud',
        path: icloudPreset.targetPath,
        revision: 'rev-1',
        directoryVerified: true,
        grants: [],
        laneGrants: [], volume: null,
      }]
      server.presets = [
        { ...icloudPreset, directoryExists: true, registeredName: 'icloud', defaultNameTaken: true },
        gdrivePreset,
        localPreset,
      ]
      return reply({ registerSharedStoragePreset: 'REGISTERED' })
    }
    const view = render(html`<${SharedStoragePanel} />`)
    const quick = within(await view.findByRole('region', { name: '폴더 연결' }))
    expect(quick.getByText('iCloud Drive')).toBeTruthy()
    expect(quick.getByText('team@example.com')).toBeTruthy()
    expect(quick.getByText('로컬 공용 폴더')).toBeTruthy()

    expect(quick.getByRole('button', { name: 'Google Drive (team@example.com) 연결' })).toBeTruthy()
    fireEvent.click(quick.getByRole('button', { name: 'iCloud Drive 연결' }))
    await view.findByText(/icloud 공유 폴더를 연결했습니다/)
    expect(server.writes).toEqual([{
      op: 'register',
      variables: { presetId: 'icloud', name: 'icloud', subfolder: null },
    }])
    expect(server.tokens).toEqual(['csrf-test-token'])
    expect(quick.getByText('연결됨 · icloud')).toBeTruthy()
    expect(view.getByRole('article', { name: 'icloud' })).toBeTruthy()
  })

  it('registers a custom named subfolder inside a server-approved preset and keeps form open on conflict', async () => {
    const server = setupHost([], [icloudPreset, localPreset])
    server.registerReply = () => reply({ registerSharedStoragePreset: 'ALREADY_REGISTERED' })
    const view = render(html`<${SharedStoragePanel} />`)
    fireEvent.click(await view.findByRole('button', { name: '로컬 공용 폴더 이름 정해서 연결' }))
    const form = within(view.getByRole('form', { name: '로컬 공용 폴더 이름과 하위 폴더' }))
    expect((form.getByRole('textbox', { name: '이름' }) as HTMLInputElement).value).toBe('shared')
    fireEvent.input(form.getByRole('textbox', { name: '이름' }), { target: { value: 'studio' } })
    fireEvent.input(form.getByRole('textbox', { name: '하위 폴더 (선택)' }), { target: { value: '작업실' } })
    expect(form.getByText(`${localPreset.targetPath}/작업실`)).toBeTruthy()

    fireEvent.click(form.getByRole('button', { name: '폴더 연결' }))
    await view.findByText(/studio 이름은 이미 등록되어 있습니다/)
    expect(view.getByRole('form', { name: '로컬 공용 폴더 이름과 하위 폴더' })).toBeTruthy()

    server.registerReply = () => {
      server.folders = [{
        backend: 'LOCAL',
        s3: null,
        name: 'studio',
        path: `${localPreset.targetPath}/작업실`,
        revision: 'rev-studio',
        directoryVerified: true,
        grants: [],
        laneGrants: [], volume: null,
      }]
      return reply({ registerSharedStoragePreset: 'REGISTERED' })
    }
    fireEvent.click(form.getByRole('button', { name: '폴더 연결' }))
    await view.findByText(/studio 공유 폴더를 연결했습니다/)
    await waitFor(() => expect(view.queryByRole('form', { name: '로컬 공용 폴더 이름과 하위 폴더' })).toBeNull())
    expect(server.writes[1]).toEqual({
      op: 'register',
      variables: { presetId: 'local', name: 'studio', subfolder: '작업실' },
    })
  })

  it('keeps the displayed cloud folder name when another account changes the default order', async () => {
    const server = setupHost([], [gdrivePreset])
    server.registerReply = () => {
      const name = String(server.writes[0]?.variables.name ?? 'gdrive-2')
      server.folders = [{
        backend: 'LOCAL', s3: null,
        name, path: gdrivePreset.targetPath, revision: 'rev-new',
        directoryVerified: true, grants: [], laneGrants: [], volume: null,
      }]
      server.presets = [{ ...gdrivePreset, defaultName: 'gdrive-2', registeredName: name }]
      return reply({ registerSharedStoragePreset: 'REGISTERED' })
    }
    const view = render(html`<${SharedStoragePanel} />`)
    fireEvent.click(await view.findByRole('button', { name: 'Google Drive (team@example.com) 연결' }))
    await waitFor(() => expect(server.writes).toHaveLength(1))
    expect(server.writes[0]?.variables.name).toBe('gdrive')
    await view.findByText(/gdrive 공유 폴더를 연결했습니다/)
  })

  it('keeps the custom form open if another change replaced the same name with a different folder', async () => {
    const server = setupHost([], [localPreset])
    server.registerReply = () => {
      server.folders = [{
        backend: 'LOCAL', s3: null,
        name: 'studio', path: localPreset.targetPath + '/other', revision: 'rev-replaced',
        directoryVerified: true, grants: [], laneGrants: [], volume: null,
      }]
      return reply({ registerSharedStoragePreset: 'REGISTERED' })
    }
    const view = render(html`<${SharedStoragePanel} />`)
    fireEvent.click(await view.findByRole('button', { name: '로컬 공용 폴더 이름 정해서 연결' }))
    const form = within(view.getByRole('form', { name: '로컬 공용 폴더 이름과 하위 폴더' }))
    fireEvent.input(form.getByRole('textbox', { name: '이름' }), { target: { value: 'studio' } })
    fireEvent.input(form.getByRole('textbox', { name: '하위 폴더 (선택)' }), { target: { value: 'renders' } })
    fireEvent.click(form.getByRole('button', { name: '폴더 연결' }))
    await view.findByRole('article', { name: 'studio' })
    expect(view.queryByText(/studio 공유 폴더를 연결했습니다/)).toBeNull()
    expect((await view.findByRole('alert')).textContent).toMatch(/목록이 달라졌습니다/)
    expect(view.getByRole('form', { name: '로컬 공용 폴더 이름과 하위 폴더' })).toBeTruthy()
    expect(server.writes).toHaveLength(1)
  })

  it('disconnects an offline folder with two-step confirmation and CAS revision check', async () => {
    const offline: SharedFolder = {
      backend: 'LOCAL',
      s3: null,
      name: 'icloud',
      path: icloudPreset.targetPath,
      revision: 'rev-offline',
      directoryVerified: false,
      grants: [],
      laneGrants: [], volume: null,
    }
    const server = setupHost([offline], [{ ...icloudPreset, registeredName: 'icloud', defaultNameTaken: true }])
    server.removeReply = () => reply({ removeSharedStorage: 'REGISTRATION_CHANGED' })
    const view = render(html`<${SharedStoragePanel} />`)
    fireEvent.click(await view.findByRole('button', { name: 'icloud 연결 해제' }))
    const confirmRegion = within(view.getByRole('region', { name: 'icloud 연결 해제 확인' }))
    fireEvent.click(confirmRegion.getByRole('button', { name: '해제 확인' }))
    await view.findByText(/다른 변경이 있어 연결을 해제하지 않았습니다/)
    expect(server.writes).toEqual([{
      op: 'remove',
      variables: { storage: 'icloud', expectedRevision: 'rev-offline' },
    }])

    server.removeReply = () => {
      server.folders = []
      server.presets = [icloudPreset]
      return reply({ removeSharedStorage: 'REMOVED' })
    }
    fireEvent.click(view.getByRole('button', { name: 'icloud 연결 해제' }))
    fireEvent.click(view.getByRole('button', { name: '해제 확인' }))
    await view.findByText(/icloud 공유 폴더 연결을 해제했습니다/)
    expect(view.queryByRole('article', { name: 'icloud' })).toBeNull()
  })

  it.each([
    ['PRESET_UNAVAILABLE', /연결 위치를 서버에서 확인할 수 없습니다/],
    ['INVALID_NAME', /영문 소문자/],
    ['INVALID_SUBFOLDER', /하위 폴더 이름/],
    ['DIRECTORY_UNAVAILABLE', /폴더를 생성하거나 확인할 수 없습니다/],
    ['UNCONFIRMED', /연결 결과를 확인할 수 없습니다/],
  ] as const)('reports honest failure on %s without retrying', async (outcome, pattern) => {
    const server = setupHost([], [localPreset])
    server.registerReply = () => reply({ registerSharedStoragePreset: outcome })
    const view = render(html`<${SharedStoragePanel} />`)
    fireEvent.click(await view.findByRole('button', { name: '로컬 공용 폴더 연결' }))
    expect((await view.findByRole('alert')).textContent).toMatch(pattern)
    expect(server.writes).toHaveLength(1)
  })

  it('shows no places and no disconnect for read-only, worker, keeper-filtered, and addon views', async () => {
    const folder: SharedFolder = {
      backend: 'LOCAL',
      s3: null,
      name: 'shared',
      path: localPreset.targetPath,
      revision: 'rev-1',
      directoryVerified: true,
      grants: [{ keeperName: 'composer', access: 'READ', identity: 'CURRENT' }],
      laneGrants: [], volume: null,
    }
    const server = setupHost([folder], [localPreset])

    const keeperView = render(html`<${SharedStoragePanel} keeper="composer" />`)
    await keeperView.findByText(localPreset.targetPath)
    expect(keeperView.queryByRole('region', { name: '폴더 연결' })).toBeNull()
    expect(keeperView.queryByRole('button', { name: 'shared 연결 해제' })).toBeNull()
    keeperView.unmount()

    const addonView = render(html`<${SharedStoragePanel} addon=${{ installationId: 'review', workerRevision: 'w1' }} />`)
    await addonView.findByText(localPreset.targetPath)
    expect(addonView.queryByRole('region', { name: '폴더 연결' })).toBeNull()
    expect(addonView.queryByRole('button', { name: 'shared 연결 해제' })).toBeNull()
    addonView.unmount()

    authSession.value = makeSignedInSession({ contentAccess: 'shared_read_only' })
    const roView = render(html`<${SharedStoragePanel} />`)
    await roView.findByText(localPreset.targetPath)
    expect(roView.queryByRole('region', { name: '폴더 연결' })).toBeNull()
    expect(roView.queryByRole('button', { name: 'shared 연결 해제' })).toBeNull()
    expect(await registerPresetFolder({ presetId: 'local', name: 'shared', expectedPath: localPreset.targetPath })).toBeNull()
    expect(await removeSharedFolder({ storage: 'shared', expectedRevision: 'rev-1' })).toBeNull()

    authSession.value = makeSignedInSession({ role: 'worker' })
    bumpSessionEpoch()
    expect(await registerPresetFolder({ presetId: 'local', name: 'shared', expectedPath: localPreset.targetPath })).toBeNull()
    expect(await removeSharedFolder({ storage: 'shared', expectedRevision: 'rev-1' })).toBeNull()
    expect(server.writes).toHaveLength(0)
  })

  it('takes a subfolder of at most 64 UTF-8 bytes, keeps cancel usable while stale, and closes the form with its place', async () => {
    const server = setupHost([], [icloudPreset, localPreset])
    const served = globalThis.fetch
    const view = render(html`<${SharedStoragePanel} />`)
    fireEvent.click(await view.findByRole('button', { name: 'iCloud Drive 이름 정해서 연결' }))
    const form = within(view.getByRole('form', { name: 'iCloud Drive 이름과 하위 폴더' }))
    fireEvent.input(form.getByRole('textbox', { name: '이름' }), { target: { value: 'studio' } })
    // 22 Korean syllables = 66 UTF-8 bytes (> 64 byte server limit, < 64 UTF-16 units)
    fireEvent.input(form.getByRole('textbox', { name: '하위 폴더 (선택)' }), { target: { value: '가'.repeat(22) } })
    expect(form.getByRole('button', { name: '폴더 연결' }).hasAttribute('disabled')).toBe(true)
    fireEvent.input(form.getByRole('textbox', { name: '하위 폴더 (선택)' }), { target: { value: '작업실' } })
    expect(form.getByRole('button', { name: '폴더 연결' }).hasAttribute('disabled')).toBe(false)

    // After a failed refresh nothing can be sent, but the form can still be closed.
    vi.stubGlobal('fetch', async () => reply(null, 503))
    await loadSharedStorage('manual')
    await view.findByText(/마지막 조회.*갱신 실패/)
    expect(form.getByRole('button', { name: '폴더 연결' }).hasAttribute('disabled')).toBe(true)
    expect(form.getByRole('button', { name: '취소' }).hasAttribute('disabled')).toBe(false)

    // The form belongs to its row, so it cannot end up connecting another place.
    vi.stubGlobal('fetch', served)
    server.presets = [localPreset]
    await loadSharedStorage('manual')
    await waitFor(() => expect(view.queryByRole('form')).toBeNull())
    expect(view.queryByText('iCloud Drive')).toBeNull()
    expect(server.writes).toHaveLength(0)
  })

  it('says what came of a press even when its place is gone from the list', async () => {
    const server = setupHost([], [icloudPreset, gdrivePreset])
    server.registerReply = () => {
      server.presets = [icloudPreset]
      return reply({ registerSharedStoragePreset: 'PRESET_UNAVAILABLE' })
    }
    const view = render(html`<${SharedStoragePanel} />`)
    fireEvent.click(await view.findByRole('button', { name: 'Google Drive (team@example.com) 연결' }))
    const places = within(view.getByRole('region', { name: '폴더 연결' }))
    expect((await places.findByRole('alert')).textContent?.trim()).not.toBe('')
    expect(places.queryByText('team@example.com')).toBeNull()
  })

  it('names the desktop apps the server has not found, once its list is in', async () => {
    vi.stubGlobal('fetch', vi.fn(() => new Promise(() => {})))
    const waiting = render(html`<${SharedStoragePanel} />`)
    expect(within(await waiting.findByRole('region', { name: '폴더 연결' })).queryByText(/데스크톱 앱/)).toBeNull()
    waiting.unmount()
    resourceCache.clearAll()

    setupHost([], [icloudPreset, gdrivePreset])
    const view = render(html`<${SharedStoragePanel} />`)
    const places = within(await view.findByRole('region', { name: '폴더 연결' }))
    expect(await places.findByText('Dropbox · OneDrive')).toBeTruthy()
    expect(places.getByText(/데스크톱 앱/).textContent).not.toContain('Linux')
  })

  it('leaves one way to connect while a name is being typed, and asks a connected place for a subfolder', async () => {
    const server = setupHost([], [icloudPreset, { ...localPreset, directoryExists: true, registeredName: 'shared', defaultNameTaken: true }])
    server.folders = [{
      backend: 'LOCAL', s3: null, name: 'shared', path: localPreset.targetPath, revision: 'rev-1',
      directoryVerified: true, grants: [], laneGrants: [], volume: null,
    }]
    const view = render(html`<${SharedStoragePanel} />`)
    fireEvent.click(await view.findByRole('button', { name: 'iCloud Drive 이름 정해서 연결' }))
    expect(view.queryByRole('button', { name: 'iCloud Drive 연결' })).toBeNull()

    fireEvent.click(view.getByRole('button', { name: '로컬 공용 폴더 하위 폴더 연결' }))
    const form = within(view.getByRole('form', { name: '로컬 공용 폴더 이름과 하위 폴더' }))
    fireEvent.input(form.getByRole('textbox', { name: '이름' }), { target: { value: 'studio' } })
    const connect = form.getByRole('button', { name: '폴더 연결' })
    expect(connect.hasAttribute('disabled')).toBe(true)
    fireEvent.input(form.getByRole('textbox', { name: '하위 폴더' }), { target: { value: '.git' } })
    expect(form.getByText(/쓸 수 없습니다/)).toBeTruthy()
    fireEvent.input(form.getByRole('textbox', { name: '하위 폴더' }), { target: { value: 'renders' } })
    expect(connect.hasAttribute('disabled')).toBe(false)
  })

  it('connects a writable external drive preset and renders Linux XDG fallback labels distinctly', async () => {
    const externalPreset: StoragePreset = {
      presetId: 'external-0123456789ab',
      provider: 'EXTERNAL_DRIVE',
      accountLabel: 'Studio SSD',
      defaultName: 'external',
      targetPath: '/Volumes/Studio SSD/MASC',
      directoryExists: false,
      registeredName: null,
      defaultNameTaken: false,
    }
    const xdgPreset: StoragePreset = {
      presetId: 'local-xdg',
      provider: 'LOCAL',
      accountLabel: 'XDG',
      defaultName: 'shared',
      targetPath: '/var/lib/masc/xdg/masc-shared',
      directoryExists: false,
      registeredName: null,
      defaultNameTaken: false,
    }
    const server = setupHost([], [externalPreset, xdgPreset])
    server.registerReply = () => {
      server.folders = [{
        backend: 'LOCAL',
        s3: null,
        name: 'external',
        path: externalPreset.targetPath,
        revision: 'rev-ext',
        directoryVerified: true,
        grants: [],
        laneGrants: [], volume: null,
      }]
      server.presets = [
        { ...externalPreset, directoryExists: true, registeredName: 'external', defaultNameTaken: true },
        xdgPreset,
      ]
      return reply({ registerSharedStoragePreset: 'REGISTERED' })
    }
    const view = render(html`<${SharedStoragePanel} />`)
    const quick = within(await view.findByRole('region', { name: '폴더 연결' }))
    expect(quick.getByText('외장 드라이브')).toBeTruthy()
    expect(quick.getByText('Studio SSD')).toBeTruthy()
    expect(quick.getByText('XDG')).toBeTruthy()
    fireEvent.click(quick.getByRole('button', { name: '외장 드라이브 (Studio SSD) 연결' }))
    await view.findByText(/external 공유 폴더를 연결했습니다/)
    expect(server.writes).toEqual([{
      op: 'register',
      variables: { presetId: externalPreset.presetId, name: 'external', subfolder: null },
    }])
    expect(quick.getByText('연결됨 · external')).toBeTruthy()
  })

  it.each([false, true])('checks an unverified external registration even when directoryExists is %s', async exists => {
    const drive: StoragePreset = {
      presetId: 'external-0123456789ab', provider: 'EXTERNAL_DRIVE', accountLabel: 'Studio SSD',
      defaultName: 'external', targetPath: '/Volumes/Studio SSD/MASC',
      directoryExists: false, registeredName: null, defaultNameTaken: false,
    }
    const server = setupHost([], [drive])
    server.registerReply = () => {
      server.folders = [{
        backend: 'LOCAL', s3: null,
        name: 'external', path: drive.targetPath, revision: 'rev-offline',
        directoryVerified: false, grants: [], laneGrants: [], volume: null,
      }]
      server.presets = [{ ...drive, directoryExists: exists, registeredName: 'external', defaultNameTaken: true }]
      return reply({ registerSharedStoragePreset: 'REGISTERED' })
    }
    const view = render(html`<${SharedStoragePanel} />`)
    const quick = within(await view.findByRole('region', { name: '폴더 연결' }))
    fireEvent.click(quick.getByRole('button', { name: '외장 드라이브 (Studio SSD) 연결' }))
    const folder = within(await view.findByRole('article', { name: 'external' }))
    expect(folder.getByText('경로 확인 필요')).toBeTruthy()
    expect(folder.getByRole('button', { name: 'external 연결 해제' })).toBeTruthy()
    expect(quick.queryByRole('button', { name: /하위 폴더 연결$/ })).toBeNull()
    expect(quick.queryByText('연결됨 · external')).toBeNull()
    expect(quick.getByText('경로 확인 필요 · external')).toBeTruthy()
    expect(view.queryByText(/external 공유 폴더를 연결했습니다/)).toBeNull()
    expect((await view.findByRole('alert')).textContent).toContain('경로')
    expect(server.writes).toHaveLength(1)

    server.folders = [{ ...server.folders[0]!, directoryVerified: true }]
    server.presets = [{ ...server.presets[0]!, directoryExists: true }]
    fireEvent.click(view.getByRole('button', { name: '새로고침' }))
    expect(await quick.findByText('연결됨 · external')).toBeTruthy()
    expect(view.queryByRole('alert')).toBeNull()
    expect(quick.getByRole('button', { name: /하위 폴더 연결$/ })).toBeTruthy()
    expect(server.writes).toHaveLength(1)
  })
})

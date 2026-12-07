import { html } from 'htm/preact'
import { render } from 'preact'
import { act } from 'preact/test-utils'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { currentSessionEpoch } from '../../core/auth'
import { observedAbsent, observedLoading, observedValue, type Observed } from '../../core/resource-cache'
import type { LaneAddonsPayload } from '../../workspaces/runtime/types'
import { MusicOpenButton } from './music-open'

const music = vi.hoisted(() => {
  const state: { lane: { instance_id: string; incarnation: string } | undefined } = { lane: undefined }
  return { command: vi.fn(), state }
})
const addons = vi.hoisted(() => ({ read: vi.fn() }))
const router = vi.hoisted(() => ({ navigate: vi.fn() }))

vi.mock('../../api/music', () => ({
  useMusicInstallation: () => 'active',
  bindMusicCommands: async () => music.command,
  activeMusicCapability: () =>
    music.state.lane === undefined ? undefined : { state: 'active', revision: 'a'.repeat(64), lane: music.state.lane },
  musicBytesToBase64: () => 'Ynl0ZXM=',
}))
vi.mock('../../workspaces/runtime/addon-address', async (importOriginal) => ({
  ...(await importOriginal<typeof import('../../workspaces/runtime/addon-address')>()),
  readLaneAddons: addons.read,
}))
vi.mock('../../routes/router', () => ({ navigate: router.navigate }))

const worker = 'music-worker'
const declared: LaneAddonsPayload = {
  configuration: {
    directory: '/cfg/lane-addons',
    complete: true,
    issues: [],
    declarations: [{
      id: 'studio-a',
      source_path: '/cfg/lane-addons/studio-a.toml',
      enabled: true,
      instance_id: worker,
      source_revision: null,
      desired_revision: null,
      application: { kind: 'applied', instance_id: worker },
      title: null,
      ui_category: null,
    }],
  },
  instances: [],
  rows: [],
  coverage: [],
}

describe('MusicOpenButton', () => {
  let container: HTMLDivElement
  const bytes = vi.fn(() => new Uint8Array([1, 2, 3]))
  const press = async () => {
    const button = Array.from(container.querySelectorAll('button')).find((entry) => entry.textContent?.trim() === 'Music에서 열기')
    expect(button).toBeDefined()
    await act(() => button!.click())
  }

  beforeEach(() => {
    container = document.createElement('div')
    document.body.append(container)
    music.state.lane = { instance_id: worker, incarnation: worker }
    music.command.mockResolvedValue({ id: 'p1' })
    render(html`<${MusicOpenButton} name="song" epoch=${currentSessionEpoch()} bytes=${bytes} fallbackExtension=".mid" />`, container)
  })

  afterEach(() => {
    render(null, container)
    container.remove()
    vi.clearAllMocks()
  })

  it('imports the score and opens the studio under the installation that holds the lane', async () => {
    addons.read.mockResolvedValue(observedValue(declared))
    await press()
    await vi.waitFor(() => expect(router.navigate).toHaveBeenCalledWith('/runtime/addons/studio-a/studio?project=p1'))
    expect(music.command).toHaveBeenCalledWith({ op: 'import', name: 'song.mid', data: 'Ynl0ZXM=' })
    // A click reads the list as it is now, past any cached read.
    expect(addons.read).toHaveBeenCalledWith('manual')
  })

  const failedRead: Observed<LaneAddonsPayload> = {
    kind: 'failed',
    retryable: true,
    error: { kind: 'timeout', status: null, code: null, message: 'GET /api/v1/lane-addons timed out', retryable: true },
  }
  const noHolder: LaneAddonsPayload = { configuration: null, instances: [], rows: [], coverage: [] }

  it.each([
    ['the Add-on list is not read yet', () => addons.read.mockResolvedValue(observedLoading()), '아직 읽지 못해'],
    ['the server reports no Add-on list', () => addons.read.mockResolvedValue(observedAbsent()), '알려 주지 않아'],
    ['the server says why it has no Add-on list', () => addons.read.mockResolvedValue(observedAbsent('lane add-ons are off')), 'lane add-ons are off'],
    ['the Add-on list read failed', () => addons.read.mockResolvedValue(failedRead), 'GET /api/v1/lane-addons timed out'],
    ['no installation holds the lane', () => addons.read.mockResolvedValue(observedValue(noHolder)), '설치를 찾지 못해'],
    ['no Music lane is active', () => { music.state.lane = undefined }, '실행 중인 Music Studio Lane 이 없어'],
  ])('imports nothing and says why when %s', async (_case, arrange, reason) => {
    arrange()
    await press()
    await vi.waitFor(() => expect(container.querySelector('[role="alert"]')?.textContent).toContain(reason))
    expect(bytes).not.toHaveBeenCalled()
    expect(music.command).not.toHaveBeenCalled()
    expect(router.navigate).not.toHaveBeenCalled()
  })

  it.each([
    ['loading, with nothing read before', () => observedLoading<LaneAddonsPayload>()],
    ['the list from before the press, marked stale', () => observedValue<LaneAddonsPayload>({ ...declared, configuration: null }, 1, true)],
  ])('joins the current read when its own answers %s, and opens the studio', async (_case, leftBehind) => {
    addons.read.mockResolvedValueOnce(leftBehind()).mockResolvedValueOnce(observedValue(declared))
    await press()
    await vi.waitFor(() => expect(router.navigate).toHaveBeenCalledWith('/runtime/addons/studio-a/studio?project=p1'))
    expect(addons.read.mock.calls).toEqual([['manual'], ['mount']])
  })

  it('imports nothing when its view closes while the Add-on list is read', async () => {
    let answer: (observed: Observed<LaneAddonsPayload>) => void = () => {}
    addons.read.mockReturnValue(new Promise<Observed<LaneAddonsPayload>>((resolve) => { answer = resolve }))
    await press()
    await vi.waitFor(() => expect(addons.read).toHaveBeenCalled())
    await act(() => render(null, container))
    await act(async () => answer(observedValue(declared)))
    expect(bytes).not.toHaveBeenCalled()
    expect(music.command).not.toHaveBeenCalled()
    expect(router.navigate).not.toHaveBeenCalled()
  })
})

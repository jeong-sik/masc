import { html } from 'htm/preact'
import { render } from 'preact'
import { act } from 'preact/test-utils'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { currentSessionEpoch } from '../../core/auth'
import { observedAbsent, observedValue } from '../../core/resource-cache'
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
  })

  it('imports nothing when the Add-on list cannot be read', async () => {
    addons.read.mockResolvedValue(observedAbsent())
    await press()
    await vi.waitFor(() => expect(container.querySelector('[role="alert"]')?.textContent).toContain('가져오지 않았습니다'))
    expect(bytes).not.toHaveBeenCalled()
    expect(music.command).not.toHaveBeenCalled()
    expect(router.navigate).not.toHaveBeenCalled()
  })

  it('imports nothing when no Music lane is active', async () => {
    music.state.lane = undefined
    addons.read.mockResolvedValue(observedValue(declared))
    await press()
    await vi.waitFor(() => expect(container.querySelector('[role="alert"]')?.textContent).toContain('가져오지 않았습니다'))
    expect(music.command).not.toHaveBeenCalled()
    expect(router.navigate).not.toHaveBeenCalled()
  })
})

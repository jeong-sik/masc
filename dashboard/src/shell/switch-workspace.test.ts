import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../core/auth'
import { makePlayerSession, makeSignedInSession } from '../test-support/auth-session'

const mockStartObserverStream = vi.fn((..._args: unknown[]) => Promise.resolve())
const mockRefreshPendingHitl = vi.fn((..._args: unknown[]) => Promise.resolve())
const mockRefreshShellNotifications = vi.fn((..._args: unknown[]) => Promise.resolve())
const mockReadLaneAddons = vi.fn((..._args: unknown[]) => Promise.resolve())

vi.mock('../core/observer', () => ({
  startObserverStream: (...args: unknown[]) => mockStartObserverStream(...args),
}))

vi.mock('./shell-state', () => ({
  refreshPendingHitl: (...args: unknown[]) => mockRefreshPendingHitl(...args),
}))

vi.mock('./notifications/install', () => ({
  refreshShellNotifications: (...args: unknown[]) => mockRefreshShellNotifications(...args),
}))

vi.mock('../workspaces/runtime/addon-address', () => ({
  readLaneAddons: (...args: unknown[]) => mockReadLaneAddons(...args),
}))

import { startMemberWorkspace } from './switch-workspace'

async function flushAsync(): Promise<void> {
  await new Promise((resolve) => setTimeout(resolve, 0))
}

describe('startMemberWorkspace lazy addon-address epoch guard', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    vi.clearAllMocks()
    authSession.value = makeSignedInSession({ role: 'admin' })
  })

  afterEach(() => {
    resetAuthStateForTests()
  })

  it('calls readLaneAddons("mount") when session epoch and member access remain valid', async () => {
    startMemberWorkspace()
    await flushAsync()

    expect(mockStartObserverStream).toHaveBeenCalledTimes(1)
    expect(mockRefreshPendingHitl).toHaveBeenCalledTimes(1)
    expect(mockRefreshShellNotifications).toHaveBeenCalledWith('mount')
    expect(mockReadLaneAddons).toHaveBeenCalledTimes(1)
    expect(mockReadLaneAddons).toHaveBeenCalledWith('mount')
  })

  it('skips readLaneAddons when the session epoch advances before the lazy chunk settles', async () => {
    startMemberWorkspace()
    bumpSessionEpoch()
    await flushAsync()

    expect(mockReadLaneAddons).not.toHaveBeenCalled()
  })

  it('skips readLaneAddons when authSession loses member access before the lazy chunk settles', async () => {
    startMemberWorkspace()
    authSession.value = { kind: 'probing' }
    await flushAsync()

    expect(mockReadLaneAddons).not.toHaveBeenCalled()

    authSession.value = makeSignedInSession({ role: 'worker' })
    startMemberWorkspace()
    authSession.value = makePlayerSession()
    await flushAsync()

    expect(mockReadLaneAddons).not.toHaveBeenCalled()
  })
})

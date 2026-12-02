import { afterEach, describe, expect, it, vi } from 'vitest'

const getMock = vi.hoisted(() => vi.fn())
const apiMutateMock = vi.hoisted(() => vi.fn())

vi.mock('./core', () => ({
  ApiRequestError: class ApiRequestError extends Error {},
  get: getMock,
  post: vi.fn(),
}))

vi.mock('../core/transport', () => ({
  apiMutate: apiMutateMock,
}))

import { clearRuntimeParam, setRuntimeParam, fetchRuntimeProviders } from './dashboard-runtime'

// The server admits these bodies with Server_runtime_param_request, whose
// field is `param_key` (Missing_param_key otherwise). The panel test mocks
// this whole module, so only this file pins the actual request body — the
// original bug shipped `{ key }` and every save 400ed with no test red.
describe('runtime param request bodies', () => {
  afterEach(() => {
    getMock.mockReset()
    apiMutateMock.mockReset()
  })

  it('setRuntimeParam sends param_key and value', async () => {
    apiMutateMock.mockResolvedValue({ ok: true, value: {} })
    await setRuntimeParam('keeper.hitl.thinking_blocks', 3)
    expect(apiMutateMock).toHaveBeenCalledWith('POST', '/api/v1/runtime/params/set', {
      param_key: 'keeper.hitl.thinking_blocks',
      value: 3,
    })
  })

  it('clearRuntimeParam sends param_key', async () => {
    apiMutateMock.mockResolvedValue({ ok: true, value: {} })
    await clearRuntimeParam('keeper.hitl.thinking_blocks')
    expect(apiMutateMock).toHaveBeenCalledWith('POST', '/api/v1/runtime/params/clear', {
      param_key: 'keeper.hitl.thinking_blocks',
    })
  })
})

it('retains declared usage-reader authority in the runtime catalog', async () => {
  getMock.mockResolvedValue({ providers: [
    { provider: 'reported.model', usage_read_configured: true },
    { provider: 'ordinary.model', usage_read_configured: false },
    { provider: 'unknown.model' },
  ] })
  const catalog = await fetchRuntimeProviders()
  expect(catalog.providers.map(row => row.usage_read_configured)).toEqual([true, false, undefined])
})

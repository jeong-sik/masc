import { afterEach, describe, expect, it, vi } from 'vitest'

const getMock = vi.hoisted(() => vi.fn())
const apiGetMock = vi.hoisted(() => vi.fn())
const apiMutateMock = vi.hoisted(() => vi.fn())

vi.mock('./core', () => ({
  ApiRequestError: class ApiRequestError extends Error {},
  get: getMock,
  post: vi.fn(),
}))

vi.mock('../core/transport', () => ({
  apiGet: apiGetMock,
  apiMutate: apiMutateMock,
}))

import { clearRuntimeParam, fetchRuntimeParams, setRuntimeParam, fetchRuntimeProviders } from './dashboard-runtime'

// The server admits these bodies with Server_runtime_param_request, whose
// field is `param_key` (Missing_param_key otherwise). The panel test mocks
// this whole module, so only this file pins the actual request body — the
// original bug shipped `{ key }` and every save 400ed with no test red.
describe('runtime param request bodies', () => {
  afterEach(() => {
    getMock.mockReset()
    apiGetMock.mockReset()
    apiMutateMock.mockReset()
  })

  it('setRuntimeParam sends param_key and value', async () => {
    apiMutateMock.mockResolvedValue({ ok: true, value: { ok: true } })
    await setRuntimeParam('keeper.hitl.thinking_blocks', 3)
    expect(apiMutateMock).toHaveBeenCalledWith('POST', '/api/v1/runtime/params/set', {
      param_key: 'keeper.hitl.thinking_blocks',
      value: 3,
    })
  })

  it('clearRuntimeParam sends param_key', async () => {
    apiMutateMock.mockResolvedValue({ ok: true, value: { ok: true } })
    await clearRuntimeParam('keeper.hitl.thinking_blocks')
    expect(apiMutateMock).toHaveBeenCalledWith('POST', '/api/v1/runtime/params/clear', {
      param_key: 'keeper.hitl.thinking_blocks',
    })
  })

  it('reads configured defaults and the server’s suggested enum values via Query.runtimeParams', async () => {
    const param = {
      key: 'discord.trigger_policy',
      current: 'user_only:1234',
      default: 'mention_only',
      has_override: true,
      meta: { value_type: 'enum', description: 'Trigger', choices: ['mention_only', 'all'] },
    }
    apiGetMock.mockResolvedValue({
      ok: true,
      value: {
        data: {
          runtimeParams: [{
            key: 'discord.trigger_policy',
            current: { __typename: 'RuntimeParamTextValue', textValue: 'user_only:1234' },
            default: { __typename: 'RuntimeParamTextValue', textValue: 'mention_only' },
            hasOverride: true,
            meta: {
              valueType: 'enum',
              description: 'Trigger',
              minValue: null,
              maxValue: null,
              choices: ['mention_only', 'all'],
            },
          }],
        },
      },
    })
    await expect(fetchRuntimeParams()).resolves.toEqual([param])
    expect(apiGetMock).toHaveBeenCalledWith(expect.stringContaining('operationName=dashboardRuntimeParamsQuery'), expect.any(Object))
  })

  it('requires an affirmative write receipt', async () => {
    apiMutateMock.mockResolvedValue({ ok: true, value: { ok: false, error: 'rejected' } })
    await expect(setRuntimeParam('discord.trigger_policy', 'all')).rejects.toBeInstanceOf(Error)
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

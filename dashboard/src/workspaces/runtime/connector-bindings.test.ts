import { describe, expect, it } from 'vitest'
import { bindingReply } from './connector-bindings.test-fixture'
import {
  bindingObservation,
  bindRequestBody,
  canSubmitBind,
  unbindRequestBody,
  type BindForm,
} from './connector-bindings'

const discordForm: BindForm = {
  connectorId: 'discord',
  shape: 'discord',
  targetKind: 'channel',
  targetId: '',
  keeperName: ' luna ',
  trigger: '',
  triggerUserId: '',
  unmentioned: 'passive',
}
const channelForm: BindForm = {
  ...discordForm,
  connectorId: 'telegram',
  shape: 'channel_only',
  targetId: ' C1 ',
  keeperName: 'luna',
}

describe('bindingObservation', () => {
  const connector = 'discord'
  const sent = { target_kind: 'server', target_id: '123', keeper_name: 'luna', trigger: 'all', unmentioned: 'passive' } as const
  const status = bindingReply(connector, 'bind', sent)
  const inspect = (raw: unknown) => bindingObservation(raw, connector, 'bind', sent)

  it('requires exact operation, scope, owner and disposition even on HTTP success', () => {
    expect(inspect({ ok: true })).toBeNull()
    expect(inspect({ ...status, ok: false })).toBeNull()
    for (const change of [
      { action: 'unbind' }, { state: 'pending' }, { connector: 'telegram' }, { target_kind: 'channel' },
      { target_id: '123 ' }, { keeper_name: 'sol' }, { trigger: null }, { unmentioned: 'wake' },
    ]) {
      expect(inspect({ ...status, binding_change: { ...status.binding_change, ...change } })).toBeNull()
    }
  })

  it('distinguishes a later change, unreadable state, gateway health and the row committed', () => {
    expect(inspect({ ...status, error: 'gateway offline' })).toBe('as-written')
    expect(inspect({ ...status, configured_targets: [] })).toBe('different')
    expect(inspect({ ...status, configured_targets: [{ ...sent, trigger: 'mention_only' }] })).toBe('different')
    expect(inspect({ ...status, configured_targets: [sent, sent] })).toBe('unavailable')
    expect(inspect({ ...status, binding_store_read_ok: false })).toBe('unavailable')
    expect(inspect({ ...status, channel: 'other' })).toBe('unavailable')
  })

  it('checks the exact stored id and scope even when a channel has the same name as a server', () => {
    const target = { target_kind: 'server', target_id: '123', keeper_name: 'luna' } as const
    const gone = bindingReply(connector, 'unbind', target)
    const check = (patch: unknown[]) => bindingObservation({ ...gone, configured_targets: patch }, connector, 'unbind', target)
    expect(check([{ ...sent, target_kind: 'channel' }])).toBe('as-written')
    expect(check([{ ...sent, keeper_name: 'sol' }])).toBe('different')
    expect(check([{}])).toBe('unavailable')
    expect(bindingObservation({ ...gone, binding_store_read_ok: false }, connector, 'unbind', target)).toBe('unavailable')
  })
})

describe('bindRequestBody', () => {
  it('sends the channel body to a connector that binds channels only', () => {
    expect(bindRequestBody(channelForm)).toEqual({ channel_id: 'C1', keeper_name: 'luna' })
  })

  it('names the kind and the stance for Discord, and leaves trigger out when it inherits', () => {
    expect(bindRequestBody({ ...discordForm, targetKind: 'server', targetId: ' 2002 ' })).toEqual({
      target_kind: 'server',
      target_id: '2002',
      keeper_name: 'luna',
      unmentioned: 'passive',
    })
    expect(bindRequestBody({ ...discordForm, targetId: '1001', trigger: 'all', unmentioned: 'ignore' })).toEqual({
      target_kind: 'channel',
      target_id: '1001',
      keeper_name: 'luna',
      trigger: 'all',
      unmentioned: 'ignore',
    })
  })
})

describe('user_only', () => {
  const userOnly = { ...discordForm, targetId: '1001', trigger: 'user_only' as const }

  it('sends the user id in the trigger, as the server reads user_only:<id>', () => {
    expect(bindRequestBody({ ...userOnly, triggerUserId: ' 3003 ' })).toEqual({
      target_kind: 'channel',
      target_id: '1001',
      keeper_name: 'luna',
      trigger: 'user_only:3003',
      unmentioned: 'passive',
    })
  })

  it('leaves a user id typed under another choice out of the trigger', () => {
    expect(bindRequestBody({ ...userOnly, trigger: 'all', triggerUserId: '3003' }).trigger).toBe('all')
    expect(bindRequestBody({ ...userOnly, trigger: '', triggerUserId: '3003' })).not.toHaveProperty('trigger')
  })

  it('does not submit without a user id', () => {
    expect(canSubmitBind(userOnly)).toBe(false)
    expect(canSubmitBind({ ...userOnly, triggerUserId: '   ' })).toBe(false)
    expect(canSubmitBind({ ...userOnly, triggerUserId: '3003' })).toBe(true)
    expect(canSubmitBind({ ...userOnly, trigger: 'all' })).toBe(true)
  })
})

describe('canSubmitBind', () => {
  it('needs a target id and a keeper', () => {
    expect(canSubmitBind(discordForm)).toBe(false)
    expect(canSubmitBind({ ...discordForm, targetId: '1001' })).toBe(true)
    expect(canSubmitBind({ ...discordForm, targetId: '  ', keeperName: 'luna' })).toBe(false)
  })

  it.each(['0', '01', 'C1', '-1', '18446744073709551616'])('rejects %s for Discord targets and users', (id) => {
    expect(canSubmitBind({ ...discordForm, targetId: id })).toBe(false)
    expect(canSubmitBind({ ...discordForm, targetKind: 'server', targetId: id })).toBe(false)
    expect(canSubmitBind({ ...discordForm, targetId: '1001', trigger: 'user_only', triggerUserId: id })).toBe(false)
  })

  it('preserves the full ID range and leaves channel-only IDs opaque', () => {
    expect(canSubmitBind({ ...discordForm, targetId: ' 18446744073709551615 ', trigger: 'user_only', triggerUserId: ' 1 ' })).toBe(true)
    expect(canSubmitBind(channelForm)).toBe(true)
  })
})

describe('unbindRequestBody', () => {
  it('carries the keeper shown on the row, by target for Discord and by channel otherwise', () => {
    expect(
      unbindRequestBody({ target_kind: 'server', target_id: '2002', keeper_name: 'beta', trigger: null, unmentioned: 'wake' }),
    ).toEqual({ target_kind: 'server', target_id: '2002', keeper_name: 'beta' })
    expect(unbindRequestBody({ channel_id: '1001', keeper_name: 'alpha' })).toEqual({ channel_id: '1001', keeper_name: 'alpha' })
    expect(
      unbindRequestBody({ target_kind: 'server', target_id: 'G1', keeper_name: 'beta', trigger: 'user_only:0', unmentioned: 'ignore' }),
    ).toEqual({ target_kind: 'server', target_id: 'G1', keeper_name: 'beta' })
  })
})

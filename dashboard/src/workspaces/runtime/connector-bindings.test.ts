import { describe, expect, it } from 'vitest'
import {
  observedAbsent,
  observedFailed,
  observedLoading,
  observedValue,
} from '../../core/resource-cache'
import {
  bindRequestBody,
  canSubmitBind,
  connectorTargetNamesPath,
  emptyBindForm,
  targetChoicesOf,
  stanceLabel,
  targetLabel,
  unbindRequestBody,
} from './connector-bindings'

const discordForm = { ...emptyBindForm({ connector_id: 'discord', targets: [] }), keeperName: ' luna ' }
const slackForm = { ...emptyBindForm({ connector_id: 'slack', targets: null }), targetId: ' C1 ', keeperName: 'luna' }

describe('bindRequestBody', () => {
  it('sends the channel body to a connector that binds channels only', () => {
    expect(bindRequestBody(slackForm)).toEqual({ channel_id: 'C1', keeper_name: 'luna' })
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
})

describe('the target list', () => {
  const names = (has_more: boolean) => ({
    connector_id: 'discord',
    kind: 'server' as const,
    has_more,
    mappings: [{ id: '2002', name: 'luna server' }],
  })

  it('asks only for names in the chosen connector and scope', () => {
    expect(connectorTargetNamesPath('discord', 'server')).toBe('/api/v1/gate/connector/names?name=discord&scope=server&limit=500')
    expect(connectorTargetNamesPath('a b', 'channel')).toBe('/api/v1/gate/connector/names?name=a%20b&scope=channel&limit=500')
  })

  it('offers what the server sent and says when the page did not end the list', () => {
    expect(targetChoicesOf(observedValue(names(false)))).toEqual({ kind: 'read', mappings: names(false).mappings, truncated: false })
    expect(targetChoicesOf(observedValue(names(true)))).toEqual({ kind: 'read', mappings: names(true).mappings, truncated: true })
  })

  it('keeps a list that could not be read apart from one that is still coming and from an empty one', () => {
    const failure = { kind: 'server' as const, status: 500, code: null, message: 'boom', retryable: false }
    expect(targetChoicesOf(observedLoading())).toEqual({ kind: 'loading' })
    expect(targetChoicesOf(observedFailed(failure))).toEqual({ kind: 'unreadable', error: 'boom' })
    expect(targetChoicesOf(observedAbsent('no names yet'))).toEqual({ kind: 'unreadable', error: 'no names yet' })
    expect(targetChoicesOf(observedValue({ ...names(false), mappings: [] }))).toEqual({ kind: 'read', mappings: [], truncated: false })
  })
})

describe('unbindRequestBody', () => {
  it('carries the keeper shown on the row, by target for Discord and by channel otherwise', () => {
    expect(
      unbindRequestBody({ target_kind: 'server', target_id: '2002', keeper_name: 'beta', trigger: null, unmentioned: 'wake' }),
    ).toEqual({ target_kind: 'server', target_id: '2002', keeper_name: 'beta' })
    expect(unbindRequestBody({ channel_id: '1001', keeper_name: 'alpha' })).toEqual({ channel_id: '1001', keeper_name: 'alpha' })
  })
})

describe('labels', () => {
  it('tells a server from a channel and shows the stance', () => {
    expect(targetLabel('server', '2002')).toBe('서버 2002')
    expect(targetLabel('channel', '1001')).toBe('채널 1001')
    expect(stanceLabel({ trigger: null, unmentioned: 'wake' })).toBe('트리거 커넥터 설정 · 멘션 없는 글도 Keeper에게 알림')
    expect(stanceLabel({ trigger: 'all', unmentioned: 'ignore' })).toBe('트리거 all · 멘션 없는 글은 버림')
    expect(stanceLabel({ trigger: null, unmentioned: 'passive' })).toBe('트리거 커넥터 설정 · 멘션 없는 글은 기록만')
  })
})

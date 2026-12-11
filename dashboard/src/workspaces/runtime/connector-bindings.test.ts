import { describe, expect, it } from 'vitest'
import {
  bindRequestBody,
  canSubmitBind,
  emptyBindForm,
  stanceLabel,
  targetLabel,
  unbindRequestBody,
} from './connector-bindings'

const discordForm = {
  ...emptyBindForm({ connector_id: 'discord', targets: [], directMessages: null }),
  keeperName: ' luna ',
}
const channelForm = {
  ...emptyBindForm({ connector_id: 'telegram', targets: null, directMessages: null }),
  targetId: ' C1 ',
  keeperName: 'luna',
}
const slackForm = emptyBindForm({
  connector_id: 'slack',
  targets: null,
  directMessages: { workspaceId: 'T1', rows: { kind: 'read', rows: [] } },
})

describe('bindRequestBody', () => {
  it('sends the channel body to a connector that binds channels only', () => {
    expect(bindRequestBody(channelForm)).toEqual({ channel_id: 'C1', keeper_name: 'luna' })
  })

  // RFC a-slack-app-is-one-keepers-agent §3.1: Slack binds a channel as every
  // connector does, or every direct message of its workspace by team id.
  it('names a workspace for Slack direct messages and keeps the channel body for a channel', () => {
    expect(slackForm.shape).toBe('slack')
    expect(slackForm.workspaceId).toBe('T1')
    expect(bindRequestBody({ ...slackForm, targetId: ' C9 ', keeperName: 'sol' })).toEqual({ channel_id: 'C9', keeper_name: 'sol' })
    expect(bindRequestBody({ ...slackForm, targetKind: 'direct_messages', targetId: ' T1 ', keeperName: 'sol' })).toEqual({
      target_kind: 'direct_messages',
      target_id: 'T1',
      keeper_name: 'sol',
    })
    expect(unbindRequestBody({ team_id: 'T1', keeper_name: 'sol' })).toEqual({
      target_kind: 'direct_messages',
      target_id: 'T1',
      keeper_name: 'sol',
    })
    expect(targetLabel('direct_messages', 'T1')).toBe('DM 전체 T1')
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

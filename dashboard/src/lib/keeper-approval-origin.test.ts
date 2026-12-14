import { describe, expect, it } from 'vitest'
import {
  normalizeKeeperApprovalContinuationChannel as channel,
  normalizeKeeperApprovalOrigin as origin,
} from './keeper-approval-origin'

const direct = { source: { kind: 'direct_operation', operation_id: 'operation-1' }, turn_ref: 'trace#12' }
const source = { snapshot_ref: 'a'.repeat(64), admitted_revision: '9223372036854775807', board_post_id: 'board-1' }
const admitted = { source: { kind: 'admitted_sources', sources: [source] }, turn_ref: 'trace#-1' }

describe('approval origin wire contract', () => {
  it('retains the three explicit origin states and their actual witnesses', () => {
    expect(origin(direct)).toEqual(direct)
    expect(origin(admitted)).toEqual(admitted)
    const unavailable = { source: { kind: 'no_admitted_source' }, turn_ref: null }
    expect(origin(unavailable)).toEqual(unavailable)
  })

  it.each([
    null,
    { source: direct.source },
    { ...direct, invented: true },
    { ...direct, source: { ...direct.source, guessed_post_id: 'post' } },
    { ...direct, turn_ref: null },
    { ...direct, turn_ref: 'trace#01' },
    { ...direct, source: { kind: 'direct_operation', operation_id: '../operation' } },
    { source: { kind: 'no_admitted_source' }, turn_ref: 'invented#1' },
    { source: { kind: 'unknown' }, turn_ref: null },
  ])('refuses malformed or invented origin fields: %j', raw => {
    expect(origin(raw)).toBeNull()
  })

  it.each([
    [],
    [{ ...source, admitted_revision: '9223372036854775808' }],
    [{ ...source, admitted_revision: '-1' }],
    [{ ...source, admitted_revision: 7 }],
    [{ ...source, admitted_revision: '07' }],
    [{ ...source, snapshot_ref: 'A'.repeat(64) }],
    [{ ...source, board_post_id: ' board-1' }],
    [{ snapshot_ref: source.snapshot_ref, admitted_revision: '1' }],
    [source, source],
  ].map(sources => ({ sources })))('refuses malformed admitted coordinates: %j', ({ sources }) => {
    expect(origin({ ...admitted, source: { kind: 'admitted_sources', sources } })).toBeNull()
  })

  it('preserves admitted input without a Board source', () => {
    const value = origin({ ...admitted, source: { kind: 'admitted_sources', sources: [{ ...source, board_post_id: null }] } })
    expect(value?.source.kind).toBe('admitted_sources')
  })
})

describe('approval continuation wire contract', () => {
  it.each([
    { kind: 'dashboard', thread_id: 'dashboard-thread' },
    { kind: 'discord', guild_id: 'guild', channel_id: 'channel', parent_channel_id: 'parent', thread_id: 'thread', reply_to_message_id: 'message', user_id: 'user' },
    { kind: 'slack', team_id: 'team', channel_id: 'channel', thread_ts: '123.456', user_id: 'user' },
    // A DM the workspace's direct-messages row gave the Keeper (RFC a-slack-app-is-one-keepers-agent §3.1).
    { kind: 'slack', channel_id: 'D777', user_id: 'user', direct_messages_team_id: 'T123' },
    // The writer's own workspace, which differs from team_id in Slack Connect (#59460).
    { kind: 'slack', team_id: 'T123', channel_id: 'C777', user_id: 'user', sender_team_id: 'T999' },
    { kind: 'imessage', chat_identifier: 'conversation', chat_guid: 'guid', user_id: 'user' },
    { kind: 'keeper', keeper_name: 'keeper-a' },
    { kind: 'unrouted', reason: 'no admitted reply route' },
  ])('preserves actual route fields: %j', raw => {
    expect(channel(raw)).toEqual(raw)
  })

  it.each([
    null,
    { kind: 'discord', channel_id: 'channel' },
    { kind: 'discord', channel_id: 'channel', user_id: 'user', thread_id: null },
    { kind: 'slack', channel_id: 'channel', user_id: 'user', thread_ts: '' },
    { kind: 'slack', channel_id: 'D777', user_id: 'user', direct_messages_team_id: ' ' },
    { kind: 'slack', channel_id: 'C777', user_id: 'user', sender_team_id: '' },
    { kind: 'imessage', chat_identifier: 'conversation', user_id: 'user', chat_guid: 1 },
    { kind: 'dashboard', thread_id: 'thread', unknown: 'fallback' },
    { kind: 'keeper', keeper_name: ' ' },
    { kind: 'unknown', channel_id: 'channel' },
  ])('refuses missing, malformed or unknown routes: %j', raw => {
    expect(channel(raw)).toBeNull()
  })
})

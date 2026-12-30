// @vitest-environment happy-dom
import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { useState } from 'react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { h } from '../../lib/html'
import { ok } from '../../lib/result'
import { makeSignedInSession } from '../../test-support/auth-session'
import { parseGraphqlRequest } from '../../test-support/graphql-request'
import { CablePassageLog } from '../../components/patchbay/patchbay-cable-passages'
import { SlackChannelPicker } from './patchbay-channel-picker'
import type { DockAnswer, DockQuestion } from '../../patchbay/patchbay-dock'
import { PatchbayDockQuestions } from './patchbay-dock-questions'
import { slackChannelNames, useSlackAppChannels, type SlackAppChannels } from './patchbay-slack-channels'

const CALLS = 'keeper:desk.out.owner_mention'
const toInbox = (fromJack: string) => ({ fromJack, toJack: 'keeper:desk.in.inbox', whenFilter: 'channel:C0123456789' })
const APP_CHANNELS: SlackAppChannels = {
  kind: 'ready',
  channels: [{ id: 'C0123456789', name: 'general' }, { id: 'C0987654321', name: 'ops' }],
}

afterEach(() => {
  cleanup()
  vi.restoreAllMocks()
  resetAuthStateForTests()
})

describe('SlackChannelPicker', () => {
  function mountPicker(initial: string, channels: SlackAppChannels | undefined) {
    let written = initial
    function Host() {
      const [value, setValue] = useState(initial)
      written = value
      return h(SlackChannelPicker, { value, disabled: false, channels, onChange: setValue })
    }
    return { view: render(h(Host, {})), written: () => written }
  }

  it('chooses channels by name and takes them out again', () => {
    const { view, written } = mountPicker('channel:', APP_CHANNELS)
    fireEvent.click(view.getByRole('button', { name: '#ops' }))
    fireEvent.click(view.getByRole('button', { name: '#general' }))
    expect(written()).toBe('channel:C0987654321,C0123456789')
    fireEvent.click(view.getByRole('button', { name: '#ops' }))
    expect(written()).toBe('channel:C0123456789')
    fireEvent.click(view.getByRole('button', { name: '#general' }))
    // No channel left is no choice, never every channel.
    expect(written()).toBe('channel:')
  })

  it('narrows every channel to the one pressed, and keeps a channel the app does not list', () => {
    const every = mountPicker('channel:any', APP_CHANNELS)
    fireEvent.click(every.view.getByRole('button', { name: '#ops' }))
    expect(every.written()).toBe('channel:C0987654321')
    cleanup()

    const other = mountPicker('channel:G0987', APP_CHANNELS)
    expect(other.view.getByRole('status').textContent).toContain('목록에 없는 채널 1개')
    fireEvent.click(other.view.getByRole('button', { name: '#general' }))
    expect(other.written()).toBe('channel:G0987,C0123456789')
    expect(other.view.getByRole('status').textContent).toContain('목록에 없는 채널 1개')
    fireEvent.click(other.view.getByRole('button', { name: 'G0987' }))
    expect(other.written()).toBe('channel:C0123456789')
    expect(other.view.queryByRole('status')).toBeNull()
  })

  it('reports only confirmed gaps and never edits the selection as the app list changes', () => {
    const onChange = vi.fn()
    const picker = (channels?: SlackAppChannels) =>
      h(SlackChannelPicker, { value: 'channel:C0123456789,G0987', disabled: true, channels, onChange })
    const view = render(picker())
    expect(view.queryByRole('status')).toBeNull()
    view.rerender(picker({ kind: 'ready', channels: [] }))
    expect(view.getByRole('status').textContent).toContain('목록에 없는 채널 2개')
    view.rerender(picker(APP_CHANNELS))
    expect(view.getByRole('status').textContent).toContain('목록에 없는 채널 1개')
    view.rerender(picker({ kind: 'ready', channels: [
      { id: 'C0123456789', name: 'general' }, { id: 'G0987', name: 'team' },
    ] }))
    expect(view.queryByRole('status')).toBeNull()
    expect(view.getByTestId('pb-cable-channels').textContent).toContain('#team')
    expect(onChange).not.toHaveBeenCalled()
  })

  it('still takes an id when the names could not be read', () => {
    const { view, written } = mountPicker('channel:', { kind: 'failed' })
    expect(view.getByRole('status').textContent).toContain('채널 이름을 읽지 못했습니다')
    fireEvent.change(view.getByLabelText('채널 ID'), { target: { value: 'c0123456789' } })
    expect(written()).toBe('channel:C0123456789')
    expect(view.getByRole('status').textContent).toContain('채널 이름을 읽지 못했습니다')
  })
})

describe('useSlackAppChannels', () => {
  const asked: unknown[] = []

  beforeEach(() => {
    asked.length = 0
    resetRelayEnvironmentForTest()
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const request = parseGraphqlRequest(String(input))
      asked.push([request?.op, request?.vars])
      return new Response(JSON.stringify({
        data: { gateSlackAppChannels: [{ mappingId: 'C0123456789', name: 'general' }] },
      }), { status: 200, headers: { 'content-type': 'application/json' } })
    })
  })

  function Names({ jacks }: { readonly jacks: readonly string[] }) {
    const namesFor = slackChannelNames(useSlackAppChannels(jacks.map(toInbox)))
    const names = namesFor(toInbox(CALLS))
    return h('output', {}, [...names.values()].join(','))
  }

  it('asks once for each Keeper whose owner a cable listens for', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const view = render(h(Names, { jacks: [CALLS, CALLS, 'keeper:other.out.turn_closed'] }))
    await waitFor(() => expect(view.getByRole('status').textContent).toBe('general'))
    expect(asked).toEqual([['GateSlackAppChannelsReadQuery', { keeper: 'desk' }]])
  })

  it('requests a guest list only for a message entering the same Keeper’s turn', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const whenFilter = 'writer:guest;slack_mention:C0123456789:U123'
    const cables = [
      { fromJack: 'keeper:desk.out.connector_message', toJack: 'keeper:desk.in.connector_turn', whenFilter },
      { fromJack: 'keeper:other.out.connector_message', toJack: 'keeper:desk.in.connector_turn', whenFilter },
      { fromJack: 'keeper:reply.out.connector_answer', toJack: 'keeper:reply.in.connector_reply', whenFilter },
      { fromJack: 'keeper:another.out.connector_message', toJack: 'keeper:another.in.inbox', whenFilter },
      { fromJack: 'keeper:feed.out.turn_closed', toJack: 'keeper:desk.in.inbox', whenFilter },
    ]
    function Channels() {
      const namesFor = slackChannelNames(useSlackAppChannels(cables))
      return h('output', {}, cables.map(c => namesFor(c).get('C0123456789') ?? '-').join(','))
    }
    const view = render(h(Channels, {}))
    await waitFor(() => expect(view.getByRole('status').textContent).toBe('general,-,-,-,-'))
    expect(asked).toEqual([['GateSlackAppChannelsReadQuery', { keeper: 'desk' }]])
  })

  it('shows the first app immediately and keeps its name when the second app replies', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const jacks = [CALLS, 'keeper:other.out.owner_mention']
    const pending = new Map<string, (response: Response) => void>()
    vi.mocked(globalThis.fetch).mockImplementation((input, init) => {
      const keeper = parseGraphqlRequest(input, init)?.vars.keeper
      if (typeof keeper !== 'string') throw new Error('expected a channel request')
      return new Promise<Response>((resolve) => pending.set(keeper, resolve))
    })
    function Both() {
      const cables = jacks.map(toInbox)
      const namesFor = slackChannelNames(useSlackAppChannels(cables))
      return h('output', {}, cables.map((cable) => namesFor(cable).get('C01') ?? 'C01').join(','))
    }
    const reply = (keeper: string, name: string) => pending.get(keeper)?.(new Response(JSON.stringify({
      data: { gateSlackAppChannels: [{ mappingId: 'C01', name }] },
    }), { status: 200, headers: { 'content-type': 'application/json' } }))
    const view = render(h(Both, {}))
    await waitFor(() => expect([...pending.keys()].sort()).toEqual(['desk', 'other']))
    reply('other', 'design')
    await waitFor(() => expect(view.getByRole('status').textContent).toBe('C01,design'))
    reply('desk', 'general')
    await waitFor(() => expect(view.getByRole('status').textContent).toBe('general,design'))
  })

  it('chooses a channel for the current output before docking and discards the choice for other outputs', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const output: DockQuestion = {
      kind: 'select', fieldId: 'out_port', prompt: '연결할 잭 선택', required: true,
      options: [{ key: 'task_created', label: '작업 생성' }, { key: 'owner_mention', label: '주인을 부른 글' }],
      defaultKey: 'task_created',
    }
    const channels: DockQuestion = {
      kind: 'text', fieldId: 'channel_filter', prompt: '받을 채널', required: true,
      placeholder: '', suggestions: [], slug: false,
    }
    const onSubmit = vi.fn<(answers: readonly DockAnswer[]) => void>()
    const form = (questions: readonly DockQuestion[]) => h(PatchbayDockQuestions, {
      sourceKeeper: 'desk', title: '연결', questions, rejected: null, busy: false, onSubmit, onCancel: () => {},
    })
    const view = render(form([output]))
    const choose = (value: string) => fireEvent.change(view.getByRole('combobox'), { target: { value } })
    const submit = () => fireEvent.click(view.getByRole('button', { name: '놓기' }))
    choose('owner_mention')
    submit()
    const selected = { kind: 'text', fieldId: 'out_port', text: 'owner_mention' }
    expect(onSubmit).toHaveBeenLastCalledWith([selected])
    expect(asked).toEqual([])

    view.rerender(form([{ ...output, defaultKey: 'owner_mention' }, channels]))
    const general = await view.findByRole('button', { name: '#general' })
    expect(asked).toEqual([['GateSlackAppChannelsReadQuery', { keeper: 'desk' }]])
    submit()
    expect(onSubmit).toHaveBeenCalledTimes(1)
    fireEvent.click(general)
    submit()
    expect(onSubmit).toHaveBeenLastCalledWith([selected, { kind: 'text', fieldId: 'channel_filter', text: 'channel:C0123456789' }])
    fireEvent.change(view.getByLabelText('채널 ID'), { target: { value: 'D0123' } })
    submit()
    expect(onSubmit).toHaveBeenCalledTimes(2)
    fireEvent.click(view.getByRole('button', { name: '모든 채널' }))
    submit()
    expect(onSubmit).toHaveBeenLastCalledWith([selected, { kind: 'text', fieldId: 'channel_filter', text: 'channel:any' }])
    choose('task_created')
    submit()
    expect(onSubmit).toHaveBeenLastCalledWith([{ ...selected, text: 'task_created' }])
  })

  it('sends nothing for a member, whom the server refuses the names', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    const view = render(h(Names, { jacks: [CALLS] }))
    await Promise.resolve()
    expect(view.getByRole('status').textContent).toBe('')
    expect(asked).toEqual([])
  })
})

it('never borrows a name for an unread, failed or non-channel source', () => {
  const namesFor = slackChannelNames(new Map<string, SlackAppChannels>([
    ['desk', APP_CHANNELS], ['other', { kind: 'failed' }],
  ]))
  const id = 'C0987654321'
  expect(namesFor(toInbox(CALLS)).get(id)).toBe('ops')
  for (const fromJack of [
    'keeper:other.out.owner_mention', 'keeper:missing.out.owner_mention', 'keeper:desk.out.task_created',
  ]) {
    expect(namesFor(toInbox(fromJack)).has(id)).toBe(false)
  }
})

it('names a passage line by the channel of the post that called the owner', async () => {
  const line = { at: 1_800_000_000, keeperName: 'desk', outcome: { kind: 'delivered' as const }, inQueue: false }
  const view = render(h(CablePassageLog, {
    patchId: 'calls',
    cableId: 'owner-called',
    fromJack: CALLS,
    toJack: 'keeper:desk.in.inbox',
    recordOldestAt: null,
    unreadableLines: 0,
    channelNames: slackChannelNames(new Map<string, SlackAppChannels>([
      ['desk', APP_CHANNELS],
      ['other', { kind: 'ready', channels: [{ id: 'C0987654321', name: 'sales' }, { id: 'G0987', name: 'another' }] }],
    ]))(toInbox(CALLS)),
    read: async () => ok({
      kind: 'lines' as const,
      total: 2,
      newest: [
        { ...line, subjectKey: 'post-2', channelId: 'C0987654321' },
        { ...line, subjectKey: 'post-1', channelId: 'G0987' },
      ],
      waiting: null,
      unreadQueues: [],
    }),
    nowSec: 1_800_000_060,
  }))
  fireEvent.click(view.getByTestId('pb-cable-passages-btn'))
  await waitFor(() => expect(view.getAllByTestId('pb-cable-passage')).toHaveLength(2))
  const rows = view.getAllByTestId('pb-cable-passage')
  expect(rows.map((row) => row.querySelector('.pb-cable-passage-subject')?.textContent?.trim())).toEqual(['#ops', 'G0987'])
  expect(rows[0]?.getAttribute('title')).toContain('post-2')
})

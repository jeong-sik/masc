import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import * as observer from './observer'
import { DATASET_READS, followReads, noticeNamesFor, readNotice, TOPIC_READS, type RereadCause, type ServerRead } from './observer-notice'

const ATD = readFileSync(resolve(__dirname, '../../../lib/sse_event/sse_event.atd'), 'utf8')

/** The names the server can put on the wire for one of its closed lists. */
function namesOf(typeName: string): string[] {
  const body = new RegExp(`\\ntype ${typeName} = \\[\\n([^\\]]*)\\]`).exec(ATD)?.[1]
  if (body === undefined) throw new Error(`no type ${typeName} in sse_event.atd`)
  const names = [...body.matchAll(/<json name="([^"]+)">/g)].map((match) => match[1] ?? '')
  // A variant without a spelled name goes out under its OCaml name, which this reading would miss.
  expect(names).toHaveLength(body.match(/^ {2}\| /gm)?.length ?? 0)
  return names.sort()
}

const dataset = (name: unknown) => ({ type: 'workspace_dataset_changed', dataset: name })
const topic = (name: unknown) => ({ type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic: name })

describe('the tables of notice names', () => {
  it('name every topic and dataset the server can send, and no other', () => {
    expect(Object.keys(TOPIC_READS).sort()).toEqual(namesOf('dashboard_observation_topic'))
    expect(Object.keys(DATASET_READS).sort()).toEqual(namesOf('workspace_dataset_named'))
  })
})

describe('readNotice', () => {
  it.each([
    ['the patchbay dataset', dataset('patchbay'), ['patchbay', 'lane_addon_impact', 'model_settings']],
    ['a schedule change', topic('scheduled_automation'), ['schedules', 'lane_addon_impact']],
    ['the Gate queue topic', topic('gate_queue'), ['gate_queue']],
    ['the Gate rules and modes topic', topic('gate_policy'), ['gate_policy']],
    ['the approval mode topic', topic('tool_approval_mode'), ['tool_approval_modes']],
    ['the approval waits topic', topic('tool_approval_waits'), ['tool_approvals']],
    ['the Keeper questions topic', topic('keeper_asks'), ['keeper_asks']],
    ['the connector topic', topic('gate_connector'), ['gate_connectors']],
    ['the Add-on questions topic', topic('installation_asks'), ['lane_addon_asks']],
    ['changed installation visibility', dataset('lane_addon_declarations'), ['lane_addon_asks', 'lane_addon_workers']],
    ['an observation by a worker leaves questions and workers alone', dataset('lane_addons'), []],
    ['a worker that began or ended', { type: 'lane_addon_exports_changed' }, ['lane_addon_workers']],
    ['the Keeper row topic', topic('keeper_row'), ['pulse_keepers']],
    ['the Shell topic', topic('shell'), ['shell']],
    ['the runtime document topic, which also moves the Models screen and names the models on the account list', topic('runtime_resolved'), ['runtime_resolved', 'model_settings', 'provider_accounts']],
    ['the account list topic', topic('provider_accounts'), ['provider_accounts']],
    ['the provider standing dataset, which no Keeper row reads', dataset('provider_standing'), []],
    ['the Keeper turns topic', topic('keeper_turns'), ['connector_turns', 'ask_followup', 'keeper_prompts']],
    ['a change no read here answers to', topic('keeper_sandbox'), []],
    ['a change to personal Keepers and their readers', topic('personal_keepers'), ['personal_keepers', 'world_memory', 'memory_sources']],
    ['a saved runtime.toml and its Keeper readers', { type: 'runtime_config_changed' }, ['settings', 'world_memory', 'memory_sources']],
    // These raw events go out beside the topic of the same commit, so they name no read of their own.
    ['a raw approval event', { type: 'keeper_tool_approval_mode_changed' }, []],
    ['a raw Keeper questions event', { type: 'keeper_asks_changed', keeper: 'k1' }, []],
    ['a frame that is not an object', 'ping', []],
  ])('reads %s', (_label, data, reads) => {
    expect(readNotice(data)).toEqual({ kind: 'reads', reads })
  })

  it.each([
    ['a topic', topic('lamp_memory'), 'lamp_memory'],
    ['a dataset', dataset('lamp_memory'), 'lamp_memory'],
    ['a name every object has', dataset('toString'), 'toString'],
    ['a topic frame without a topic', topic(undefined), 'undefined'],
  ])('says the name is unknown for %s this build does not have', (_label, data, name) => {
    expect(readNotice(data)).toEqual({ kind: 'unknown_name', name })
  })
})

describe('noticeNamesFor', () => {
  it.each<[string, readonly ServerRead[], readonly string[]]>([
    ['the Channel Gate list', ['gate_queue', 'gate_policy'], ['gate_policy', 'gate_queue']],
    ['the connectors', ['gate_connectors'], ['gate_connector']],
    ['the Add-on questions', ['lane_addon_asks'], ['installation_asks', 'lane_addon_declarations']],
    ['the Add-on workers', ['lane_addon_workers'], ['lane_addon_declarations', 'lane_addon_exports_changed']],
    ['the Pulse Keeper rows', ['pulse_keepers'], ['keeper_row']],
    ['the Shell', ['shell'], ['shell']],
    ['the runtime document', ['runtime_resolved'], ['runtime_resolved']],
    ['the account list', ['provider_accounts'], ['provider_accounts', 'runtime_resolved']],
    // Topics and datasets alike.
    ['the goals', ['goals'], ['backlog', 'goals', 'verification_requests']],
    ['the Task lists', ['tasks'], ['backlog', 'verification_requests']],
    ['the verification requests', ['verification_requests'], ['backlog', 'verification_requests']],
    ['the schedule ledger', ['schedules'], ['keeper_queue', 'scheduled_automation']],
    ['Add-on connections without queue traffic', ['lane_addon_impact'], ['patchbay', 'scheduled_automation']],
  ])('names the notices that name %s', (_label, reads, names) => {
    expect([...noticeNamesFor(reads)].sort()).toEqual(names)
  })
})

describe('followReads', () => {
  const frames = new Set<observer.ObserverListener>()
  const reconnects = new Set<() => void>()
  const heard: Array<readonly [readonly ServerRead[], RereadCause]> = []
  const send = (data: unknown) => {
    for (const listener of frames) listener({ id: null, event: 'message', raw: '', data })
  }

  beforeEach(() => {
    heard.length = 0
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
      frames.add(listener)
      return () => { frames.delete(listener) }
    })
    vi.spyOn(observer, 'subscribeObserverReconnect').mockImplementation((listener) => {
      reconnects.add(listener)
      return () => { reconnects.delete(listener) }
    })
  })

  afterEach(() => {
    vi.restoreAllMocks()
  })

  it('scopes a pending receipt to its Keeper and still catches up on shared and unknown notices', () => {
    const reads = ['cable_queue_sample', 'cable_queue_membership', 'gate_queue', 'connector_turns'] as const
    const stop = followReads(reads, (due, cause) => heard.push([due, cause]), 'alpha')
    try {
      for (const [name, expected] of [
        ['keeper_runtime_trace', 'cable_queue_sample'], ['keeper_queue', 'cable_queue_membership'],
        ['keeper_turns', 'connector_turns'],
      ] as const) {
        send({ ...topic(name), scope: ['keeper', 'beta'] })
        expect(heard).toEqual([])
        send({ ...topic(name), scope: ['keeper', 'alpha'] })
        expect(heard.splice(0)).toEqual([[[expected], 'changed']])
      }
      send({ ...topic('gate_queue'), scope: 'workspace' })
      expect(heard.splice(0)).toEqual([[['gate_queue'], 'changed']])
      send({ ...topic('future_observation'), scope: ['keeper', 'beta'] })
      for (const listener of reconnects) listener()
      expect(heard.splice(0)).toEqual([[reads, 'changed'], [reads, 'maybe_behind']])
    } finally { stop() }
  })

  it('asks for the followed reads a notice names, and for all of them when it cannot tell', () => {
    const stop = followReads(['gate_queue', 'goals'], (due, cause) => heard.push([due, cause]))

    send(topic('gate_queue'))
    expect(heard.splice(0)).toEqual([[['gate_queue'], 'changed']])
    send(dataset('patchbay'))
    expect(heard).toEqual([])
    send(dataset('lamp_memory'))
    expect(heard.splice(0)).toEqual([[['gate_queue', 'goals'], 'changed']])
    for (const listener of reconnects) listener()
    expect(heard.splice(0)).toEqual([[['gate_queue', 'goals'], 'maybe_behind']])

    stop()
    expect([frames.size, reconnects.size]).toEqual([0, 0])
  })
})

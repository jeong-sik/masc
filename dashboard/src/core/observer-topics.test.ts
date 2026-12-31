import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { ok } from '../lib/result'
import * as observer from './observer'
import {
  DATASET_READS,
  followReads,
  noticeNamesFor,
  readNotice,
  TOPIC_READS,
  type RereadCause,
  type ServerRead,
} from './observer-notice'
import {
  aliasesForObserverTopic,
  ATD_EXTRA_CACHE_ALIASES,
  buildServerTopicAliases,
  LEGACY_EVENT_ALIASES,
  SERVER_READ_CACHE_TOPICS,
} from './observer-topics'
import { ResourceCache } from './resource-cache'

const LIB_ROOT = resolve(__dirname, '../../../lib')
const ATD = readFileSync(resolve(LIB_ROOT, 'sse_event/sse_event.atd'), 'utf8')

/** Parses every wire name declared in an ATD closed variant list. */
function atdWireNames(typeName: string): string[] {
  const body = new RegExp(`\\ntype ${typeName} = \\[\\n([^\\]]*)\\]`).exec(ATD)?.[1]
  if (body === undefined) throw new Error(`no type ${typeName} in sse_event.atd`)
  const names = [...body.matchAll(/<json name="([^"]+)">/g)].map((match) => match[1] ?? '')
  expect(names).toHaveLength(body.match(/^ {2}\| /gm)?.length ?? 0)
  return names.sort()
}

/**
 * Exact OCaml event-declaration modules for the non-ATD wire names in
 * `LEGACY_EVENT_ALIASES`. Note that `server_account_dashboard_bridge.ml`
 * (`observer_event_visible_to`) still filters `Workspace`-scoped non-ATD events
 * on `/api/v1/auth/events`; this map only pins each legacy name to its real
 * OCaml declaration so invented/renamed strings cannot creep in.
 */
const LEGACY_EVENT_DECLARATION_FILES: Readonly<Record<string, string>> = {
  keeper_row_changed: 'keeper/keeper_row_broadcast.ml',
  keeper_roster_changed: 'keeper/keeper_row_broadcast.ml',
  keeper_turn_changed: 'keeper/keeper_turn_broadcast.ml',
  keeper_turn_succeeded: 'keeper/keeper_turn_broadcast.ml',
  keeper_turn_complete: 'keeper/keeper_hooks_agent_core.ml',
  keeper_waiting_inventory_changed: 'keeper/keeper_waiting_inventory_broadcast.ml',
  keeper_tool_approval_waits_changed: 'keeper/keeper_tool_approval_broadcast.ml',
  keeper_tool_approval_mode_changed: 'keeper/keeper_tool_approval_broadcast.ml',
  keeper_asks_changed: 'keeper/keeper_ask_broadcast.ml',
  'approval:pending': 'keeper/keeper_approval_queue_projection.ml',
  'approval:resolved': 'keeper/keeper_approval_queue_projection.ml',
  'approval:summary_updated': 'keeper/keeper_approval_queue_projection.ml',
  operator_pending_confirm_invalidated: 'pending_confirm_invalidation_event.ml',
  goal_projection_changed: 'goal_projection_broadcast.ml',
  board_changed: 'server/server_bootstrap_loops.ml',
  'notifications/board': 'server/server_bootstrap_loops.ml',
  runtime_config_changed: 'runtime_config_changed_event.ml',
  lane_addon_asks_changed: 'lane_addon/lane_addon_ask_broadcast.ml',
  lane_addon_exports_changed: 'lane_addon/lane_addon_exports_broadcast.ml',
  skill_catalog_published: 'skill_catalog_published_event.ml',
}

const topicPayload = (topic: string) => ({
  type: 'workspace_dataset_changed',
  dataset: 'dashboard_observation',
  topic,
  scope: 'workspace',
})
const datasetPayload = (dataset: string) => ({
  type: 'workspace_dataset_changed',
  dataset,
})

describe('core/observer-topics SSOT contract', () => {
  const atdTopics = atdWireNames('dashboard_observation_topic')
  const atdDatasets = atdWireNames('workspace_dataset_named')
  const allAtdNames = new Set([...atdTopics, ...atdDatasets])

  it('keeps ATD extra aliases strictly inside ATD names and excludes dead or filtered names from legacy aliases', () => {
    for (const key of Object.keys(ATD_EXTRA_CACHE_ALIASES)) {
      expect(allAtdNames.has(key), `ATD_EXTRA_CACHE_ALIASES.${key} must exist in sse_event.atd`).toBe(true)
    }
    for (const key of Object.keys(LEGACY_EVENT_ALIASES)) {
      expect(allAtdNames.has(key), `LEGACY_EVENT_ALIASES.${key} duplicates an ATD topic/dataset`).toBe(false)
    }
    // Dead or bridge-filtered names must not appear in LEGACY_EVENT_ALIASES.
    for (const dead of [
      'pending_confirms_changed',
      'schedule_store_changed',
      'scheduled_automation_changed',
      'schedule_store_invalidated',
      'keeper_heartbeat',
    ]) {
      expect(Object.hasOwn(LEGACY_EVENT_ALIASES, dead)).toBe(false)
    }
  })

  it('avoids over-broad aliases on installation_asks, runtime_resolved, and keeper_queue', () => {
    const installAsks = observer.extractObserverTopics(
      observer.observerFrame('message', JSON.stringify(topicPayload('installation_asks'))),
    )
    expect(installAsks).toContain('installation_asks')
    expect(installAsks).toContain('lane_addon_asks')
    expect(installAsks).not.toContain('lane_addon')

    const runtimeResolved = observer.extractObserverTopics(
      observer.observerFrame('message', JSON.stringify(topicPayload('runtime_resolved'))),
    )
    expect(runtimeResolved).toContain('runtime_resolved')
    expect(runtimeResolved).toContain('runtime')
    expect(runtimeResolved).toContain('config')
    expect(runtimeResolved).not.toContain('provider_accounts')

    const keeperQueue = observer.extractObserverTopics(
      observer.observerFrame('message', JSON.stringify(topicPayload('keeper_queue'))),
    )
    expect(keeperQueue).toContain('keeper_queue')
    expect(keeperQueue).toContain('cable_queue_membership')
    expect(keeperQueue).not.toContain('schedules')

    const scheduledAutomation = observer.extractObserverTopics(
      observer.observerFrame('message', JSON.stringify(topicPayload('scheduled_automation'))),
    )
    expect(scheduledAutomation).toContain('scheduled_automation')
    expect(scheduledAutomation).toContain('schedules')
  })

  it('ignores prototype keys in alias lookup', () => {
    for (const key of ['toString', 'constructor', 'valueOf', '__proto__']) {
      expect(aliasesForObserverTopic(key)).toBeUndefined()
    }
  })

  describe('consistency between followReads and resourceCache.invalidateTopics', () => {
    const frames = new Set<observer.ObserverListener>()
    const reconnects = new Set<() => void>()
    let cache: ResourceCache

    beforeEach(() => {
      frames.clear()
      reconnects.clear()
      cache = new ResourceCache()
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
      cache.dispose()
      vi.restoreAllMocks()
    })

    it('invalidates cached entries consistently with followReads for every ATD topic and dataset', async () => {
      const allReads = Object.keys(SERVER_READ_CACHE_TOPICS) as ServerRead[]
      const notices: Array<{ readonly label: string; readonly wireName: string; readonly data: Record<string, unknown> }> = [
        ...atdTopics.map((name) => ({ label: `topic:${name}`, wireName: name, data: topicPayload(name) })),
        ...atdDatasets.map((name) => ({ label: `dataset:${name}`, wireName: name, data: datasetPayload(name) })),
      ]

      const heardByRead = new Map<ServerRead, Array<RereadCause>>()
      const unsubs: Array<() => void> = []
      for (const read of allReads) {
        const list: RereadCause[] = []
        heardByRead.set(read, list)
        unsubs.push(followReads([read], (_due, cause) => { list.push(cause) }))
      }

      try {
        for (const notice of notices) {
          const parsed = readNotice(notice.data)
          expect(parsed.kind, `${notice.label} must decode as a known notice`).toBe('reads')
          if (parsed.kind !== 'reads') continue

          for (const read of allReads) heardByRead.get(read)!.length = 0
          const frame = observer.observerFrame('message', JSON.stringify(notice.data))
          for (const listener of frames) listener(frame)
          const extracted = observer.extractObserverTopics(frame)

          // The raw wire notice name must always be extracted so `noticeNamesFor` subscriptions match.
          expect(extracted, `${notice.label} missing its own wire name`).toContain(notice.wireName)

          for (const read of allReads) {
            const followedFired = heardByRead.get(read)!.includes('changed')
            const noticeNamesRead = parsed.reads.includes(read)
            expect(followedFired, `${notice.label} -> followReads(${read}) mismatch`).toBe(noticeNamesRead)

            if (!followedFired) continue

            const cacheTopics = SERVER_READ_CACHE_TOPICS[read]
            for (const cacheTopic of cacheTopics) {
              expect(
                extracted,
                `${notice.label} triggers followReads(${read}) but extractObserverTopics omitted '${cacheTopic}'`,
              ).toContain(cacheTopic)
            }

            // Verify actual ResourceCache invalidation for noticeNamesFor([read]) and any canonical cache topics.
            const byNoticeKey = `ssot:notice:${notice.label}:${read}`
            await cache.fetch(byNoticeKey, async () => ok('fresh'), {
              ttlMs: 60_000,
              topics: noticeNamesFor([read]),
              reason: 'manual',
            })

            const byAliasKey = `ssot:alias:${notice.label}:${read}`
            if (cacheTopics.length > 0) {
              await cache.fetch(byAliasKey, async () => ok('fresh'), {
                ttlMs: 60_000,
                topics: cacheTopics,
                reason: 'manual',
              })
            }

            cache.invalidateTopics(extracted)

            expect(
              cache.peek(byNoticeKey),
              `${notice.label} must invalidate noticeNamesFor(['${read}'])`,
            ).toMatchObject({ kind: 'value', stale: true })
            if (cacheTopics.length > 0) {
              expect(
                cache.peek(byAliasKey),
                `${notice.label} must invalidate SERVER_READ_CACHE_TOPICS['${read}']`,
              ).toMatchObject({ kind: 'value', stale: true })
            }
          }
        }
      } finally {
        for (const stop of unsubs) stop()
      }
    })

    it('keeps non-ATD EVENT_READS consistent between followReads and resourceCache.invalidateTopics', async () => {
      const eventCases: ReadonlyArray<{ readonly eventType: string; readonly expectedReads: readonly ServerRead[] }> = [
        { eventType: 'runtime_config_changed', expectedReads: ['settings', 'world_memory', 'memory_sources'] },
        { eventType: 'lane_addon_exports_changed', expectedReads: ['lane_addon_workers'] },
      ]

      for (const { eventType, expectedReads } of eventCases) {
        const frame = observer.observerFrame(eventType, JSON.stringify({ type: eventType, ts_unix: 1_700_000_000 }))
        const notice = readNotice(frame.data)
        expect(notice).toEqual({ kind: 'reads', reads: expectedReads })

        const extracted = observer.extractObserverTopics(frame)
        expect(extracted).toContain(eventType)

        for (const read of expectedReads) {
          for (const cacheTopic of SERVER_READ_CACHE_TOPICS[read]) {
            expect(extracted).toContain(cacheTopic)
          }
          const key = `event:${eventType}:${read}`
          await cache.fetch(key, async () => ok('fresh'), {
            ttlMs: 60_000,
            topics: noticeNamesFor([read]),
            reason: 'manual',
          })
          cache.invalidateTopics(extracted)
          expect(cache.peek(key)).toMatchObject({ kind: 'value', stale: true })
        }
      }
    })
  })

  it('pins every LEGACY_EVENT_ALIASES key to its named OCaml declaration module in lib/', () => {
    expect(Object.keys(LEGACY_EVENT_DECLARATION_FILES).sort()).toEqual(
      Object.keys(LEGACY_EVENT_ALIASES).sort(),
    )

    for (const [legacyKey, relPath] of Object.entries(LEGACY_EVENT_DECLARATION_FILES)) {
      const source = readFileSync(resolve(LIB_ROOT, relPath), 'utf8')
      expect(
        source.includes(`"${legacyKey}"`),
        `LEGACY_EVENT_ALIASES.${legacyKey} not declared in lib/${relPath}`,
      ).toBe(true)
    }
  })

  it('derives alias entries for ATD notices with cache topics and keeps operator pending-confirm invalidation', () => {
    const table = buildServerTopicAliases()
    expect(table['operator_pending_confirm_invalidated']).toEqual(
      expect.arrayContaining(['goal', 'goals', 'approval']),
    )
    for (const [name, reads] of [...Object.entries(TOPIC_READS), ...Object.entries(DATASET_READS)]) {
      const expectedCacheTopics = reads.flatMap((read) => SERVER_READ_CACHE_TOPICS[read])
      if (expectedCacheTopics.length === 0) continue
      expect(table[name]?.length ?? 0, `derived alias entry missing for ${name}`).toBeGreaterThan(0)
    }
  })
})

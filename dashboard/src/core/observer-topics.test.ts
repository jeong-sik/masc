import { readdirSync, readFileSync } from 'node:fs'
import { join, relative, resolve, sep } from 'node:path'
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
 * Walks server-side OCaml implementation files under `lib/` (excluding the TUI
 * client under `lib/masc_tui/`), returning source texts of modules that emit or
 * declare SSE/broadcast wire events.
 */
const SERVER_EMITTER_MARKERS = [
  'Sse.broadcast',
  'Sse_announcement',
  'event_type =',
  'changed_event =',
  'asks_changed_event =',
  'row_changed_event =',
  'roster_changed_event =',
  'waits_changed_event =',
  'mode_changed_event =',
  'sse_turn_complete =',
  'approval_sse_',
  'notifications/board',
  'Board_event',
] as const

function loadServerEmitterSources(): readonly { readonly path: string; readonly source: string }[] {
  const entries = readdirSync(LIB_ROOT, { recursive: true, withFileTypes: true })
  const emitters: Array<{ readonly path: string; readonly source: string }> = []
  for (const entry of entries) {
    if (!entry.isFile() || !entry.name.endsWith('.ml')) continue
    const fullPath = join(entry.parentPath, entry.name)
    const relPath = relative(LIB_ROOT, fullPath).split(sep).join('/')
    if (relPath.startsWith('masc_tui/')) continue
    const source = readFileSync(fullPath, 'utf8')
    if (SERVER_EMITTER_MARKERS.some((marker) => source.includes(marker))) {
      emitters.push({ path: `lib/${relPath}`, source })
    }
  }
  return emitters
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

  it('keeps ATD extra aliases strictly inside ATD names and legacy aliases strictly outside ATD names', () => {
    for (const key of Object.keys(ATD_EXTRA_CACHE_ALIASES)) {
      expect(allAtdNames.has(key), `ATD_EXTRA_CACHE_ALIASES.${key} must exist in sse_event.atd`).toBe(true)
    }
    for (const key of Object.keys(LEGACY_EVENT_ALIASES)) {
      expect(allAtdNames.has(key), `LEGACY_EVENT_ALIASES.${key} duplicates an ATD topic/dataset`).toBe(false)
    }
    // Known dead names removed in PR 7 must not reappear in LEGACY_EVENT_ALIASES.
    for (const dead of ['pending_confirms_changed', 'schedule_store_changed', 'scheduled_automation_changed', 'keeper_heartbeat']) {
      expect(Object.hasOwn(LEGACY_EVENT_ALIASES, dead)).toBe(false)
    }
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

            // Every cache topic associated with `read` must be extracted for `resourceCache.invalidateTopics`.
            for (const cacheTopic of SERVER_READ_CACHE_TOPICS[read]) {
              expect(
                extracted,
                `${notice.label} triggers followReads(${read}) but extractObserverTopics omitted '${cacheTopic}'`,
              ).toContain(cacheTopic)
            }

            // Verify actual ResourceCache invalidation for both noticeNamesFor([read]) and canonical cache topics.
            const byNoticeKey = `ssot:notice:${notice.label}:${read}`
            const byAliasKey = `ssot:alias:${notice.label}:${read}`
            await cache.fetch(byNoticeKey, async () => ok('fresh'), {
              ttlMs: 60_000,
              topics: noticeNamesFor([read]),
              reason: 'manual',
            })
            await cache.fetch(byAliasKey, async () => ok('fresh'), {
              ttlMs: 60_000,
              topics: SERVER_READ_CACHE_TOPICS[read],
              reason: 'manual',
            })

            cache.invalidateTopics(extracted)

            expect(
              cache.peek(byNoticeKey),
              `${notice.label} must invalidate noticeNamesFor(['${read}'])`,
            ).toMatchObject({ kind: 'value', stale: true })
            expect(
              cache.peek(byAliasKey),
              `${notice.label} must invalidate SERVER_READ_CACHE_TOPICS['${read}']`,
            ).toMatchObject({ kind: 'value', stale: true })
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

  it('verifies every key in LEGACY_EVENT_ALIASES exists in an actual OCaml server emitter under lib/', () => {
    const emitters = loadServerEmitterSources()
    expect(emitters.length).toBeGreaterThan(0)

    const missing: string[] = []
    for (const legacyKey of Object.keys(LEGACY_EVENT_ALIASES)) {
      const quotedLiteral = `"${legacyKey}"`
      const found = emitters.some((emitter) => emitter.source.includes(quotedLiteral))
      if (!found) missing.push(legacyKey)
    }

    expect(
      missing,
      `LEGACY_EVENT_ALIASES keys missing from OCaml server emitters in lib/: ${missing.join(', ')}`,
    ).toEqual([])
  })

  it('maps real server schedule and pending-confirm invalidation events to their cache topics', () => {
    const table = buildServerTopicAliases()
    expect(table['schedule_store_invalidated']).toContain('schedules')
    expect(table['operator_pending_confirm_invalidated']).toEqual(
      expect.arrayContaining(['goal', 'goals', 'approval']),
    )
    // Verify ATD topics & datasets with reads are present in the derived alias table.
    for (const [name, reads] of [...Object.entries(TOPIC_READS), ...Object.entries(DATASET_READS)]) {
      if (reads.length === 0) continue
      expect(table[name]?.length ?? 0, `derived alias entry missing for ${name}`).toBeGreaterThan(0)
    }
  })
})

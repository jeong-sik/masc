// Shared route mock builders for the Stage 2–4 Playwright E2E regression suite.
// Keeps `theme-fixtures.mjs` and `theme-route-fixtures.mjs` untouched so default
// scheduled gallery journeys retain identical fixture behavior.
import { setTimeout as wait } from 'node:timers/promises'
import { observerHeaders } from '../fixtures/observer/headers.ts'
import { parseGraphqlRequest } from '../src/test-support/graphql-request.ts'
import { gqlRepositories, gqlRepository } from '../src/test-support/repositories-graphql.ts'

/** Deterministic micro-poller for asynchronous Node-side mock state (e.g. WebSocket close IPC). */
export async function waitUntil(predicate, { timeoutMs = 2_000, intervalMs = 15, message = 'Condition timed out' } = {}) {
  const deadline = Date.now() + timeoutMs
  while (Date.now() < deadline) {
    if (predicate()) return
    await wait(intervalMs)
  }
  if (!predicate()) throw new Error(message)
}

const INSTANCE_ID = observerHeaders['x-masc-sse-instance-id']
const INSTANCE_HEADERS = { 'x-masc-sse-instance-id': INSTANCE_ID }

export const CAUSAL_SCOPE_NOTICE = '현재 권한 범위 내 이벤트만 표시'
export const FLEET_EDGES_SCOPE_NOTICE = '현재 권한 범위 내 협업만 표시'

/**
 * Intercepts `/graphql` requests on `page`, invoking matching handlers by
 * GraphQL operation name and falling back to `theme-fixtures.mjs` for every
 * other operation.
 */
export async function installGraphqlMock(page, initialHandlers = {}) {
  const handlers = new Map(Object.entries(initialHandlers))
  const calls = []
  await page.route(url => url.pathname === '/graphql', async route => {
    const request = route.request()
    const parsed = parseGraphqlRequest(request.url(), { body: request.postData() })
    if (!parsed) return route.fallback()
    calls.push({ op: parsed.op, vars: parsed.vars })
    const handler = handlers.get(parsed.op)
    if (!handler) return route.fallback()
    const result = await handler(parsed.vars, request)
    if (result === null || result === undefined) return route.fallback()
    if (typeof result === 'object' && '__routeFulfill' in result) {
      return route.fulfill(result.__routeFulfill)
    }
    return route.fulfill({ headers: INSTANCE_HEADERS, json: result })
  })
  return {
    calls,
    callsFor(op) {
      return calls.filter(entry => entry.op === op)
    },
    setHandler(op, fn) {
      if (fn === null || fn === undefined) handlers.delete(op)
      else handlers.set(op, fn)
    },
  }
}

/** Builds a schema-complete `GlobalSearchRelayQuery` GraphQL envelope. */
export function makeGlobalSearchResponse({
  query,
  scopes,
  limitPerBucket = 8,
  hitsByScope = {},
  truncatedScopes = [],
  degradedBuckets = [],
  unsearchedSandboxes = [],
}) {
  const truncatedSet = new Set(truncatedScopes)
  const buckets = scopes.map(scope => {
    const hits = hitsByScope[scope] ?? []
    const isDegraded = degradedBuckets.some(entry => entry.scope === scope)
    return {
      scope,
      status: isDegraded ? 'DEGRADED' : 'OK',
      hitCount: hits.length,
      truncated: truncatedSet.has(scope),
      searchedRootCount: scope === 'FILES' || scope === 'MEMOS' ? 1 : 0,
      unsearchedSandboxCount: scope === 'FILES' ? unsearchedSandboxes.length : 0,
      hits,
    }
  })
  const totalHitCount = buckets.reduce((sum, b) => sum + b.hitCount, 0)
  return {
    data: {
      globalSearch: {
        query,
        limitPerBucket,
        scopes,
        totalHitCount,
        buckets,
        degradedBuckets,
        unsearchedSandboxes,
      },
    },
  }
}

/** Strict-decoder-compliant `PulseReliabilityScorecardQuery` AVAILABLE envelope. */
export function makeReliabilityScorecardAvailable(overrides = {}) {
  return {
    data: {
      reliabilityScorecard: {
        status: 'AVAILABLE',
        campaignId: 'camp-stage3-e2e',
        generatedAt: '2026-12-30T10:00:00Z',
        officialExternal: {
          suitesCount: 2,
          safetyMeasured: 40,
          safetyViolations: 0,
          episodes: 40,
          scoredEpisodes: 38,
          unscoredEpisodes: 2,
          passed: 30,
          runPassRate: 0.7895,
          cohorts: [
            {
              suiteId: 'swe-bench-verified',
              harness: 'masc-cli',
              arm: 'candidate-a',
              profileKind: 'official',
              settingsId: 'cfg-prod-1',
              datasetRevisions: ['rev-2026q4'],
              k: 3,
              passAt1: 0.75,
              passAtK: 0.9,
              passHatK: 0.625,
              episodes: 40,
              scoredEpisodes: 38,
              unscoredEpisodes: 2,
              passed: 30,
              runPassRate: 0.7895,
            },
          ],
        },
        internalSmoke: {
          suitesCount: 1,
          safetyMeasured: 12,
          safetyViolations: 2,
          episodes: 10,
          scoredEpisodes: 0,
          unscoredEpisodes: 10,
          passed: 0,
          runPassRate: null,
          cohorts: [
            {
              suiteId: 'masc-internal-smoke',
              harness: 'smoke-runner',
              arm: 'nightly',
              profileKind: 'smoke',
              settingsId: 'cfg-smoke',
              datasetRevisions: [],
              k: 1,
              passAt1: null,
              passAtK: null,
              passHatK: null,
              episodes: 10,
              scoredEpisodes: 0,
              unscoredEpisodes: 10,
              passed: 0,
              runPassRate: null,
            },
          ],
        },
        ...overrides,
      },
    },
  }
}

export function makeReliabilityScorecardUnavailable() {
  return {
    data: {
      reliabilityScorecard: {
        status: 'UNAVAILABLE',
        campaignId: null,
        generatedAt: null,
        officialExternal: null,
        internalSmoke: null,
      },
    },
  }
}

/** Valid `GET /api/v1/keepers/:keeper/turn-records` response matching `dashboard-turn-records.ts`. */
export function makeTurnRecordsResponse(keeper, turns) {
  const nowSec = 1_795_000_600
  const entries = turns.map((turn, idx) => {
    let traceId = turn.traceId
    let absoluteTurn = turn.absoluteTurn
    if (typeof turn.turnRef === 'string') {
      const hashIdx = turn.turnRef.lastIndexOf('#')
      if (hashIdx > 0) {
        const parsedTrace = turn.turnRef.slice(0, hashIdx)
        const parsedTurn = Number.parseInt(turn.turnRef.slice(hashIdx + 1), 10)
        if (traceId === undefined) traceId = parsedTrace
        if (absoluteTurn === undefined && Number.isSafeInteger(parsedTurn) && parsedTurn >= 0) {
          absoluteTurn = parsedTurn
        }
      }
    }
    traceId ??= 'trace-stage3'
    absoluteTurn ??= 40 + idx
    const turnRef = `${traceId}#${absoluteTurn}`
    const ts = turn.ts ?? (nowSec - (turns.length - idx) * 30)
    return {
      record: {
        execution_ids: [`exec-${keeper}-${absoluteTurn}`],
        keeper,
        agent_name: `${keeper}-agent`,
        turn_kind: 'direct',
        trace_id: traceId,
        absolute_turn: absoluteTurn,
        turn_ref: turnRef,
        blocks: [
          { block: 'keeper_instructions', bytes: 64, digest: 'a'.repeat(64) },
          { block: 'dynamic_context', bytes: 128, digest: 'b'.repeat(64) },
        ],
        input_components: [
          { component: 'prompt.keeper_instructions', bytes: 64 },
          { component: 'message_user', bytes: 128 },
        ],
        runtime_profile: 'example',
        request_runtime_profile: 'example',
        request_body_bytes: 4096,
        transmitted_atoms: 8,
        model_input_measurement: 'wire_shape',
        model_input_front: { kind: 'at_atom', message: 1, digest: 'c'.repeat(64) },
        response_observed_model_input: null,
        refused_model_input: null,
        raw_trace_run_ref: null,
        selected_model: 'example',
        finish_reason: 'completed',
        context_window: 131072,
        price_input_per_million: 0.15,
        price_output_per_million: 0.6,
        request_latency_ms: 420,
        ttfrc_ms: 120,
        temperature: 0.3,
        top_p: 0.9,
        max_tokens: 4096,
        enable_thinking: true,
        input_tokens: 4096,
        cache_creation_input_tokens: 0,
        cache_read_input_tokens: 2048,
        output_tokens: 256,
        usage_scope: 'per_request',
        ts,
        request_observations: [],
      },
      diff_vs_prev: null,
    }
  })
  const latestTsUnix = entries.length === 0
    ? null
    : Math.max(...entries.map(row => row.record.ts))
  const latestTsIso = latestTsUnix === null
    ? null
    : new Date(Math.floor(latestTsUnix) * 1000).toISOString().replace('.000Z', 'Z')
  return {
    keeper,
    count: entries.length,
    skipped_rows: 0,
    source: 'turn_record',
    producer: 'keeper_agent_run.run_turn|keeper_turn_record_writer',
    durable_store: `.masc/keepers/${keeper}/turn-records`,
    dashboard_surface: '/api/v1/keepers/:name/turn-records',
    freshness_slo_s: 300,
    live_turn_in_progress: false,
    live_turn_started_at_unix: null,
    live_turn_last_progress_at_unix: null,
    latest_ts_unix: latestTsUnix,
    latest_ts_iso: latestTsIso,
    latest_age_s: latestTsUnix === null ? null : 12,
    health: latestTsUnix === null ? 'empty' : 'ok',
    stale_reason: latestTsUnix === null ? 'no_entries' : null,
    memory_os: {
      keeper,
      snapshot_store: `.masc/keepers/${keeper}.memory-current.json`,
      recall_enabled: true,
      revision: 0,
      updated_at: null,
      update_source: null,
      read_errors: [],
      facts: { shown: 0, current: 0, items: [] },
      change: { added: [], removed: [], retained: 0, invalidated: [] },
    },
    entries,
  }
}

/** Strict-decoder-compliant `KeeperCausalWaterfallRelayQuery` GraphQL envelope. */
export function makeCausalWaterfallPayload({
  rootId,
  scopeNotice = CAUSAL_SCOPE_NOTICE,
  truncated = false,
  nodes,
  edges,
}) {
  return {
    data: {
      causalWaterfall: {
        rootId,
        scopeNotice,
        truncated,
        nodes: nodes.map(node => ({
          id: node.id,
          depth: node.depth ?? 0,
          keeper: node.keeper,
          kind: node.kind ?? 'TURN',
          turnRef: node.turnRef ?? null,
          recordedAt: node.recordedAt ?? 1_795_000_500,
          requestLatencyMs: node.requestLatencyMs ?? null,
          patchId: node.patchId ?? null,
          cableId: node.cableId ?? null,
          verificationId: node.verificationId ?? null,
          gap: node.gap ?? null,
        })),
        edges,
      },
    },
  }
}

/** Strict-decoder-compliant `GET /api/v1/keepers/fleet-edges` JSON body (exact allowed keys). */
export function makeFleetEdgesPayload({
  window_s = 3600,
  max_edges = 64,
  truncated = false,
  degraded_sources = [],
  nodes,
  edges,
}) {
  return {
    window_s,
    max_edges,
    scope_notice: FLEET_EDGES_SCOPE_NOTICE,
    truncated,
    degraded_sources,
    nodes,
    edges,
  }
}

/**
 * Provides clean empty-state chat/waiting/turn-records responses for Keepers
 * beyond `dawn`/`mist` (e.g. `noon`, `rain`, `sunset`) so multi-keeper
 * workbench tests never trigger unhandled fixture reads.
 */
export async function installKeeperAuxiliaryMocks(page, {
  turnRecordsByKeeper = {},
  extraKeepers = ['noon', 'rain', 'sunset', 'tide', 'moon', 'star'],
} = {}) {
  const extraSet = new Set(extraKeepers)
  await page.route(url => /^\/api\/v1\/keepers\/[^/]+\/(turn-records|chat\/history\/page|chat\/operations|waiting-inventory)$/.test(url.pathname), route => {
    const url = new URL(route.request().url())
    const [, , , , keeper, ...rest] = url.pathname.split('/')
    const tail = rest.join('/')
    if (tail === 'turn-records') {
      const turns = turnRecordsByKeeper[keeper] ?? [{ absoluteTurn: 1, turnRef: `trace-${keeper}#1` }]
      return route.fulfill({ headers: INSTANCE_HEADERS, json: makeTurnRecordsResponse(keeper, turns) })
    }
    if (!extraSet.has(keeper)) return route.fallback()
    if (tail === 'chat/history/page') {
      return route.fulfill({ headers: INSTANCE_HEADERS, json: { has_more: false, next_cursor: null, messages: [] } })
    }
    if (tail === 'chat/operations') {
      return route.fulfill({ headers: INSTANCE_HEADERS, json: { schema: 'masc.keeper_chat_operations.list.v1', state: 'Queued', operations: [] } })
    }
    if (tail === 'waiting-inventory') {
      return route.fulfill({ headers: INSTANCE_HEADERS, json: { total_row_count: 0, oldest_age_seconds: null, rows: [] } })
    }
    return route.fallback()
  })
}

/**
 * Installs Stage 4 Files tab / Code Side Panel / Symbol & Grep Drawer mocks
 * (`/api/v1/workspace/{children,file,search}`, `/api/v1/git/{checkouts,changes,log,diff}`,
 * `/api/v1/lsp/symbol-lookup`).
 */
export async function installKeeperWorkspaceMocks(page, config) {
  const {
    treeByDir = {},
    filesByPath = {},
    checkouts = [],
    changesByFolder = {},
    diffsByPath = {},
    logsByPath = {},
    symbolLookupHandler,
    workspaceSearchHandler,
  } = config

  const calls = {
    children: [],
    file: [],
    checkouts: [],
    changes: [],
    log: [],
    diff: [],
    symbolLookup: [],
    workspaceSearch: [],
  }

  await page.route(url => (
    url.pathname.startsWith('/api/v1/workspace/')
    || url.pathname.startsWith('/api/v1/git/')
    || url.pathname === '/api/v1/lsp/symbol-lookup'
  ), async route => {
    const url = new URL(route.request().url())
    const path = url.searchParams.get('path') ?? ''
    const keeper = url.searchParams.get('keeper') ?? ''

    if (url.pathname === '/api/v1/workspace/children') {
      calls.children.push({ keeper, path })
      const nodes = treeByDir[path] ?? []
      return route.fulfill({ headers: INSTANCE_HEADERS, json: nodes })
    }

    if (url.pathname === '/api/v1/workspace/file') {
      calls.file.push({ keeper, path })
      const file = filesByPath[path]
      if (!file) return route.fulfill({ status: 404, headers: INSTANCE_HEADERS, json: { ok: false, error: 'not found' } })
      return route.fulfill({ headers: INSTANCE_HEADERS, json: { ok: true, content: file.content, revision: file.revision } })
    }

    if (url.pathname === '/api/v1/git/checkouts') {
      calls.checkouts.push({ keeper })
      return route.fulfill({ headers: INSTANCE_HEADERS, json: { folders: checkouts, complete: true } })
    }

    if (url.pathname === '/api/v1/git/changes') {
      calls.changes.push({ keeper, path })
      const entry = changesByFolder[path]
      if (!entry) {
        return route.fulfill({
          headers: INSTANCE_HEADERS,
          json: {
            root: path,
            uncommitted: { files: [], total: 0, withheld: 0 },
            committed: { kind: 'since_unknown' },
          },
        })
      }
      return route.fulfill({ headers: INSTANCE_HEADERS, json: entry })
    }

    if (url.pathname === '/api/v1/git/log') {
      calls.log.push({ keeper, path })
      return route.fulfill({ headers: INSTANCE_HEADERS, json: { ok: true, commits: logsByPath[path] ?? [] } })
    }

    if (url.pathname === '/api/v1/git/diff') {
      calls.diff.push({ keeper, path, commit: url.searchParams.get('commit'), baseRef: url.searchParams.get('base_ref') })
      const diff = diffsByPath[path]
      if (!diff) return route.fulfill({ headers: INSTANCE_HEADERS, json: { unified: [], has_changes: false } })
      return route.fulfill({ headers: INSTANCE_HEADERS, json: diff })
    }

    if (url.pathname === '/api/v1/lsp/symbol-lookup') {
      const symbol = url.searchParams.get('symbol') ?? ''
      calls.symbolLookup.push({ keeper, symbol, path })
      const res = await symbolLookupHandler({ keeper, symbol, path })
      return route.fulfill({
        status: res.status ?? 200,
        headers: INSTANCE_HEADERS,
        json: res.body,
      })
    }

    if (url.pathname === '/api/v1/workspace/search') {
      const q = url.searchParams.get('q') ?? ''
      const ignoreCase = url.searchParams.get('ignore_case') === '1'
      calls.workspaceSearch.push({ keeper, path, q, ignoreCase })
      const res = await workspaceSearchHandler({ keeper, path, q, ignoreCase })
      return route.fulfill({
        status: res.status ?? 200,
        headers: INSTANCE_HEADERS,
        json: res.body,
      })
    }

    return route.fallback()
  })

  return calls
}

/**
 * Installs Stage 4 docked `sandbox_pty` mocks:
 * - Read-only SSE `/api/v1/dashboard/execute-output/:keeper` via `page.addInitScript`
 *   (matching `theme-firecracker.mjs` so browser `fetch` ReadableStream works cleanly).
 * - Workspace pool snapshot `/api/v1/infra/sandboxes/workspace-pool` matching
 *   `decodeDockedWorkspacePool` strictly.
 * - Interactive WebSocket PTY `/api/v1/infra/sandboxes/workspace-pool/terminal` via
 *   `page.routeWebSocket`.
 */
export async function installDockedTerminalMocks(page, {
  keepers = ['dawn', 'mist', 'noon'],
  workerName = 'masc-fc-stage4',
  revision = 'stage4-rev-1',
  terminalRevision = 'stage4-term-rev-1',
  source = 'a'.repeat(40) + '/clean',
  sseLinesByKeeper = {},
}) {
  const nowSec = Math.floor(Date.now() / 1000)
  const poolData = {
    selection: 'default',
    revision,
    terminal_revision: terminalRevision,
    source,
    observed_at: nowSec,
    refreshing: false,
    operation: null,
    worker: {
      state: 'running',
      name: workerName,
      local_shim: true,
      usage: {
        worker_current: true,
        shim_source: source,
        scheduler: { capacity: { stopping: false } },
        guests: keepers.map((keeper, idx) => ({
          keeper,
          state: 'running',
          id: `vm-${keeper}`,
          generation: `${String(idx + 1).repeat(8)}${'f'.repeat(24)}`,
          users: 0,
          operator_console: true,
          terminal: false,
        })),
      },
    },
  }

  await page.addInitScript(({ linesByKeeper }) => {
    const stats = { connects: [], aborts: [] }
    window.__stage4SseStats = stats
    const originalFetch = window.fetch.bind(window)
    window.fetch = (input, init) => {
      const url = new URL(input instanceof Request ? input.url : String(input), location.href)
      const match = /^\/api\/v1\/dashboard\/execute-output\/([^/]+)$/.exec(url.pathname)
      if (!match) return originalFetch(input, init)
      const keeper = decodeURIComponent(match[1])
      stats.connects.push(keeper)
      const lines = linesByKeeper[keeper] ?? [
        { seq: 1, stream: 'cmd', text: 'echo stage4-ready' },
        { seq: 2, stream: 'stdout', text: `sandbox ready (${keeper})` },
      ]
      const snapshot = { type: 'snapshot', lines }
      const stream = new ReadableStream({
        start(controller) {
          controller.enqueue(new TextEncoder().encode(`event: snapshot\ndata: ${JSON.stringify(snapshot)}\n\n`))
          init?.signal?.addEventListener('abort', () => {
            stats.aborts.push(keeper)
            try { controller.close() } catch { /* already closed */ }
          }, { once: true })
        },
      })
      return Promise.resolve(new Response(stream, {
        status: 200,
        headers: { 'content-type': 'text/event-stream' },
      }))
    }
  }, { linesByKeeper: sseLinesByKeeper })

  await page.route(url => url.pathname === '/api/v1/infra/sandboxes/workspace-pool', route => {
    if (route.request().method() !== 'GET') return route.fallback()
    poolData.observed_at = Math.floor(Date.now() / 1000)
    return route.fulfill({
      headers: INSTANCE_HEADERS,
      json: { schema_version: 1, instance_id: INSTANCE_ID, generated_at_unix: poolData.observed_at, data: poolData },
    })
  })

  const ws = {
    connections: 0,
    totalOpens: 0,
    closedCount: 0,
    opens: [],
    keys: '',
    sizes: [],
    acks: 0,
  }

  await page.routeWebSocket(url => url.pathname === '/api/v1/infra/sandboxes/workspace-pool/terminal', socket => {
    ws.connections += 1
    socket.onMessage(frame => {
      if (typeof frame !== 'string') {
        const text = frame.toString()
        ws.keys += text
        socket.send('written')
        if (ws.keys.endsWith('pwd\r')) {
          socket.send(Buffer.from('pwd\r\n/masc-work/stage4\r\n$ '))
        }
        return
      }
      const msg = JSON.parse(frame)
      if (msg.type === 'open') {
        ws.totalOpens += 1
        ws.opens.push(msg)
        socket.send('ready')
        socket.send(Buffer.from('\x1b[32mguest shell ready\x1b[0m\r\n$ '))
      } else if (msg.type === 'resize') {
        ws.sizes.push(msg)
        socket.send('written')
      } else if (msg.type === 'ack') {
        ws.acks += 1
      }
    })
    socket.onClose(() => {
      ws.connections -= 1
      ws.closedCount += 1
    })
  })

  return { poolData, ws }
}

/**
 * Installs Stage 4 Infra Repos (`#/settings/repositories`) mocks for
 * `ReposReadsQuery`, `GET /api/v1/git/status`, and `GET /api/v1/ide/repository-activity`.
 */
export async function installRepoActivityMocks(page, gqlMock, {
  repoId = 'masc-demo',
  repoName = 'masc-demo',
  slug = 'example/masc-demo',
  changes = [],
}) {
  gqlMock.setHandler('ReposReadsQuery', () =>
    gqlRepositories([gqlRepository(repoId, { name: repoName, slug })]),
  )

  await page.route(url => url.pathname === '/api/v1/git/status' || url.pathname === '/api/v1/ide/repository-activity', route => {
    const url = new URL(route.request().url())
    if (url.pathname === '/api/v1/git/status') {
      return route.fulfill({
        headers: INSTANCE_HEADERS,
        json: {
          branch: { head: 'main', upstream: { name: 'origin/main', ahead: 1, behind: 0 } },
          changes: [],
        },
      })
    }
    return route.fulfill({
      headers: INSTANCE_HEADERS,
      json: {
        ok: true,
        data: {
          incomplete: 0,
          unattributed: 0,
          changes,
        },
      },
    })
  })
}

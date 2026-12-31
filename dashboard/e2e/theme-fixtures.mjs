// The real dashboard calls an ephemeral loopback server. Nothing is forwarded
// to an operator's workspace, including when a page asks for something new.
import { createServer } from 'node:http'
import { once } from 'node:events'
import { previewFetch } from '../fixtures/browser-schedules/requests.ts'
import { observerHeaders } from '../fixtures/observer/headers.ts'
import { readObserverCursor } from '../src/lib/observer-protocol.ts'
import boardList from '../src/__generated__/BoardListQuery.graphql.ts'
import boardPost from '../src/__generated__/BoardPostQuery.graphql.ts'
import boardFeed from '../src/__generated__/FeedBoardPostsQuery.graphql.ts'
import worldBoard from '../src/__generated__/WorldBoardQuery.graphql.ts'
import inboxGoals from '../src/__generated__/InboxGoalsQuery.graphql.ts'
import { fakeBoard, fakeComment, fakePost } from '../src/test-support/board-graphql.ts'
import { graphqlOperation, graphqlText, parseGraphqlRequest } from '../src/test-support/graphql-request.ts'
import { makeKeepersRosterGqlEnvelope, makeKeepersTurnsGqlEnvelope } from '../src/test-support/keepers-graphql.ts'
import { makeExample } from '../src/test-support/model-settings.ts'
import { quietPulseResponse } from '../src/test-support/pulse-graphql.ts'
import { routeQuery, routeResponse } from './theme-route-fixtures.mjs'

const names = ['dawn', 'mist', 'noon', 'rain', 'sunset', 'tide', 'moon', 'star']
export const missingPortraits = new Set(names.map(name => `/api/v1/keepers/${name}/portrait.png`))
const instance = observerHeaders['x-masc-sse-instance-id']

export function previewAccount(id) {
  return {
    session: { user_id: id, csrf_token: 'fixture-only', workspace_id: 'example' },
    whoami: { principal: { kind: 'human', id }, role: 'admin', workspace_id: 'example', observer_instance_id: instance },
  }
}
const account = previewAccount('example')

const keepers = names.map((name, index) => ({
  name, status: 'active', phase: 'ready', health: 'ok', attention: { state: 'clear' },
  ownership: 'operator', keepalive_running: true, activation_mode: 'always', runtime_id: 'example',
  candle_balance_milli: (index + 1) * 1000, candle_account_revision: 1,
}))

const waxes = ['PEACH', 'SKY', 'BUTTER', 'MINT', 'ROSE', 'LAVENDER', 'IVORY', 'CHARCOAL']
const candles = names.map((name, index) => ({
  name,
  observation: {
    __typename: 'KeeperRosterReady',
    portrait: {
      __typename: 'KeeperPortraitReady', style: 'GOTHIC',
      body: {
        wax: waxes[index], halfWidth: 0.29, halfHeight: 0.4, corner: 0.1, drips: [],
        flame: index % 2 ? 'GOLD' : 'EMBER', flameSize: 1, flameLean: 0, twinFlame: false,
        horns: index % 2 ? 'NUB' : 'RAM', hornColour: 'SOOT', hornLength: 1,
        eyes: index % 2 ? 'DOT' : 'HAPPY', mouth: 'SMILE', blush: true,
      },
    },
  },
}))

const patchbay = {
  groups: [], refusedGroups: [], unresolvedKeepers: [], patches: [], refusedPatches: [],
  shutGuestPaths: [], templates: [], refusedTemplates: [], availableTools: [], availableAddons: [],
  outJacks: [], localSignals: [], goalThroughput: { linkedGoalIds: [] }, configuredKeeperNames: names,
  passageRecord: { readError: null, unreadQueues: [], oldestAt: null, unreadableLineCount: 0 },
  outsideTextWriters: [], outsideTextEffects: [], outsideTextReadable: true, outsideTextProblems: [],
  walkToolNames: [], walkMemoryNames: [], walkHostKeeperNames: [], aiCoverAvailable: false,
}

export const searchTerm = '오늘'
export const boardSearch = {
  match: fakePost('today', {
    title: searchTerm + '의 관측', body: '새벽에 본 하늘', hearth: 'sky', votes: 4,
    comments: [fakeComment('stars', { author: 'dawn', content: '동쪽 능선 위에도 별이 하나 더 보여요.', votes: 2 })],
  }),
  credits: { post: 11, comment: 7 },
  other: fakePost('yesterday', { title: '어제의 기록', body: '저녁 산책', hearth: 'walks' }),
}
const boardReads = new Map([boardList, boardPost, boardFeed, worldBoard].map(({ params }) => [params.name, params.text]))
export const reviewedSubmission = {
  hash: 'a'.repeat(64),
  note: '2월 1일 밤 9시 관측 기록입니다.\n일지 뒷장에 사진을 덧붙였습니다.',
}

async function query(url, init) {
  const data = fields => Response.json({ data: fields })
  const request = parseGraphqlRequest(url, init)
  if (request && boardReads.has(request.op)) {
    // The built app sends document IDs. Execute the same Relay documents
    // and variables against the schema used by the Board interaction tests.
    const board = fakeBoard([boardSearch.match, boardSearch.other])
    if (request.op === worldBoard.params.name) {
      board.posts.push(...Array.from({ length: 12 }, (_, i) => fakePost('log-' + i, {
        title: '항구 관측 일지 ' + (i + 1), createdAtIso: '2026-12-22T05:00:00Z',
      })))
    }
    board.credits.set(boardSearch.match.author, boardSearch.credits.post)
    board.credits.set(boardSearch.match.comments[0].author, boardSearch.credits.comment)
    if (request.op === boardPost.params.name && request.vars?.postId === boardSearch.other.postId) {
      board.unreadableSources = ['VOTES']
    }
    const body = JSON.stringify({
      operationName: request.op,
      query: graphqlText(url, init) ?? boardReads.get(request.op),
      variables: request.vars,
    })
    const answer = await board.fetch(url, { body })
    if (board.faults.length) throw new Error(board.faults.join('\n'))
    return answer
  }
  switch (request?.op) {
    case 'ShellStateHostDiskQuery':
      return data({ hostDisk: {
        status: 'OK', healthStatus: 'HEALTHY', exhaustionTotal: 0,
        filesystem: { __typename: 'DashboardShellDiskFilesystemMeasured', capacityPercent: 40 },
      } })
    case 'modelsScreenQuery':
      return data({ modelSettings: makeExample() })
    case 'LookCandlesQuery':
      return data({ keepers: { nextOffset: null, members: candles } })
    case 'GraphqlHiveStatusReadQuery':
      return data({ graphqlHiveStatus: {
        settings: 'ABSENT', target: null, settingsProblems: [], deployment: null,
        publish: { __typename: 'GraphqlHivePublishOff', offReason: 'SETTINGS' },
        usage: { __typename: 'GraphqlHiveUsageOff', offReason: 'SETTINGS' },
      } })
    case 'HarnessCorrectionsQuery':
      return data({ harnessCorrections: {
        unreadableRecordCount: 0,
        recent: [{
          verdict: {
            taskId: 'task-31', taskTitle: '관측 일지의 빠진 날짜 확인', agentName: 'dawn',
            evaluatorRuntime: 'reviewer', timestamp: 1770000000, decision: 'REJECT',
            reason: '빠진 날짜의 관측 자료를 찾지 못했습니다.', notesHash: reviewedSubmission.hash,
          },
          latestReadableLabel: { decision: 'REJECT', timestamp: 1770000300, sharesSubmittedNote: false },
        }],
      } })
    case 'HarnessSubmissionQuery':
      if (request.vars.key !== reviewedSubmission.hash) throw new Error('Unexpected submission identity')
      return data({ harnessCorrections: { submittedNote: reviewedSubmission.note } })
    case 'TaskSourcesPlanningQuery':
    case inboxGoals.params.name:
    case 'WorkflowsTabQuery':
      return data({ planning: { __typename: 'PlanningSnapshot', goals: [] } })
    case 'PatchbayRelayQuery':
      return data({ patchbay })
    case 'FeedTasksQuery':
    case 'TaskSourcesExecutionQuery':
      return data({ tasks: {
        __typename: 'TasksSnapshot', currentTasks: [],
        backlog: { todo: 0, claimed: 0, inProgress: 0, awaitingVerification: 0, done: 0, cancelled: 0 },
      } })
    case 'KeeperGroupsQuery':
      return data({ keeperGroups: { __typename: 'KeeperGroupsSnapshot', groups: [], configuredKeeperNames: names } })
    case 'KeeperRosterRelayQuery':
    case 'KeeperRosterNamesQuery':
    case 'PulseDataKeepersQuery':
      return Response.json(makeKeepersRosterGqlEnvelope({ keepers, observer_instance_id: instance }))
    case 'KeeperTurnsRelayQuery':
      return Response.json(makeKeepersTurnsGqlEnvelope({
        observer_instance_id: instance,
        keepers: names.map(name => ({
          keeper_name: name, status: 'ok',
          turn: { lane: 'chat_operation', owner_key: name, started_at_unix: Date.now() / 1000 - 60, preview: null },
        })),
      }))
    case 'KeeperIdentityConnectionsQuery': return data({ keeperIdentityConnections: [] })
    case 'PersonalKeepersWireListQuery':
      return data({ personalKeepers: [
        { keeperId: 'dawn', engineName: 'personal-dawn', runtimeId: 'example', readers: 'OWNER_ONLY' },
      ] })
    case 'PersonalKeepersWireProviderAccountsQuery':
      return data({ providerAccounts: {
        accounts: [{ providerAccountId: 'preview', kind: 'LOGIN', integrationId: 'claude', blocked: null }],
        runtimes: [{ runtimeId: 'example', providerAccountId: 'preview', model: 'example',
          effort: null, thinking: null, unread: null }],
      } })
    case 'KeeperChannelBindingsQuery': return data({ gateConnectors: [] })
    case 'KeeperAddonSubscriptionsQuery': return data({ keeperAddonSubscriptions: [] })
    case 'KeeperToolApprovalModesQuery':
      return data({ keeperToolApprovalModes: { defaultMode: 'AUTO', overrides: [], restoreError: null } })
    case 'KeeperBoardAttentionQuery':
      return data({ keeperBoardAttention: { keepers: [], errors: [] } })
    case 'ScheduledAutomationPageQuery':
    case 'ScheduledAutomationDetailQuery':
      return previewFetch(url, init)
    default:
      return routeQuery(request) ?? quietPulseResponse(url, init)
  }
}

async function answer(request, response, missing, observers, held) {
  const url = new URL(request.url, 'http://fixture.invalid')
  const path = url.pathname
  const pending = held.get(request.url)
  if (pending) await pending
  const json = value => {
    response.writeHead(200, { 'Content-Type': 'application/json' })
    response.end(JSON.stringify(value))
  }
  // These example keepers use their initials in the dashboard.
  if (request.method === 'GET' && missingPortraits.has(path)) {
    response.writeHead(404)
    response.end()
    return
  }
  switch (path) {
    case '/api/v1/runtime/alerts': return json({ instance_id: instance, alerts: [] })
    case '/api/v1/keepers/mist/waiting-inventory':
    case '/api/v1/keepers/dawn/waiting-inventory':
      return json({ total_row_count: 0, oldest_age_seconds: null, rows: [] })
    case '/api/v1/dashboard/keepers/deletions':
      return json({ operations: [], errors: [], configuration_removals: [], configuration_errors: [] })
    case '/api/v1/keepers/mist/chat/history/page': {
      const start = Math.floor(Date.now() / 1000) - 1200
      return json({
        has_more: false, next_cursor: null,
        messages: Array.from({ length: 12 }, (_, i) => [
          { id: 'question-' + i, role: 'user', speaker_authority: 'owner', ts: start + i * 60,
            content: '지난 메모 ' + (i + 1) + '번을 펼쳐 줘.' },
          { id: 'answer-' + i, role: 'assistant', ts: start + i * 60 + 10, content: '메모를 펼쳤습니다.' },
        ]).flat(),
      })
    }
    case '/api/v1/keepers/dawn/chat/history/page': {
      const now = Math.floor(Date.now() / 1000)
      return json({
        has_more: false, next_cursor: null,
        messages: [
          { id: 'lost', role: 'request_failure', ts: now - 235, content: '연결이 끊겨 응답을 받지 못했습니다.' },
          { id: 'question', role: 'user', ts: now - 180, speaker_authority: 'owner', content: '오늘 첫 일정이 뭐야?' },
          { id: 'read', role: 'tool', ts: now - 150, tool_call_name: 'calendar', content: '{"day":"today"}' },
          { id: 'answer', role: 'assistant', ts: now - 120, content: '아침에 어제 남긴 메모를 모아요. 이어서 오늘 할 일을 정리해요.' },
        ],
      })
    }
    case '/api/v1/keepers/mist/chat/operations':
    case '/api/v1/keepers/dawn/chat/operations':
      return json({ schema: 'masc.keeper_chat_operations.list.v1', state: 'Queued', operations: [] })
    case '/api/v1/auth/keepers/conversation': {
      if (request.method !== 'GET' || url.searchParams.get('keeper_id') !== 'dawn') break
      const now = Date.now()
      return json({
        keeper_id: 'dawn', current_conversation_id: 'diary', conversation_id: 'diary',
        conversations: [{ conversation_id: 'diary', provider_account_id: 'preview', started_at_ms: now - 90_000 }],
        turns: [
          { message: '어제 어디까지 썼지?', asked_at_ms: now - 65_000, outcome: 'answered',
            text: '달이 지기 전까지 썼어요.', model: 'example', answered_at_ms: now - 60_000 },
          { message: '다음 장을 펴 줘.', asked_at_ms: now - 35_000, outcome: 'failed',
            failure: 'no_answer', failed_at_ms: now - 30_000, model_may_have_read: true },
        ],
      })
    }
    case '/api/v1/config/schema':
      return json({
        schema_version: 1, instance_id: instance, generated_at_unix: Date.now() / 1000,
        data: {
          target: 'runtime', file_exists: true, file_sha256: 'example-revision',
          categories: [{
            id: 'observability_ops', title: 'General & UI', field_count: 1, fields: [{
              table: 'server', key: 'log_level', full_key: 'server.log_level', type: 'enum',
              current_value: 'info', default_value: 'warn', shipped_value: 'warn',
              provenance: 'project', value_state: 'written_unlike_shipped', reload_scope: 'hot_reload',
              secret: false, writable: true, description: '서버 로그 레벨',
              enum_values: ['debug', 'info', 'warn', 'error'],
            }],
          }, {
            id: 'routing_failover', title: 'Routing', field_count: 3, fields: [
              { key: 'enable_thinking', type: 'boolean', current_value: true, default_value: true },
              {
                key: 'temperature', type: 'float', current_value: 0.4, default_value: 0.7, value_state: 'written_unlike_shipped',
                range: { kind: 'float', min_inclusive: 0, min_exclusive: null, max_inclusive: 2, max_exclusive: null },
              },
              {
                key: 'first_event_timeout_sec', type: 'integer', unit: 'seconds', current_value: 120, default_value: 120,
                range: { kind: 'integer', min_inclusive: 1, max_inclusive: null },
              },
            ].map(field => ({
              table: 'turn', full_key: 'turn.' + field.key, shipped_value: field.default_value, provenance: 'project',
              value_state: 'written_as_shipped', reload_scope: 'hot_reload', secret: false, writable: true, description: field.key, ...field,
            })),
          }],
        },
      })
    case '/health': return json({ account_mode: 'Multi_account', auth_methods: {} })
    case '/health/ready': return json({ ready: true })
    case '/auth/session': return json(account.session)
    case '/api/v1/auth/whoami': return json(account.whoami)
    case '/api/v1/lane-addons/asks': return json({ asks: [] })
    case '/api/v1/models/metrics/stream':
    case '/api/v1/tool-metrics/series/stream':
    case '/api/v1/dashboard/logs/stream':
    case '/api/v1/auth/events': {
      // The authenticated observer flushes its private stream immediately.
      // Keep the proxy from serving a buffered or cached answer to a new tab.
      const observing = path === '/api/v1/auth/events'
      const cursor = observing ? readObserverCursor(new Headers(request.headers)) : null
      response.writeHead(200, observing ? {
        ...observerHeaders, 'Cache-Control': 'private, no-store', 'X-Accel-Buffering': 'no', Connection: 'close',
        ...(cursor?.instance === instance && { 'x-masc-sse-replay': 'resumed' }),
      } : observerHeaders)
      if (observing) response.flushHeaders()
      response.write(': connected\n\n')
      // The complete route tour outlives the observer's first idle period.
      const heartbeatMs = Number(observerHeaders['x-masc-sse-idle-timeout-ms']) / 2
      const timer = setInterval(() => response.write(': keep-alive\n\n'), heartbeatMs)
      if (observing) observers.add(response)
      response.once('close', () => {
        clearInterval(timer)
        observers.delete(response)
      })
      return
    }
  }
  let body = ''
  for await (const chunk of request) body += chunk
  const init = { method: request.method, body: body || undefined }
  const result = await (path === '/graphql' ? query(url, init) : routeResponse(url, init, instance) ?? previewFetch(url, init))
  if (!result.ok) missing.add(graphqlOperation(url, init) ?? path)
  response.writeHead(result.status, { 'Content-Type': 'application/json' })
  response.end(await result.text())
}

export async function themeFixtures() {
  const missing = new Set()
  const observers = new Set()
  const held = new Map()
  const nextStream = new Map()
  const server = createServer((req, res) => {
    const open = req.method === 'POST' && nextStream.get(req.url)
    if (open) {
      nextStream.delete(req.url)
      req.resume()
      res.writeHead(200, { 'Content-Type': 'text/event-stream', 'Cache-Control': 'private, no-store' })
      open(res)
      return
    }
    answer(req, res, missing, observers, held).catch(error => {
      res.destroy(error)
      console.error(error)
      process.exitCode = 1
    })
  })
  server.listen(0, '127.0.0.1')
  await once(server, 'listening')
  function notify(payload) {
    if (!observers.size) throw new Error('No dashboard observer connected')
    const event = JSON.stringify(payload)
    for (const stream of observers) stream.write(`data: ${event}\n\n`)
  }
  function hold(path) {
    const { promise, resolve } = Promise.withResolvers()
    held.set(path, promise)
    return () => {
      if (held.get(path) === promise) held.delete(path)
      resolve()
    }
  }
  return {
    missing,
    hold,
    pauseObserver() {
      if (!observers.size) throw new Error('No dashboard observer connected')
      const resume = hold('/api/v1/auth/events')
      for (const stream of observers) stream.end()
      return resume
    },
    streamPost(path, open) {
      if (nextStream.has(path)) throw new Error('Pending stream at ' + path)
      nextStream.set(path, open)
    },
    notifyDataset(change) {
      notify({ type: 'workspace_dataset_changed', ...change })
    },
    notifyBoard(params) {
      notify({ jsonrpc: '2.0', method: 'notifications/board', params })
    },
    origin: `http://127.0.0.1:${server.address().port}`,
    close() {
      server.close()
      server.closeAllConnections()
      if (missing.size) console.info('Reads without fixtures', [...missing])
    },
  }
}

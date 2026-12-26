// The real dashboard calls an ephemeral loopback server. Nothing is forwarded
// to an operator's workspace, including when a page asks for something new.
import { createServer } from 'node:http'
import { once } from 'node:events'
import { previewFetch } from '../fixtures/browser-schedules/requests.ts'
import { observerHeaders } from '../fixtures/observer/headers.ts'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'
import { makeKeepersRosterGqlEnvelope, makeKeepersTurnsGqlEnvelope } from '../src/test-support/keepers-graphql.ts'
import { makeExample } from '../src/test-support/model-settings.ts'
import { quietPulseResponse } from '../src/test-support/pulse-graphql.ts'

const names = ['dawn', 'mist', 'noon', 'rain', 'sunset', 'tide', 'moon', 'star']
const missingPortraits = new Set(names.map(name => `/api/v1/keepers/${name}/portrait.png`))
const instance = observerHeaders['x-masc-sse-instance-id']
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
  outJacks: [], goalThroughput: { linkedGoalIds: [] }, configuredKeeperNames: names,
  passageRecord: { readError: null, unreadQueues: [], oldestAt: null, unreadableLineCount: 0 },
  outsideTextWriters: [], outsideTextEffects: [], outsideTextReadable: true, outsideTextProblems: [],
  walkToolNames: [], walkMemoryNames: [], walkHostKeeperNames: [], aiCoverAvailable: false,
}

function query(url, init) {
  const data = fields => Response.json({ data: fields })
  switch (graphqlOperation(url, init)) {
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
    case 'TaskSourcesPlanningQuery':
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
    case 'KeeperChannelBindingsQuery': return data({ gateConnectors: [] })
    case 'KeeperAddonSubscriptionsQuery': return data({ keeperAddonSubscriptions: [] })
    case 'KeeperToolApprovalModesQuery':
      return data({ keeperToolApprovalModes: { defaultMode: 'AUTO', overrides: [], restoreError: null } })
    case 'BoardTabHearthsQuery': return data({ boardHearths: [] })
    case 'BoardTabSubBoardsQuery':
      return data({ boardSubBoards: { __typename: 'BoardSubBoardsReady', subBoards: [] } })
    case 'FeedBoardPostsQuery':
    case 'BoardTabPostsQuery':
      return data({ boardPosts: { hasMore: false, filteredOutCount: 0, signalScanTruncated: false, posts: [] } })
    case 'LaneAddonsRelayQuery':
    case 'ScheduledAutomationPageQuery':
    case 'ScheduledAutomationDetailQuery':
      return previewFetch(url, init)
    default:
      return quietPulseResponse(url, init)
  }
}

async function answer(request, response, missing, streams) {
  const url = new URL(request.url, 'http://fixture.invalid')
  const path = url.pathname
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
    case '/api/v1/keepers/dawn/waiting-inventory':
      return json({ total_row_count: 0, oldest_age_seconds: null, rows: [] })
    case '/api/v1/dashboard/keepers/deletions':
      return json({ operations: [], errors: [], configuration_removals: [], configuration_errors: [] })
    case '/api/v1/keepers/dawn/chat/history/page': {
      const now = Math.floor(Date.now() / 1000)
      return json({
        has_more: false, next_cursor: null,
        messages: [
          { id: 'question', role: 'user', ts: now - 180, speaker_authority: 'owner', content: '오늘 첫 일정이 뭐야?' },
          { id: 'answer', role: 'assistant', ts: now - 120, content: '아침에 어제 남긴 메모를 모아요. 이어서 오늘 할 일을 정리해요.' },
        ],
      })
    }
    case '/api/v1/keepers/dawn/chat/operations':
      return json({ schema: 'masc.keeper_chat_operations.list.v1', state: 'Queued', operations: [] })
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
          }],
        },
      })
    case '/health': return json({ account_mode: 'Multi_account', auth_methods: {} })
    case '/health/ready': return json({ ready: true })
    case '/auth/session': return json({ user_id: 'example', csrf_token: 'fixture-only', workspace_id: 'example' })
    case '/api/v1/auth/whoami': return json({
      principal: { kind: 'human', id: 'example' }, role: 'admin', workspace_id: 'example', observer_instance_id: instance,
    })
    case '/api/v1/auth/sessions': {
      const now = Date.now()
      const hourMs = 60 * 60 * 1000
      return json({
        recorded_since_ms: now - hourMs,
        sessions: [{
          session_id: 'example-browser', current: true, status: 'open', client: 'Chromium',
          issued_at_ms: now - hourMs, last_used_at_ms: now, expires_at_ms: now + hourMs,
        }],
      })
    }
    case '/api/v1/lane-addons/asks': return json({ asks: [] })
    case '/api/v1/auth/events':
      response.writeHead(200, observerHeaders)
      response.write(': connected\n\n')
      streams.add(response)
      response.once('close', () => streams.delete(response))
      return
  }
  let body = ''
  for await (const chunk of request) body += chunk
  const init = { method: request.method, body: body || undefined }
  const result = await (path === '/graphql' ? query(url, init) : previewFetch(url, init))
  if (!result.ok) missing.add(graphqlOperation(url, init) ?? path)
  response.writeHead(result.status, { 'Content-Type': 'application/json' })
  response.end(await result.text())
}

export async function themeFixtures() {
  const missing = new Set()
  const streams = new Set()
  const server = createServer((req, res) => {
    answer(req, res, missing, streams).catch(error => {
      res.destroy(error)
      console.error(error)
      process.exitCode = 1
    })
  })
  server.listen(0, '127.0.0.1')
  await once(server, 'listening')
  return {
    origin: `http://127.0.0.1:${server.address().port}`,
    notify(change) {
      if (!streams.size) throw new Error('No connected observer in the theme gallery')
      const data = JSON.stringify({ type: 'workspace_dataset_changed', ...change })
      for (const stream of streams) stream.write(`data: ${data}\n\n`)
    },
    close() {
      server.close()
      server.closeAllConnections()
      if (missing.size) console.info('Reads without fixtures', [...missing])
    },
  }
}

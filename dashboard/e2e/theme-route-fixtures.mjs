// Read examples for the gallery's route tour. Keep the same Relay envelopes and
// decoders as each screen's tests. Unrecognised operations stay unserved.
import { skillCatalog } from './theme-skill-editor.mjs'
import { constitutionFixture } from './theme-constitution.mjs'
import { readJournal, workshopConnections, workshopRack } from './theme-workshop.mjs'
import { browserScheduleRack } from '../fixtures/browser-schedules/requests.ts'
import { laneAddonsRelayData } from '../src/test-support/lane-addons-graphql.ts'
import { gqlCandleLedgerReady } from '../src/test-support/candle-graphql.ts'
import { gqlDashboardGateData } from '../src/test-support/gate-graphql.ts'
import { logsReadData } from '../src/test-support/logs-read-graphql.ts'
import {
  makePublishedArtifactDocumentGqlEnvelope, makePublishedArtifactsListingGqlEnvelope,
} from '../src/test-support/published-artifacts-graphql.ts'
import { providerUsageHistoryReadyGqlBody } from '../src/test-support/runtime-accounts-graphql.ts'
import { sandboxesFleetFromLegacy } from '../src/test-support/sandboxes-graphql.ts'
import { modelWindow, toolSeriesGqlBody } from '../src/test-support/tool-series-graphql.ts'
import { normalizeWikiGraphqlFixture } from '../src/test-support/wiki-graphql.ts'
import { exampleObserverLimits, worldMemoryGraphqlBody } from '../src/test-support/world-memory-graphql.ts'
import { scheduleFailuresPath } from '../src/workspaces/work/schedule-observation.ts'

export const documentId = 'artifact-' + 'b'.repeat(32)
export const documentReaderUrl = `https://reports.example.test:9443/shared/artifacts/${documentId}`
const page = '<html data-masc-foundation="on" data-masc-surfaces lang="ko"><body><article class="masc-doc">' +
  '<p class="masc-eyebrow">현장 기록 · 04</p><h1>오늘의 관측</h1>' +
  '<section class="masc-card"><h2>해가 뜨기 전</h2><p>동쪽 하늘의 구름이 먼저 밝아졌습니다.</p>' +
  '<a class="masc-action" href="#notes">관측 일지</a></section></article></body></html>'
const documentRow = {
  id: documentId, revision: 1, title: '오늘의 관측', summary: '새벽에 본 하늘', format: 'html',
  author: 'dawn', created_at: '2026-12-20T21:00:00Z',
  body: { _blob: { sha256: 'a'.repeat(64), bytes: Buffer.byteLength(page) } },
}

// The schedule demo includes undeclared workers. Give the route tour a
// saved installation for each one, including the second one it opens.
export function installations(studio = workshopRack()) {
  const rack = browserScheduleRack()
  const workers = [...rack.instances, studio.worker]
  const declarations = workers.map(instance => ({
    ...rack.configuration.declarations[0],
    id: instance.instance_id, instance_id: instance.instance_id, run_id: instance.run_id,
    title: instance.title, ui_category: instance.package.ui_category,
    ...(instance === studio.worker && { applied_revision: 'sample' }),
    source_path: 'preview/' + instance.instance_id + '.toml',
    application: { kind: 'applied', instance_id: instance.instance_id },
    package: instance.package, binding: instance.binding, visibility: instance.visibility,
  }))
  const instances = workers.map(worker => ({ ...worker, stopping: false }))
  return { ...rack, instances, rows: [...rack.rows, ...studio.rows], coverage: [...rack.coverage, ...studio.coverage],
    configuration: { ...rack.configuration, declarations } }
}

export function routeQuery(request) {
  if (!request) return null
  const { op, vars } = request
  const iso = new Date().toISOString()
  const data = fields => Response.json({ data: fields })
  switch (op) {
    case 'LaneAddonsRelayQuery': return Response.json(laneAddonsRelayData(installations()))
    case 'GoalsTabGoalsQuery':
      return data({ goals: { __typename: 'GoalsSnapshot', goals: [] } })
    case 'GoalsTabReadsVerificationRequestsQuery':
    case 'TaskVerificationsReadQuery':
      return data({ verificationRequests: {
        total: 0, truncated: false, backlogError: null, backlogRecovery: null, awaitingUnresolvedTotal: 0,
        unreadableTotal: 0, requests: [],
      } })
    case 'DashboardShellPathsQuery':
      return data({ dashboardShell: { paths: { effectiveBasePath: '/preview', effectiveMascRoot: '/preview/.masc' } } })
    case 'DashboardGateQuery': return data(gqlDashboardGateData())
    case 'KeeperBoardAttentionQuery': {
      const now = Date.parse(iso) / 1000
      return data({ keeperBoardAttention: {
        keepers: [{
          keeperName: vars.keeper,
          waiting: { count: 2, oldestCreatedAt: now - 300 },
          failed: { count: 1, latestFailedAt: now - 3_600 },
          held: [],
        }],
        errors: [],
      } })
    }
    case 'KeeperCandleLedgerQuery': return data(gqlCandleLedgerReady())
    case 'CandleTabLedgerQuery': return data(gqlCandleLedgerReady({
      supply: { issuedMilli: '3000', burnedMilli: '0', circulatingMilli: '3000', totalSupplyMilli: '3000', activeKeepers: 2 },
      balances: ['dawn', 'mist'].map((keeper, i) => ({
        keeper, balanceMilli: String((i + 1) * 1000), decayedMilli: String((i + 1) * 1000),
        lastEventUnix: 1798000000, ownedItems: [],
        equipped: { face: null, neck: null, head: null, hand: null, base: null, back: null },
      })),
    }))
    case 'WorldConstitutionQuery':
    case 'WorldConstitutionDebateQuery':
    case 'WorldConstitutionSeatQuery':
      return data(constitutionFixture(request))
    case 'MemoryTabWorldMemoryQuery':
      return Response.json(worldMemoryGraphqlBody({
        claims: [{ claimId: 'c-1', claim: '오늘 일정', supportingKeepers: ['dawn'] }],
      }))
    case 'WorldReaderQuery':
    case 'WorldMemoryDiffReadsQuery': {
      const toUnix = Date.parse(iso) / 1000
      return data({ worldMemoryDiff: {
        storeState: 'AVAILABLE', observerLimits: exampleObserverLimits,
        __typename: 'WorldMemoryDiff', observedRev: 1, missingEvidence: 0, retainedFromSeq: 1,
        range: { endTotal: 1, fromUnix: toUnix - 86_400, toUnix },
        retrievalHeat: { hot: 1, warm: 0, cold: 0, neverRetrieved: 0 },
        changes: [{
          __typename: 'WorldMemoryDiffClaimChange', seq: 1, recordedAt: toUnix - 3_600, kind: 'ADDED', claimId: 'c-1',
          currentRef: { claimId: 'c-1', revision: 1, category: 'fact' },
          revision: 1, actor: 'dawn', summary: '일정', claim: '오늘 일정', previousClaim: null,
        }],
      } })
    }
    case 'WikiTabIndexQuery':
    case 'WikiTabLintQuery':
      return Response.json(normalizeWikiGraphqlFixture({ data: { wikiIndex: {
        pages: [], pagesTotal: 0, pagesReadable: 0, pagesUnreadable: 0,
        lint: { counts: [], totalFindings: 0, duplicateTitleCandidates: [], findings: [] },
      } } }))
    case 'PublishedArtifactsListQuery':
      return Response.json(makePublishedArtifactsListingGqlEnvelope({ artifacts: [documentRow] }))
    case 'PublishedArtifactDetailQuery':
      if (vars.artifactId !== documentId) return null
      return Response.json(makePublishedArtifactDocumentGqlEnvelope({
        artifact: documentRow, content: page, shared: true, share_version: 2, share_url: documentReaderUrl,
      }))
    case 'PublishedArtifactChecksQuery':
      return data({ publishedArtifactChecks: { __typename: 'ArtifactChecksListing', checks: [], diagnostics: [] } })
    case 'DashboardExactLaneRunsPageQuery':
      return data({ laneRunsPage: { count: 0, generatedAt: iso, hasMore: false, nextCursor: null, runs: [], total: 0 } })
    case 'QuotasTabKeeperGatewaySpendQuery':
      return data({ keeperGatewaySpend: { daysWithRows: 0, firstDay: iso.slice(0, 10), lastDay: iso.slice(0, 10), rows: [] } })
    case 'ProviderUsageHistoryReadQuery':
      return Response.json(providerUsageHistoryReadyGqlBody({ days: vars.days }))
    case 'UsageTabModelsMetricsQuery':
      return data({ modelsMetrics: { ...modelWindow(vars), models: [], totalEntries: 0, totalErrorEntries: 0 } })
    case 'RuntimeToolSeriesQuery': return Response.json(toolSeriesGqlBody(vars))
    case 'UsageKeepersCostsQuery': return data({ keeperCosts: { keepers: [] } })
    case 'ToolsTabDashboardToolsQuery': return data({ dashboardTools: { tools: [] } })
    case 'ToolsTabMcpClientsQuery': return data({ mcpClients: { clients: [], generatedAt: iso, readFailures: [] } })
    case 'SkillsTabQuery': return data(skillCatalog(0))
    case 'ToolQualityQuery':
      return data({ toolQuality: {
        byKeeper: [], byRuntime: [], byTool: [], deferred: 0, failure: 0, failureCategories: [],
        generatedAt: iso, malformed: 0, sampling: 'WINDOW_HOURS', success: 0, successRate: 0, total: 0, unsettled: 0,
      } })
    case 'SandboxesRelayFleetQuery':
      return Response.json(sandboxesFleetFromLegacy({ probe_state: { kind: 'fresh', measured_at_unix: Date.now() / 1000 } }))
    case 'HostStorageCardRuntimeObservablesQuery': return data({ runtimeObservables: { stores: [] } })
    case 'LogsReadQuery': return data(logsReadData([{ module: 'example', message: '일정 읽기', ts: iso }]))
    case 'ReposReadsRepositoriesQuery': return data({ repositories: [] })
    case 'ReposReadsRepositoryPullsQuery':
      return data({ repositoryPulls: {
        reader: { __typename: 'PullsReaderReady', ready: true },
        keepers: { __typename: 'PullsKeepersListed', listed: true },
        repositoriesError: null, repositories: [],
      } })
    case 'PromptsTabCatalogQuery': return data({ prompts: { heldBack: [], prompts: [] } })
    case 'PresetsPanelListingQuery': return data({ presets: { presets: [], unreadable: [] } })
    case 'SharedStorageQuery': return data({ sharedStorage: [], sharedStoragePresets: [], sharedStorageAddons: [] })
    case 'StorageGrantsCandidatesQuery': return data({ sharedStorageCandidates: [] })
    case 'GateConnectorsReadQuery': return data({ gateConnectors: [] })
    case 'IntegrationsReadQuery': return data({ personIntegrations: [] })
    case 'ProviderAccountsReadQuery': return data({ providerAccounts: { accounts: [], runtimes: [] } })
    default: return null
  }
}

export function routeResponse(url, init, instance) {
  if (init.method === 'POST' && url.pathname === '/api/v1/lane-addons/operator' && init.body) {
    return readJournal(JSON.parse(init.body))
  }
  if (init.method === 'POST' && url.pathname === '/api/v1/lane-addons/subscriptions' &&
      init.body && JSON.parse(init.body).operation === 'inspect') {
    return Response.json({ source_path: '/preview/lane-subscriptions.toml', source_revision: null, subscriptions: [], reader_states: [] })
  }
  if (init.method !== 'GET') return null
  const now = Date.now()
  const hourMs = 60 * 60 * 1000
  const person = { user_id: 'example', identity: { provider: 'local_operator' }, role: 'admin' }
  const session = {
    session_id: 'example-browser', current: true, status: 'open', client: 'Chromium',
    issued_at_ms: now - hourMs, last_used_at_ms: now, expires_at_ms: now + hourMs,
  }
  switch (url.pathname) {
    case '/api/v1/infra/sandboxes/workspace-pool':
      return Response.json({
        schema_version: 1, instance_id: instance, generated_at_unix: now / 1000,
        data: {
          selection: 'empty', endpoint: null, revision: 'initial', source: 'example/clean',
          worker_memory: { mib: 3072, linux_mib: 1024, declared: false }, internet: false,
          operation: null, worker: { state: 'empty', local_shim: true },
          refreshing: false, observed_at: now / 1000,
        },
      })
    case '/api/v1/dashboard/workspace-memory-curator':
      return Response.json({ owner: null })
    case '/api/v1/keepers/dawn/gift-windows':
      return Response.json({ keeper: 'dawn', gifts: [] })
    case '/api/v1/keepers/dawn/items':
      return Response.json({
        keeper: 'dawn', status: 'ready', owned_items: ['crown'], balance_milli: '1000',
        equipment: { face: 'bare_face', neck: 'bare_neck', head: 'crown', hand: 'empty_hand', base: 'no_dish', back: 'bare_back' },
        catalog: [{ slot: 'head', id: 'crown', price_status: 'priced', price_milli: '2450' }],
      })
    case '/api/v1/keepers/dawn/shop-receipts':
      return Response.json({
        keeper: 'dawn', next_before_seq: null,
        receipts: [{ seq: 7, item: 'crown', amount_milli: '2450', at: '2026-12-20T21:00:00Z' }],
      })
    case '/api/v1/lane-addons/declaration': {
      const path = url.searchParams.get('source_path')
      const row = installations().configuration.declarations.find(d => d.source_path === path)
      if (!row) return null
      return Response.json({
        file_name: row.id + '.toml', source_path: row.source_path, installation_id: row.id,
        source_text: 'id = "' + row.id + '"\npackage = "' + (row.package.service === 'browser' ? 'browser-ego' : 'lab') + '"\n',
        source_revision: row.source_revision, desired_revision: row.desired_revision,
        validation: { valid: true, messages: [] }, enabled: row.enabled,
        run_id: row.run_id, binding: row.binding, webhook_ports: [],
      })
    }
    case '/api/v1/lane-addons/impact': {
      const id = url.searchParams.get('installation_id')
      const row = installations().configuration.declarations.find(d => d.id === id)
      if (!row) return null
      return Response.json({
        installation_id: row.id, source_revision: row.source_revision, desired_revision: row.desired_revision,
        complete: true, items: workshopConnections(id) ?? row.package.exported_tools.map(name => ({
          kind: 'tool', effect: 'provided', name, detail: '작업 공간에 열린 탭을 확인합니다.',
        })),
      })
    }
    case '/api/v1/lane-addons/webhooks': return Response.json({ complete: true, declarations: [] })
    case '/api/v1/external-activity/latest':
      return Response.json({ schema: 'masc.external_activity.latest.v1', entries: [], next: null })
    case scheduleFailuresPath:
      return Response.json({ schema: 'masc.dashboard.schedule_failures.v1', status: 'ok', schedule_store_known: true, requests: [] })
    case '/api/v1/auth/sessions':
      return Response.json({ recorded_since_ms: now - hourMs, sessions: [session] })
    case '/api/v1/auth/members':
      return Response.json({ recorded_since_ms: now - hourMs, members: [{
        ...person, held: [], status: 'active', joined_at_ms: now - hourMs,
        joined_through: { kind: 'invitation', invite_id: 'example-invite' }, let_in_by: null, last_used_at_ms: now,
      }] })
    case '/api/v1/auth/pats':
      return Response.json({ recorded_since_ms: now - hourMs, pats: [{
        pat_id: 'example-pat', name: 'preview', scope: { runtimes: 'all', channels: ['direct'], allowed_effects: ['read_state'] },
        issued_at_ms: now - hourMs, expires_at_ms: null, status: 'open', last_used_at_ms: null, client: null,
      }] })
    case '/api/v1/auth/credentials':
      return Response.json({
        recorded_since_ms: now - hourMs, people: [person], sessions: [{ ...session, user_id: person.user_id }],
        pats: [], service_credentials: [], player_credentials: [], slack_guests: [],
      })
    case '/api/v1/auth/invites':
      return Response.json({ invites: [{
        invite_id: 'example-invite', role: 'member', permission_set: null, issuer: { kind: 'local_operator' }, expires_at_ms: now + hourMs, status: 'open',
      }] })
    case '/api/v1/auth/allowlist':
      return Response.json({ registrations: [{
        registration_id: 'example-registration', identity: { provider: 'github', user_id: 42 }, permission_set: null,
        registrar: person.user_id, status: 'open',
      }] })
    case '/api/v1/auth/slack-links': return Response.json({ slack_links: [], connect: true })
    case '/api/v1/auth/changes':
      return Response.json({ head: { seq: 0, hash: 'example' }, changes: [], more: false, older: false })
    case '/api/v1/auth/permission-sets':
      return Response.json({ permission_sets: [], member_permissions: [], effects: [] })
    case '/api/v1/gate/connector/status': return Response.json({ recent_audit: [] })
    default: return null
  }
}

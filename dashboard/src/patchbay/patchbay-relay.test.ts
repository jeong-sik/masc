import { parse as parseToml } from 'smol-toml'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { ok } from '../lib/result'
import { resetAuthStateForTests } from '../core/auth'
import { resourceCache } from '../core/resource-cache'
import { renderPatchToml, wakeOptionsFor, type PatchbayGroupCheck } from './patchbay-model'
import type { PatchResponse } from './patchbay-model.test-fixture'
import { defaultPatchbayTransport } from './patchbay-relay'
import { resetRelayEnvironmentForTest } from '../core/relay-environment'

describe('defaultPatchbayTransport (Relay artifacts + schema.graphql contract)', () => {
  beforeEach(() => {
    resetRelayEnvironmentForTest()
    resetAuthStateForTests()
    resourceCache.clearAll()
  })

  afterEach(() => {
    vi.restoreAllMocks()
  })

  it('maps Query.patchbay via GET /graphql normalizing canonical outPorts/inPorts and preserving multi-patch cable/utility ids', async () => {
    const calls: Array<{ url: string; method: string }> = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      calls.push({ url, method: (init?.method ?? 'GET').toUpperCase() })
      return new Response(
        JSON.stringify({
          data: {
            patchbay: {
              groups: [
                {
                  id: 'builders',
                  name: 'builders',
                  description: '',
                  instructions: '',
                  goals: ['g-1'],
                  requiredIdentities: [],
                  members: [{ name: 'b-1', status: 'IDLE' }],
                  outJacks: [],
                  checks: [
                    {
                      name: 'page',
                      runner: null,
                      harnessSha256: 'a'.repeat(64),
                      timeoutSec: 600,
                      argv: ['sh', 'harness/check.sh'],
                      steps: ['render'],
                    },
                  ],
                  checkRuns: {
                    __typename: 'PatchbayCheckRunsListing',
                    unreadableRows: 1,
                    endVerified: false,
                    runs: [
                      {
                        id: 'run-live',
                        check: 'page',
                        keeper: 'b-1',
                        task: 'task-7',
                        runner: 'web-checker',
                        artifacts: ['index.html'],
                        startedAt: 1700000200,
                        timeoutSec: 600,
                        status: { __typename: 'PatchbayCheckRunRunning', stopRequestedBy: 'OPERATOR' },
                      },
                      {
                        id: 'run-ended',
                        check: 'page',
                        keeper: 'b-1',
                        task: 'task-7',
                        runner: 'web-checker',
                        artifacts: ['index.html'],
                        startedAt: 1700000100,
                        timeoutSec: 600,
                        status: {
                          __typename: 'PatchbayCheckRunEnded',
                          endedAt: 1700000150,
                          ending: 'FAILED',
                          failedSteps: ['render'],
                          progress: 'SHRUNK',
                          sentence: 'The check page failed at render.',
                        },
                      },
                      // The reader may not read the Keeper that started this one.
                      {
                        id: 'run-withheld',
                        check: 'page',
                        keeper: 'b-2',
                        task: 'task-8',
                        runner: 'web-checker',
                        artifacts: null,
                        startedAt: 1700000050,
                        timeoutSec: 600,
                        status: {
                          __typename: 'PatchbayCheckRunEnded',
                          endedAt: 1700000080,
                          ending: 'PASSED',
                          failedSteps: [],
                          progress: null,
                          sentence: null,
                        },
                      },
                    ],
                  },
                },
              ],
              refusedGroups: [],
              unresolvedKeepers: [
                { keeperName: 'stray', rawGroup: 'ghost', status: 'MISSING_GROUP', detail: null },
              ],
              patches: [
                {
                  id: 'patch-a',
                  name: 'Patch A',
                  description: '',
                  enabled: true,
                  authority: { __typename: 'PatchbaySharedPatch', editable: true, deletable: true },
                  archetype: 'PIPELINE',
                  selfRunningLoop: null,
                  cover: 'it-studio',
                  mounted: ['keeper:b-1'],
                  bays: [{ bayId: 'intake', title: 'Intake', modules: ['keeper:b-1'] }],
                  layout: {
                    bays: [
                      {
                        index: 0,
                        bayId: 'intake',
                        title: 'Intake',
                        pinned: true,
                        modules: [{ address: 'keeper:b-1', kind: 'KEEPER', slotIndex: 0 }],
                      },
                    ],
                    cables: [
                      {
                        cableId: 'shared-c',
                        geometry: 'FORWARD',
                        fromBay: 0,
                        fromSlot: 0,
                        toBay: 1,
                        toSlot: 0,
                      },
                    ],
                  },
                  toml: '[patch]\nname = "Patch A"\n',
                  utilities: [
                    {
                      id: 'shared-u',
                      kind: 'SWITCH',
                      panelPreset: null, minAnswered: null, modelSeat: null,
                      gate: null,
                      branches: [{ branch: 'ok', whenFilter: 'verdict:approved' }],
                    },
                  ],
                  revision: 'relay-document',
                  outsideText: [{ keeper: 'b-1', writers: ['guest', 'web'], ask: ['runs_code'] }],
                  judges: [{ id: 'post-check', order: 'careful', instructions: 'Stop a wrong post.' }, { id: 'usual', order: null, instructions: 'Ask me.' }],
                  walks: [
                    {
                      id: 'imp-guest',
                      keeper: 'imp',
                      tools: ['masc_web_search'],
                      memory: 'digest',
                      review: 'imp-guest-check',
                      sites: ['docs.example.com', 'news.example.com'],
                      runtime: 'quick',
                      instructions: 'Answer briefly',
                    },
                    {
                      id: 'imp-guest-check',
                      keeper: 'imp',
                      tools: [],
                      memory: 'none',
                      review: null,
                      sites: [],
                      runtime: null,
                      instructions: '',
                    },
                  ],
                  cables: [
                    {
                      id: 'shared-c',
                      fromJack: 'tool:masc_transition.out.succeeded',
                      toJack: 'addon:run1/wkbl.in.refresh',
                      wake: 'NOW',
                      fromJackProduced: true, review: null, judge: null, members: null,
                      whenFilter: 'any',
                      excludeActor: false,
                      gate: null,
                      lastSubjectKey: 'task-42',
                      lastFiredAt: 1700000123.5,
                      passage: { waiting: null, undelivered: [], recentDeliveries: [] },
                    },
                  ],
                },
                {
                  id: 'patch-b',
                  name: 'Patch B',
                  description: '',
                  enabled: true,
                  authority: { __typename: 'PatchbayOperatorPatch', editable: true, deletable: true },
                  archetype: null,
                  selfRunningLoop: null,
                  cover: null,
                  mounted: [],
                  bays: [],
                  layout: null,
                  toml: '[patch]\nname = "Patch B"\n',
                  utilities: [
                    {
                      id: 'shared-u',
                      kind: 'GATE',
                      panelPreset: null, minAnswered: null, modelSeat: null,
                      gate: 'approval_clear',
                      branches: [],
                    },
                  ],
                  revision: 'relay-document',
                  outsideText: [],
                  judges: [],
                  walks: [],
                  cables: [
                    {
                      id: 'shared-c',
                      fromJack: 'domain:tasks.out.task_submitted',
                      toJack: 'group:builders.in.dispatch_one',
                      wake: 'AT_TICK',
                      fromJackProduced: true, review: null, judge: null, members: ['b-1', 'former'],
                      whenFilter: 'has_ref:task',
                      excludeActor: true,
                      gate: null,
                      lastSubjectKey: null,
                      lastFiredAt: null,
                      passage: { waiting: { rowCount: 0, oldestAt: null, turns: [] }, undelivered: [], recentDeliveries: [] },
                    },
                  ],
                },
              ] satisfies PatchResponse[],
              refusedPatches: [{ idOrFile: 'bad.toml', reason: 'invalid_toml', detail: 'line 1' }],
              shutGuestPaths: [{ keeperName: 'b-1', reason: 'TURNED_OFF', patchId: 'b-1-guests' }],
              templates: [
                {
                  templateId: 'make-and-review',
                  patch: {
                    id: 'make-and-review',
                    revision: 'relay-template',
                    name: '만들고 검수하기',
                    description: 'coordinator 는 조정자 Keeper 자리예요.',
                    enabled: false,
                    authority: { __typename: 'PatchbaySharedPatch', editable: true, deletable: true },
                    archetype: 'PIPELINE',
                    selfRunningLoop: null,
                    cover: null,
                    mounted: [],
                    bays: [],
                    layout: null,
                    toml: '[patch]\nname = "만들고 검수하기"\n',
                    utilities: [],
                    outsideText: [],
                    judges: [],
                    walks: [],
                    cables: [
                      {
                        id: 'approved-to-coordinator',
                        fromJack: 'group:workers.out.verdict_approved',
                        toJack: 'keeper:coordinator.in.inbox',
                        wake: 'NOW',
                        fromJackProduced: true, review: null, judge: null, members: null,
                        whenFilter: 'any',
                        excludeActor: false,
                        gate: null,
                        lastSubjectKey: null,
                        lastFiredAt: null,
                        passage: null,
                      },
                    ],
                  } satisfies PatchResponse,
                  groups: [],
                  card: {
                    order: 3,
                    category: 'TOOLS_ADDONS',
                    shortLabel: '만들고 검수하기',
                    summary: '일꾼이 만든 것을 조정자가 검수합니다.',
                    outputBinding: 'CHOSEN_INSTALLATION',
                  },
                },
              ],
              refusedTemplates: [{ idOrFile: 'broken.toml', reason: 'invalid_toml', detail: '' }],
              availableTools: [
                {
                  toolName: 'masc_transition',
                  category: 'task',
                  outPorts: [
                    'tool:masc_transition.out.all',
                    'tool:masc_transition.out.called',
                    'tool:masc_transition.out.succeeded',
                    'tool:masc_transition.out.failed',
                  ],
                },
              ],
              availableAddons: [
                {
                  runId: 'run1',
                  installationId: 'wkbl',
                  enabled: true,
                  title: 'WKBL',
                  outputs: ['summary'],
                  actions: ['publish_card'],
                  inPorts: ['addon:run1/wkbl.in.refresh', 'addon:run1/wkbl.in.act:publish_card'],
                  outPorts: ['addon:run1/wkbl.out.summary', 'addon:run1/wkbl.out.action_completed:publish_card'],
                  outJacks: [
                    { jack: 'addon:run1/wkbl.out.summary', produced: true },
                    { jack: 'addon:run1/wkbl.out.action_completed:publish_card', produced: false },
                  ],
                },
              ],
              outJacks: [
                { jack: 'domain:tasks.out.task_submitted', produced: true, exampleInput: 'TASK', signalCases: [{
                  canNameActor: true, filters: ['GOAL_ID'], references: ['TASK', 'GOAL', 'VERIFICATION'],
                }] },
                { jack: 'group:reviewers.out.turn_closed', produced: false, exampleInput: 'MEMBER', signalCases: [{
                  canNameActor: true, filters: [], references: [],
                }] },
              ],
              localSignals: [
                { output: 'PANEL_SETTLED', signalCases: [{ canNameActor: false, filters: [], references: ['PANEL_RUN'] }] },
                { output: 'WALK_BLOCKED', signalCases: [{ canNameActor: false, filters: [], references: [] }] },
              ],
              goalThroughput: {
                linkedGoalIds: ['g-1'],
              },
              passageRecord: { readError: null, unreadQueues: [], oldestAt: null, unreadableLineCount: 0 },
              configuredKeeperNames: ['b-1', 'b-2', 'stray'],
              outsideTextWriters: ['guest', 'web'],
              outsideTextEffects: ['runs_code'],
              outsideTextReadable: true,
              outsideTextProblems: ['b-1의 내장 도구를 확인해 주세요.'],
              walkToolNames: ['masc_web_search', 'look'],
              walkSiteToolNames: ['look'],
              walkMemoryNames: ['none', 'digest'],
              walkHostKeeperNames: ['b-1'],
              aiCoverAvailable: true,
            },
          },
        }),
        { status: 200, headers: { 'content-type': 'application/json' } },
      )
    })

    const res = await defaultPatchbayTransport.loadSnapshot(new AbortController().signal)
    expect(res.ok).toBe(true)
    if (!res.ok) return
    expect(calls[0]?.method).toBe('GET')
    expect(calls[0]?.url).toContain('operationName=PatchbayRelayQuery')
    // The editor draws neither yet; it must still read them to write them back on save.
    expect(res.value.patches.map((p) => [p.mounted, p.bays])).toEqual([
      [['keeper:b-1'], [{ bayId: 'intake', title: 'Intake', modules: ['keeper:b-1'] }]],
      [[], []],
    ])
    // The editor does not edit walks either; it reads them to write them back.
    expect(res.value.outsideTextPolicy).toEqual({
      writers: ['guest', 'web'], effects: ['runs_code'], readable: true,
      problems: ['b-1의 내장 도구를 확인해 주세요.'],
    })
    const [protectedPatch] = res.value.patches
    expect(protectedPatch!.revision).toBe('relay-document')
    expect(res.value.patches.map((patch) => patch.cables[0]?.turns)).toEqual([null, []])
    expect(protectedPatch!.outsideText).toEqual([{ keeper: 'b-1', writers: ['guest', 'web'], ask: ['runs_code'] }])
    expect(protectedPatch!.judges).toEqual([
      { id: 'post-check', order: 'careful', instructions: 'Stop a wrong post.' },
      { id: 'usual', order: null, instructions: 'Ask me.' },
    ])
    expect(renderPatchToml({ ...protectedPatch!, name: 'Renamed' }))
      .toContain('[[outside_text]]\nkeeper = "b-1"\nwriters = ["guest", "web"]\nask = ["runs_code"]')
    expect(res.value.patches.map((p) => p.walks)).toEqual([
      [
        {
          id: 'imp-guest',
          keeper: 'imp',
          tools: ['masc_web_search'],
          memory: 'digest',
          review: 'imp-guest-check',
          sites: ['docs.example.com', 'news.example.com'],
          runtime: 'quick',
          instructions: 'Answer briefly',
        },
        { id: 'imp-guest-check', keeper: 'imp', tools: [], memory: 'none', review: null, sites: [], runtime: null, instructions: '' },
      ],
      [],
    ])
    expect(res.value.patches[0]?.layout).toEqual({
      bays: [
        {
          index: 0,
          bayId: 'intake',
          title: 'Intake',
          pinned: true,
          modules: [{ address: 'keeper:b-1', kind: 'KEEPER', slotIndex: 0 }],
        },
      ],
      cables: [
        {
          cableId: 'shared-c',
          geometry: 'FORWARD',
          fromBay: 0,
          fromSlot: 0,
          toBay: 1,
          toSlot: 0,
        },
      ],
    })
    expect(res.value.patches[1]?.layout).toBeUndefined()
    expect(res.value.availableTools[0]?.outPorts).toEqual(['all', 'called', 'succeeded', 'failed'])
    expect(res.value.availableAddons[0]?.inPorts).toEqual(['refresh', 'act:publish_card'])
    expect(res.value.availableAddons[0]?.outJacks).toEqual([
      { jack: 'addon:run1/wkbl.out.summary', produced: true },
      { jack: 'addon:run1/wkbl.out.action_completed:publish_card', produced: false },
    ])
    expect(res.value.outJacks).toEqual([
      { jack: 'domain:tasks.out.task_submitted', produced: true, exampleInput: 'task', signalCases: [{
        canNameActor: true, filters: ['goal', 'has_ref_task', 'has_ref_goal', 'has_ref_verification'],
      }] },
      { jack: 'group:reviewers.out.turn_closed', produced: false, exampleInput: 'member', signalCases: [{ canNameActor: true, filters: [] }] },
    ])
    expect(res.value.localSignals?.get('PANEL_SETTLED')).toEqual([{ canNameActor: false, filters: ['has_ref_panel_run'] }])
    expect(res.value.localSignals?.get('WALK_BLOCKED')).toEqual([{ canNameActor: false, filters: [] }])
    expect(res.value.unresolvedKeepers[0]?.groupRef).toBe('ghost')
    expect(res.value.groups[0]?.checks).toEqual([{
      name: 'page',
      runner: null,
      harnessSha256: 'a'.repeat(64),
      timeoutSec: 600,
      argv: ['sh', 'harness/check.sh'],
      steps: ['render'],
    }])
    const checkRuns = res.value.groups[0]?.checkRuns
    expect(checkRuns?.kind === 'listing'
      ? [checkRuns.unreadableRows, checkRuns.endVerified, checkRuns.runs.map((r) => [r.id, r.status])]
      : checkRuns)
      .toEqual([1, false, [
        ['run-live', { kind: 'running', stopRequestedBy: 'OPERATOR' }],
        ['run-ended', {
          kind: 'ended',
          endedAt: 1700000150,
          ending: 'FAILED',
          failedSteps: ['render'],
          progress: 'SHRUNK',
          sentence: 'The check page failed at render.',
        }],
        ['run-withheld', {
          kind: 'ended',
          endedAt: 1700000080,
          ending: 'PASSED',
          failedSteps: [],
          progress: null,
          sentence: null,
        }],
      ]])
    expect(res.value.patches[0]?.utilities[0]?.branches).toEqual(['ok=verdict:approved'])
    expect(res.value.patches[0]?.archetype).toBe('pipeline')
    expect(res.value.patches[0]?.cover).toBe('it-studio')
    expect(res.value.patches[1]?.archetype).toBeNull()
    expect(res.value.patches[1]?.cover).toBeNull()
    expect(res.value.patches[0]?.cables[0]?.fromJack).toBe('tool:masc_transition.out.succeeded')
    expect(res.value.patches[0]?.cables[0]?.lastSubjectKey).toBe('task-42')
    expect(res.value.patches[0]?.cables[0]?.lastFiredAt).toBe(1700000123.5)
    expect(res.value.configuredKeeperNames).toEqual(['b-1', 'b-2', 'stray'])
    expect(res.value.templates?.map((t) => [t.templateId, t.patch.name, t.patch.enabled, t.patch.archetype])).toEqual([
      ['make-and-review', '만들고 검수하기', false, 'pipeline'],
    ])
    expect(res.value.templates?.[0]?.patch.cables.map((c) => [c.fromJack, c.toJack])).toEqual([
      ['group:workers.out.verdict_approved', 'keeper:coordinator.in.inbox'],
    ])
    expect(res.value.templates?.[0]?.card).toEqual({
      order: 3,
      category: 'tools_addons',
      shortLabel: '만들고 검수하기',
      summary: '일꾼이 만든 것을 조정자가 검수합니다.',
      outputBinding: 'chosen_installation',
    })
    expect(res.value.shutGuestPaths).toEqual([{ keeperName: 'b-1', reason: 'TURNED_OFF', patchId: 'b-1-guests' }])
    expect(res.value.refusedTemplates).toEqual([{ idOrFile: 'broken.toml', reason: 'invalid_toml', detail: null }])
    expect(res.value.aiCoverAvailable).toBe(true)
    expect(res.value.walkVocabulary).toEqual({ tools: ['masc_web_search', 'look'], siteTools: ['look'], memories: ['none', 'digest'], hostKeepers: ['b-1'] })
    expect(res.value.patches[1]?.cables[0]?.fromJack).toBe('domain:tasks.out.task_submitted')
    expect(res.value.patches.map((patch) => patch.cables[0]?.members)).toEqual([null, ['b-1', 'former']])
  })

  it('sends Mutation.savePatch via POST /graphql and decodes closed-sum authority union', async () => {
    const methods: string[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (_input, init) => {
      methods.push((init?.method ?? 'GET').toUpperCase())
      return new Response(
        JSON.stringify({
          data: {
            savePatch: {
              __typename: 'PatchAuthorityDenied',
              reason: 'operator_authority_required',
            },
          },
        }),
        { status: 200, headers: { 'content-type': 'application/json' } },
      )
    })

    const res = await defaultPatchbayTransport.savePatch('locked', '[patch]\nname="x"\n', false)
    expect(res.ok).toBe(true)
    if (!res.ok) return
    expect(methods).toEqual(['POST'])
    expect(res.value).toEqual({ kind: 'authority_denied', reason: 'operator_authority_required' })
  })

  it('distinguishes a stale save or delete from an invalid document', async () => {
    const reply = (field: 'savePatch' | 'deletePatch') => Response.json({
      data: { [field]: { __typename: 'PatchRevisionConflict', id: 'wire' } },
    })
    vi.spyOn(globalThis, 'fetch').mockResolvedValueOnce(reply('savePatch')).mockResolvedValueOnce(reply('deletePatch'))
    const patchbay = defaultPatchbayTransport
    const conflict = { ok: true, value: { kind: 'revision_conflict', id: 'wire' } }
    expect(await patchbay.savePatch('wire', 'edited', false, 'old')).toEqual(conflict)
    expect(await patchbay.deletePatch('wire', 'old')).toEqual(conflict)
  })

  it('decodes PatchStorageFailure from savePatch and deletePatch as storage_failure', async () => {
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (_input, init) => {
      const body = typeof init?.body === 'string' ? init.body : ''
      const field = body.includes('deletePatch') ? 'deletePatch' : 'savePatch'
      return new Response(
        JSON.stringify({
          data: {
            [field]: {
              __typename: 'PatchStorageFailure',
              reason: 'the server could not read the stored patch file',
            },
          },
        }),
        { status: 200, headers: { 'content-type': 'application/json' } },
      )
    })

    const saved = await defaultPatchbayTransport.savePatch('io-probe', '[patch]\nname="x"\n', false)
    expect(saved).toEqual(ok({ kind: 'storage_failure', reason: 'the server could not read the stored patch file' }))
    const deleted = await defaultPatchbayTransport.deletePatch('io-probe', 'reviewed')
    expect(deleted).toEqual(ok({ kind: 'storage_failure', reason: 'the server could not read the stored patch file' }))
  })

  it('decodes the walk laws a refused save names and fails closed on a refusal it cannot read', async () => {
    const answer = (refusals: unknown) => new Response(
      JSON.stringify({ data: { savePatch: { __typename: 'PatchWalkLawFailure', refusals } } }),
      { status: 200, headers: { 'content-type': 'application/json' } },
    )
    const fetchSpy = vi.spyOn(globalThis, 'fetch')
    const save = () => defaultPatchbayTransport.savePatch('imp-guests', '[patch]\nname="x"\n', false)

    fetchSpy.mockImplementationOnce(async () => answer([
      { law: 'REVIEW_MISSING', walk: 'imp-guest', keeper: null },
      { law: 'CONNECTOR_MESSAGE_TWICE', walk: null, keeper: 'imp' },
    ]))
    expect(await save()).toEqual(ok({
      kind: 'walk_refused',
      refusals: [
        { law: 'REVIEW_MISSING', about: { kind: 'walk', walk: 'imp-guest' } },
        { law: 'CONNECTOR_MESSAGE_TWICE', about: { kind: 'keeper_cables', keeper: 'imp' } },
      ],
    }))

    // A law newer than this screen, and a refusal that names neither or both, are not shown as a guess.
    for (const refusal of [
      { law: 'NEWER_LAW', walk: 'imp-guest', keeper: null },
      { law: 'REVIEW_MISSING', walk: null, keeper: null },
      { law: 'REVIEW_MISSING', walk: 'imp-guest', keeper: 'imp' },
    ]) {
      fetchSpy.mockImplementationOnce(async () => answer([refusal]))
      const res = await save()
      expect(res.ok).toBe(false)
    }
  })

  it('sends createOnly with Mutation.savePatch and decodes an id that is already used', async () => {
    const sentVariables: unknown[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (_input, init) => {
      const body: unknown = JSON.parse(typeof init?.body === 'string' ? init.body : '{}')
      if (typeof body === 'object' && body !== null && 'variables' in body) sentVariables.push(body.variables)
      return new Response(
        JSON.stringify({ data: { savePatch: { __typename: 'PatchAlreadyExists', id: 'patch-1' } } }),
        { status: 200, headers: { 'content-type': 'application/json' } },
      )
    })

    const res = await defaultPatchbayTransport.savePatch('patch-1', '[patch]\nname="x"\n', true)
    expect(res.ok).toBe(true)
    if (!res.ok) return
    expect(sentVariables).toEqual([{ id: 'patch-1', toml: '[patch]\nname="x"\n', createOnly: true, expectedRevision: null }])
    expect(res.value).toEqual({ kind: 'already_exists', id: 'patch-1' })
    await defaultPatchbayTransport.savePatch('patch-1', 'edited', false, 'opened-version')
    expect(sentVariables[1]).toEqual({ id: 'patch-1', toml: 'edited', createOnly: false, expectedRevision: 'opened-version' })
  })

  it('sends Mutation.cancelCheckRun with the run id and fails closed on an answer it does not know', async () => {
    const answers = ['STOP_REQUESTED', 'ALREADY_ENDED', 'UNKNOWN_RUN', 'PAUSED']
    const sentVariables: unknown[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (_input, init) => {
      const body: unknown = JSON.parse(typeof init?.body === 'string' ? init.body : '{}')
      if (typeof body === 'object' && body !== null && 'variables' in body) sentVariables.push(body.variables)
      return new Response(
        JSON.stringify({ data: { cancelCheckRun: answers[sentVariables.length - 1] } }),
        { status: 200, headers: { 'content-type': 'application/json' } },
      )
    })

    const read = async () => {
      const res = await defaultPatchbayTransport.cancelCheckRun!('run-1')
      return res.ok ? res.value : res.error.kind
    }
    expect([await read(), await read(), await read(), await read()])
      .toEqual(['stop_requested', 'already_ended', 'unknown_run', 'decode'])
    expect(sentVariables).toEqual(answers.map(() => ({ runId: 'run-1' })))
  })

  it('sends Mutation.saveKeeperGroup checks only when the input names them, so a save without them keeps the file\'s', async () => {
    const sentChecks: unknown[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (_input, init) => {
      const body: unknown = JSON.parse(typeof init?.body === 'string' ? init.body : '{}')
      if (typeof body === 'object' && body !== null && 'variables' in body) {
        const variables: unknown = body.variables
        if (typeof variables === 'object' && variables !== null && 'checks' in variables) sentChecks.push(variables.checks)
      }
      return new Response(
        JSON.stringify({ data: { saveKeeperGroup: { __typename: 'KeeperGroupValidationFailure', reason: 'held' } } }),
        { status: 200, headers: { 'content-type': 'application/json' } },
      )
    })
    const input = { id: 'design', createOnly: true, name: 'Design', description: '', instructions: '', goals: [] }
    const shipped: PatchbayGroupCheck = {
      name: 'page',
      runner: null,
      harnessSha256: null,
      timeoutSec: 600,
      argv: ['sh', 'check.sh'],
      steps: ['render'],
    }
    await defaultPatchbayTransport.saveGroup(input)
    await defaultPatchbayTransport.saveGroup({ ...input, checks: [shipped] })
    await defaultPatchbayTransport.saveGroup({ ...input, checks: [] })
    // The server reads null as "keep the file's checks" and [] as "clear them".
    expect(sentChecks).toEqual([null, [shipped], []])
  })

  it('sends Mutation.setKeeperGroup via POST /graphql and decodes SetKeeperGroupResult closed union', async () => {
    vi.spyOn(globalThis, 'fetch').mockImplementationOnce(async () =>
      new Response(
        JSON.stringify({
          data: {
            setKeeperGroup: {
              __typename: 'SetKeeperGroupSuccess',
              keeperName: 'dev-1',
              groupId: 'builders',
            },
          },
        }),
        { status: 200, headers: { 'content-type': 'application/json' } },
      ),
    ).mockImplementationOnce(async () =>
      new Response(
        JSON.stringify({
          data: {
            setKeeperGroup: {
              __typename: 'KeeperProfileNotFound',
              keeperName: 'ghost',
            },
          },
        }),
        { status: 200, headers: { 'content-type': 'application/json' } },
      ),
    )

    const okRes = await defaultPatchbayTransport.setKeeperGroup!('dev-1', 'builders')
    expect(okRes.ok).toBe(true)
    if (okRes.ok) {
      expect(okRes.value).toEqual({ kind: 'updated', keeperName: 'dev-1', groupId: 'builders' })
    }
    const missRes = await defaultPatchbayTransport.setKeeperGroup!('ghost', 'builders')
    expect(missRes.ok).toBe(true)
    if (missRes.ok) {
      expect(missRes.value.kind).toBe('keeper_not_found')
    }
  })

  it('round trips model seats through a draft read and refuses a reply that would lose their instructions', async () => {
    const modelSeat = { order: 'research', instructions: 'Cite the source.\nExplain "why".', webTools: true,
      maxOutputTokens: 1024, timeoutS: 4.5 }
    const member = { id: 'fact-check', kind: 'MODEL', gate: null, branches: [], panelPreset: 'team', minAnswered: null } as const
    const compare = { ...member, id: 'combine', kind: 'COMPARE', modelSeat: { ...modelSeat, order: null } } as const
    const reply = (seat: typeof modelSeat | null, minAnswered: number | null = 1) => new Response(JSON.stringify({ data: { patchbayDraft: {
      __typename: 'PatchbayDraftView',
      patch: {
        id: 'local', name: 'Local', description: '', enabled: false,
        authority: { __typename: 'PatchbayOperatorPatch', editable: true, deletable: true },
        archetype: null, cover: null, mounted: [], bays: [], layout: null, toml: '', revision: 'observed', selfRunningLoop: null,
        utilities: [{ ...member, modelSeat: seat }, { ...member, id: 'answers', kind: 'COLLECT', modelSeat: null, minAnswered }, compare],
        outsideText: [], judges: [], walks: [], cables: [],
      } satisfies PatchResponse,
    } } }), { status: 200, headers: { 'content-type': 'application/json' } })
    vi.spyOn(globalThis, 'fetch').mockImplementationOnce(async () => reply(modelSeat)).mockImplementationOnce(async () => reply(null))
      .mockImplementationOnce(async () => reply(modelSeat, null))
    const view = (name: string) => defaultPatchbayTransport.viewDraft!('local', `[patch]\nname = "${name}"\n`, new AbortController().signal)
    const result = await view('Local')
    if (!result.ok || result.value.kind !== 'viewed') throw new Error('Expected a draft with its model seats')
    const { utilities } = parseToml(renderPatchToml(result.value.patch))
    expect(utilities).toContainEqual({ id: 'fact-check', kind: 'model', preset: 'team',
      order: 'research', instructions: modelSeat.instructions, web_tools: true, max_output_tokens: 1024, timeout_s: 4.5 })
    expect(utilities).toContainEqual({ id: 'answers', kind: 'collect', preset: 'team', min_answered: 1 })
    expect(utilities).toContainEqual({ id: 'combine', kind: 'compare', preset: 'team',
      instructions: modelSeat.instructions, web_tools: true, max_output_tokens: 1024, timeout_s: 4.5 })
    expect((await view('Incomplete')).ok).toBe(false)
    expect((await view('Missing minimum')).ok).toBe(false)
  })

  it('keeps each delivery mode on a direct add-on cable when a draft is written back, and refuses unknown wire values', async () => {
    const route = { fromJack: 'addon:show/live.out.return', toJack: 'keeper:host.in.inbox' }
    const offered = wakeOptionsFor(route).map(option => option.mode)
    const patch = {
      id: 'show', name: 'Show', description: '', enabled: false,
      authority: { __typename: 'PatchbaySharedPatch', editable: true, deletable: true },
      archetype: null, cover: null, mounted: [], bays: [], layout: null, toml: '', revision: 'observed',
      utilities: [], outsideText: [], judges: [], walks: [], selfRunningLoop: null,
      cables: offered.map((wake, i) => ({
        id: `delivery-${i}`, ...route, wake, fromJackProduced: true, whenFilter: 'any',
        excludeActor: false, gate: null, review: null, judge: null, members: null, passage: null, lastFiredAt: null, lastSubjectKey: null,
      })),
    } satisfies PatchResponse
    const reply = (invalid?: string) => new Response(JSON.stringify({ data: { patchbayDraft: {
      __typename: 'PatchbayDraftView',
      patch: invalid === undefined ? patch : { ...patch, cables: [{ ...patch.cables[0], wake: invalid }] },
    } } }), { status: 200, headers: { 'content-type': 'application/json' } })
    vi.spyOn(globalThis, 'fetch')
      .mockImplementationOnce(async () => reply())
      .mockImplementationOnce(async () => reply('UNDISCLOSED'))
      .mockImplementationOnce(async () => reply('now'))
    const view = (name: string) => defaultPatchbayTransport.viewDraft!('show', `[patch]\nname = "${name}"\n`, new AbortController().signal)
    const result = await view('Show')
    if (!result.ok || result.value.kind !== 'viewed') throw new Error('Expected a checked draft')
    const { cables } = parseToml(renderPatchToml(result.value.patch))
    expect(cables).toEqual(offered.map((mode, i) => expect.objectContaining({ id: `delivery-${i}`, wake: mode.toLowerCase() })))
    for (const label of ['Future mode', 'TOML spelling in a GraphQL response']) {
      const refused = await view(label)
      expect(refused.ok ? 'accepted' : refused.error.kind).toBe('decode')
    }
  })

  it('fetches Query.patchbayDraft and decodes PatchbayDraftView, PatchValidationFailure, and unknown union fail-closed', async () => {
    vi.spyOn(globalThis, 'fetch')
      .mockImplementationOnce(async () =>
        new Response(
          JSON.stringify({
            data: {
              patchbayDraft: {
                __typename: 'PatchbayDraftView',
                patch: {
                  id: 'draft-1',
                  name: 'Draft 1',
                  description: '',
                  enabled: false,
                  authority: { __typename: 'PatchbayOwnedPatch', owner: 'user-2', mine: false,
                    editable: false, deletable: true },
                  archetype: null,
                  selfRunningLoop: null,
                  cover: null,
                  mounted: ['keeper:b-1'],
                  bays: [],
                  layout: {
                    bays: [
                      {
                        index: 0,
                        bayId: 'bay-0',
                        title: 'Stage 1',
                        pinned: false,
                        modules: [{ address: 'keeper:b-1', kind: 'KEEPER', slotIndex: 0 }],
                      },
                    ],
                    cables: [],
                  },
                  toml: '[patch]\nname = "Draft 1"\n',
                  utilities: [],
                  revision: 'relay-document',
                  outsideText: [],
                  judges: [],
                  walks: [],
                  cables: [],
                } satisfies PatchResponse,
              },
            },
          }),
          { status: 200, headers: { 'content-type': 'application/json' } },
        ),
      )
      .mockImplementationOnce(async () =>
        new Response(
          JSON.stringify({
            data: {
              patchbayDraft: {
                __typename: 'PatchValidationFailure',
                reason: 'invalid_toml',
              },
            },
          }),
          { status: 200, headers: { 'content-type': 'application/json' } },
        ),
      )
      .mockImplementationOnce(async () =>
        new Response(
          JSON.stringify({
            data: {
              patchbayDraft: {
                __typename: 'FutureDraftResult',
              },
            },
          }),
          { status: 200, headers: { 'content-type': 'application/json' } },
        ),
      )

    const viewed = await defaultPatchbayTransport.viewDraft!(
      'draft-1',
      '[patch]\nname = "Draft 1"\n',
      new AbortController().signal,
    )
    expect(viewed.ok).toBe(true)
    if (viewed.ok) {
      expect(viewed.value.kind).toBe('viewed')
      if (viewed.value.kind === 'viewed') {
        expect(viewed.value.patch.id).toBe('draft-1')
        expect(viewed.value.patch.access).toEqual({
          editable: false, deletable: true, owner: { id: 'user-2', mine: false },
        })
        expect(viewed.value.patch.layout?.bays[0]?.modules[0]).toEqual({
          address: 'keeper:b-1',
          kind: 'KEEPER',
          slotIndex: 0,
        })
      }
    }

    const invalid = await defaultPatchbayTransport.viewDraft!(
      'draft-1',
      'not toml',
      new AbortController().signal,
    )
    expect(invalid.ok).toBe(true)
    if (invalid.ok) {
      expect(invalid.value).toEqual({ kind: 'validation_failure', reason: 'invalid_toml' })
    }

    const unknown = await defaultPatchbayTransport.viewDraft!(
      'draft-1',
      '[patch]\nname = "Draft 1"\n',
      new AbortController().signal,
    )
    expect(unknown.ok).toBe(false)
  })

  it('fetches Query.patchbayReseat with the seat and the occupant, and decodes its three answers fail-closed', async () => {
    const replies: readonly unknown[] = [
      {
        __typename: 'PatchbayDraftView',
        patch: {
          id: 'draft-1',
          name: 'Draft 1',
          description: '',
          enabled: false,
          authority: { __typename: 'PatchbaySharedPatch', editable: true, deletable: true },
          archetype: null,
          selfRunningLoop: null,
          cover: null,
          mounted: ['keeper:alice'],
          bays: [],
          layout: {
            bays: [{ index: 0, bayId: 'bay-0', title: 'Stage 1', pinned: false, modules: [{ address: 'keeper:alice', kind: 'KEEPER', slotIndex: 0 }] }],
            cables: [],
          },
          toml: '[patch]\nname = "Draft 1"\n',
          utilities: [],
          revision: 'relay-document',
          outsideText: [],
          judges: [],
          walks: [],
          cables: [],
        } satisfies PatchResponse,
      },
      { __typename: 'PatchValidationFailure', reason: 'keeper:alice cannot be put where this patch names group:workers: the gate of cable c1' },
      { __typename: 'FutureDraftResult' },
    ]
    // The variables of each request, whether it went as GET or as POST.
    const sent: unknown[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (typeof init?.body === 'string') {
        const body: unknown = JSON.parse(init.body)
        if (typeof body === 'object' && body !== null && 'variables' in body) sent.push(body.variables)
      } else {
        const raw = new URL(url, 'http://localhost').searchParams.get('variables')
        sent.push(raw === null ? null : JSON.parse(raw))
      }
      return new Response(JSON.stringify({ data: { patchbayReseat: replies[sent.length - 1] } }), {
        status: 200,
        headers: { 'content-type': 'application/json' },
      })
    })
    const draft = { id: 'draft-1', toml: '[patch]\nname = "Draft 1"\n' }

    const seated = await defaultPatchbayTransport.reseat!(draft, 'keeper:coordinator', 'keeper:alice', new AbortController().signal)
    expect(seated.ok && seated.value.kind === 'viewed' ? seated.value.patch.layout?.bays[0]?.modules[0]?.address : null).toBe('keeper:alice')
    // The seat and the occupant go out under their own names: both are strings.
    expect(sent).toEqual([{ patchId: 'draft-1', toml: draft.toml, seat: 'keeper:coordinator', occupant: 'keeper:alice' }])

    const refused = await defaultPatchbayTransport.reseat!(draft, 'group:workers', 'keeper:alice', new AbortController().signal)
    expect(refused.ok ? refused.value : null).toEqual({
      kind: 'validation_failure',
      reason: 'keeper:alice cannot be put where this patch names group:workers: the gate of cable c1',
    })

    const unknown = await defaultPatchbayTransport.reseat!(draft, 'keeper:coordinator', 'keeper:alice', new AbortController().signal)
    expect(unknown.ok).toBe(false)
  })
})

/**
 * The observer-notice harness (RFC a-notice-names-the-read-that-changed §5.3). Each screen mounts the
 * reads it mounts in the app: the Shell's observers on both, the flow tab on Lanes, Pulse on Pulse.
 * The fake server plays a script from the shared fixture on a fake clock, and the test checks, step by
 * step, which of the five reads the screen sent. Mount reads are not counted.
 */
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { cleanup, render } from '@testing-library/react'
import { authSession, resetAuthStateForTests } from './auth'
import { resetObserverStateForTests, startObserverStream, stopObserverStream } from './observer'
import { resetRelayEnvironmentForTest } from './relay-environment'
import { resourceCache } from './resource-cache'
import { resetTimeWindowForTests } from './time-window'
import { installShellObservers, refreshPendingHitl, resetShellStateForTests } from '../shell/shell-state'
import { html } from '../lib/html'
import { ROUTE } from '../routes/paths'
import { resetRouterForTests } from '../routes/router'
import { makeSignedInSession } from '../test-support/auth-session'
import { routed } from '../test-support/routed-screen'
import { EXPECTED, type DisruptionGroup, type ScreenName } from '../test-support/observer-notice-expected'
import {
  FIVE_READS,
  SCRIPTS,
  SCRIPT_NAMES,
  type Disruption,
  type ReadName,
  type ScriptStep,
} from '../test-support/observer-notice-script'
import {
  advance,
  createNoticeServer,
  playScript,
  type ReadCounts,
  type StepResult,
} from '../test-support/observer-notice-server'
import { PulseWorkspace } from '../workspaces/pulse/index'
import { WorkflowsTab } from '../workspaces/lanes/workflows-tab'
import { resetWorkflowsTabReadsForTest } from '../workspaces/lanes/workflows-tab-reads'

const RECONNECT_BASE_DELAY_MS = 10
const MOUNT_SETTLE_MS = 3000

/** The reads each screen mounts (RFC §2.2): the Shell's ②③④ everywhere, ① on Lanes, ③⑤ on Pulse. */
const MOUNTED: Readonly<Record<ScreenName, ReadonlySet<ReadName>>> = {
  lanes: new Set(['patchbay', 'host_disk', 'tool_approvals', 'gate_queue']),
  pulse: new Set(['host_disk', 'tool_approvals', 'gate_queue', 'pulse_keepers']),
}

function resetHarnessState(): void {
  resetAuthStateForTests()
  resetTimeWindowForTests('24h')
  resetObserverStateForTests()
  resetShellStateForTests()
  resetWorkflowsTabReadsForTest()
  resetRelayEnvironmentForTest()
  resourceCache.clearAll()
}

function screenElement(screen: ScreenName) {
  switch (screen) {
    case 'lanes':
      return routed(WorkflowsTab, { subroute: 'workflows', onNavigate: vi.fn(), onInspect: vi.fn() })
    case 'pulse':
      return html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`
  }
}

/** Mounts a screen as the app does: Shell observers, the first HITL read, the screen, then the stream. */
async function mountScreen(screen: ScreenName): Promise<() => void> {
  resetRouterForTests(screen === 'lanes' ? ROUTE.lanes : ROUTE.pulse)
  const stopShell = installShellObservers()
  void refreshPendingHitl()
  const view = render(screenElement(screen))
  void startObserverStream({ reconnectBaseDelayMs: RECONNECT_BASE_DELAY_MS })
  await advance(MOUNT_SETTLE_MS)
  return () => {
    stopObserverStream()
    view.unmount()
    stopShell()
  }
}

function formatCounts(counts: ReadCounts): string {
  return FIVE_READS
    .filter((read) => counts[read].get > 0)
    .map((read) => `${read} ${counts[read].get}/${counts[read].notModified}`)
    .join(', ')
}

function sumCounts(results: readonly StepResult[]): ReadCounts {
  const sum = (read: ReadName, field: 'get' | 'notModified') =>
    results.reduce((total, { counts }) => total + counts[read][field], 0)
  return Object.fromEntries(FIVE_READS.map((read) => [read, {
    get: sum(read, 'get'),
    notModified: sum(read, 'notModified'),
  }])) as ReadCounts
}

/**
 * The results a change step answers for: its own, or for a step inside a replay gap, every result up to
 * and including the step that closes the gap. The resumed connection is the first chance to read.
 */
function stepWindow(results: readonly StepResult[], index: number, step: ScriptStep): readonly StepResult[] {
  if (step.kind !== 'change' || !step.duringGap) return results.slice(index, index + 1)
  const close = results.findIndex((result, at) =>
    at > index && result.step.kind === 'disruption' && result.step.disruption === 'replay_gap_close')
  if (close < 0) throw new Error(`${step.id} is inside a replay gap that never closes`)
  return results.slice(index, close + 1)
}

/** T5: a mounted read the step changes, with no request in the step's window. */
function missedUpdates(screen: ScreenName, results: readonly StepResult[]): readonly string[] {
  return results.flatMap(({ step }, index) => {
    if (step.kind !== 'change') return []
    const window = sumCounts(stepWindow(results, index, step))
    return [...step.reads.keys()]
      .filter((read) => MOUNTED[screen].has(read) && window[read].get === 0)
      .map((read) => `${step.id} ${read}`)
  })
}

/** The index of the script's one step with this disruption, if it has one. */
function disruptionAt(results: readonly StepResult[], disruption: Disruption): number | undefined {
  const found = results.flatMap(({ step }, index) =>
    step.kind === 'disruption' && step.disruption === disruption ? [index] : [])
  if (found.length > 1) throw new Error(`the script has more than one ${disruption}`)
  return found[0]
}

/**
 * T6: the requests of each disruption. The transport loss is its own step. The replay gap runs from the
 * step that opens it through the step that closes it, so a step inside the gap counts too.
 */
function disruptionCounts(results: readonly StepResult[]): Partial<Record<DisruptionGroup, string>> {
  const groups: Partial<Record<DisruptionGroup, string>> = {}
  const loss = disruptionAt(results, 'transport_loss')
  if (loss !== undefined) groups.transport_loss = formatCounts(sumCounts(results.slice(loss, loss + 1)))
  const open = disruptionAt(results, 'replay_gap_open')
  const close = disruptionAt(results, 'replay_gap_close')
  if (open !== undefined || close !== undefined) {
    if (open === undefined || close === undefined || close < open) throw new Error('the replay gap does not open before it closes')
    groups.replay_gap = formatCounts(sumCounts(results.slice(open, close + 1)))
  }
  return groups
}

describe.each(['lanes', 'pulse'] as const)('observer notices on %s', (screen) => {
  let unmount: () => void = () => {}

  beforeEach(() => {
    vi.useFakeTimers()
    resetHarnessState()
    authSession.value = makeSignedInSession({ role: 'admin' })
  })

  afterEach(() => {
    unmount()
    unmount = () => {}
    cleanup()
    resetHarnessState()
    vi.unstubAllGlobals()
    vi.useRealTimers()
  })

  it.each(SCRIPT_NAMES)('%s sends the reads the expectations name, step by step', async (name) => {
    const script = SCRIPTS.get(name)
    if (script === undefined) throw new Error(`no script ${name}`)
    const server = createNoticeServer()
    vi.stubGlobal('fetch', server.fetch)
    unmount = await mountScreen(screen)

    const results = await playScript(server, script)
    const expected = EXPECTED[screen][name]

    expect(Object.fromEntries(results.map(({ step, counts }) => [step.id, formatCounts(counts)])))
      .toEqual(expected.steps)
    expect(missedUpdates(screen, results)).toEqual(expected.missed)
    expect(disruptionCounts(results)).toEqual(expected.disruptions)
  })
})

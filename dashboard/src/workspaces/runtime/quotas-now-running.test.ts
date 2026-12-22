// @vitest-environment happy-dom
import { html } from '../../lib/html'
import { act, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { Observed } from '../../core'
import { keeperPath } from '../../routes/paths'
import { NO_FLEET_TURN_PREVIEWS } from '../keepers/fleet-turn-previews'
import type { KeeperActiveTurnPreview, TurnOpenActivity } from '../keepers/types'
import { enrichQuotaScopes } from './quota-scope-view'
import { accountTitlesByScopeId } from './quotas-overview-model'
import type { OverviewRead } from './quotas-overview-parts'
import { NowRunningTurns, type NowRunningTurnsProps } from './quotas-now-running'
import type { KeeperTurnRead } from './running-turns-view'
import { standingOf } from './runtime-standing.test-fixture'
import type { ProviderUsageScope, RuntimeResolution, RuntimeResolvedPayload } from './types'

const NOW = 1_700_000_000

const runtime = (id: string, provider: string, model: string): RuntimeResolution => ({
  id, provider, provider_id: id.split('.')[0] ?? id, model, model_table_id: model, effective_max_context: 200_000,
  max_context_source: 'capability', max_output_tokens: null, is_local: false, is_default: false,
  quota_rest: null, standing: standingOf('verified'), last_success: null, account_fact_noted_at: null,
})
const runtimes = [runtime('cc.opus', 'Claude Code', 'claude-opus-5-5'), runtime('zai.glm', 'Z.AI Coding', 'glm-5.3-flash')]
const scope: ProviderUsageScope = {
  scope: 'account:cc', scope_id: 'cc', credential_source: { kind: 'env', name: 'CC_KEY' }, runtime_ids: ['cc.opus'],
  credential_state: 'configured', providers: [{ id: 'cc', display_name: 'Claude Code' }],
  standing: standingOf('verified'), account_fact_noted_at: null, state: 'not_reported_since_start', windows: [],
}
const enriched = enrichQuotaScopes({
  scopes: [scope], accountEmails: new Map(), runtimes, lanes: [], assignments: [], history: null, nowUnix: NOW,
})
const resolved: OverviewRead<RuntimeResolvedPayload> = {
  kind: 'ready',
  data: {
    config_path: null, default_route: null, spare_lane: null, default_runtime: null, runtimes, lanes: [],
    exact_lanes: { state: 'read', lanes: [] }, assignments: [],
  },
}

const preview = (over: Partial<KeeperActiveTurnPreview>): KeeperActiveTurnPreview => ({
  status_text: 'said by the server', activity: 'waiting', open_activities: [], preparation: null, work_context: null,
  text_tail: '', last_tool: null, last_failure: null, runtime_id: null, updated_at_unix: NOW - 5, revision: 1, ...over,
})
const tool = (name: string): TurnOpenActivity => ({
  kind: 'tool', tool_use_id: null, name, stage: 'executing', started_at_unix: NOW - 9, since_unix: NOW - 9, cohort: null, reach: null,
})
const inTurn = (p: KeeperActiveTurnPreview): KeeperTurnRead => ({
  status: 'ok', active: { lane: 'main', owner_key: 'owner', started_at_unix: NOW - 60, preview: p },
})
const turnsOf = (rows: ReadonlyArray<readonly [string, KeeperTurnRead]>): Observed<ReadonlyMap<string, KeeperTurnRead>> =>
  ({ kind: 'value', data: new Map(rows), stale: false, updatedAt: NOW * 1000 })

describe('the turns running now on the now tab (RFC quotas D2)', () => {
  let host: HTMLElement

  beforeEach(() => {
    host = document.createElement('div')
    document.body.appendChild(host)
  })

  afterEach(() => {
    render(null, { container: host })
    host.remove()
  })

  const draw = (over: Partial<NowRunningTurnsProps>) => {
    const props: NowRunningTurnsProps = {
      turns: turnsOf([]), previews: NO_FLEET_TURN_PREVIEWS, resolved,
      accounts: { kind: 'ready', data: enriched }, accountEmails: new Map(), onNavigate: () => {}, ...over,
    }
    act(() => {
      render(html`<${NowRunningTurns} ...${props} />`, { container: host })
    })
  }
  const cell = (keeper: string, part: string) =>
    host.querySelector(`[data-testid="qo-now-turn-${keeper}"] [data-testid="qo-now-turn-${part}"]`)?.textContent?.trim()
  /** The account and the model a Keeper's row sits under. */
  const under = (keeper: string) => {
    const row = host.querySelector(`[data-testid="qo-now-turn-${keeper}"]`)
    return {
      account: row?.closest('[data-testid="qo-now-turn-account-group"]')
        ?.querySelector('[data-testid="qo-now-turn-account"]')?.textContent,
      model: row?.closest('[data-testid="qo-now-turn-model-group"]')?.querySelector('.qo-now-turn-model')?.textContent,
    }
  }

  it('lists each open turn under its account and model, with its activity', () => {
    const onNavigate = vi.fn()
    draw({
      onNavigate,
      turns: turnsOf([
        ['zeta', inTurn(preview({ activity: 'streaming', runtime_id: 'cc.opus' }))],
        ['alpha', inTurn(preview({ activity: 'tool', runtime_id: 'zai.glm', open_activities: [tool('Bash')] }))],
        ['resting', { status: 'ok', active: null }],
      ]),
    })

    const rows = [...host.querySelectorAll('[data-testid^="qo-now-turn-"][data-activity]')]
    expect(rows.map((row) => [row.getAttribute('data-testid'), row.getAttribute('data-activity')])).toEqual([
      // Claude Code's account sorts before Z.AI Coding, so zeta's group comes first.
      ['qo-now-turn-zeta', 'streaming'],
      ['qo-now-turn-alpha', 'tool'],
    ])
    expect(host.querySelector('[data-testid="qo-now-running-head"]')?.textContent).toBe('턴 2 · 응답 받는 중 1 · 도구 실행 중 1')
    expect(cell('alpha', 'activity')).toBe('Bash · 도구 실행 중')
    // A runtime no account names is shown by its provider.
    expect(under('alpha')).toEqual({ account: 'Z.AI Coding', model: 'glm-5.3-flash' })
    expect(under('zeta')).toEqual({
      account: accountTitlesByScopeId(enriched, new Map()).get(enriched[0]!.key),
      model: 'claude-opus-5-5',
    })

    act(() => host.querySelector<HTMLButtonElement>('[data-testid="qo-now-turn-zeta"] .qo-now-turn-keeper')!.click())
    expect(onNavigate).toHaveBeenCalledWith(keeperPath('zeta', 'chat'))
  })

  it('keeps the turns of one account and model together, and the turns before an attempt last', () => {
    draw({
      accounts: { kind: 'admin_only' },
      turns: turnsOf([
        ['alpha', inTurn(preview({ activity: 'streaming', runtime_id: 'zai.glm' }))],
        ['early', inTurn(preview({ activity: 'preparing' }))],
        ['omega', inTurn(preview({ activity: 'waiting', runtime_id: 'zai.glm' }))],
        ['mid', inTurn(preview({ activity: 'waiting', runtime_id: 'cc.opus' }))],
        ['stray', inTurn(preview({ activity: 'waiting', runtime_id: 'gone.model' }))],
      ]),
    })

    const groups = [...host.querySelectorAll('[data-testid="qo-now-turn-account-group"]')].map((group) => [
      group.querySelector('[data-testid="qo-now-turn-account"]')?.textContent,
      [...group.querySelectorAll('.qo-now-turn-keeper')].map((keeper) => keeper.textContent),
    ])
    expect(groups).toEqual([
      ['Claude Code', ['mid']],
      ['Z.AI Coding', ['alpha', 'omega']],
      ['계정 모름', ['stray']],
      ['런타임 고르기 전', ['early']],
    ])
    expect(under('stray').model).toBe('gone.model')
  })

  it('counts each group, keeps two accounts of one title apart, and files a turn with no preview as unknown', () => {
    const title = accountTitlesByScopeId(enriched, new Map()).get(enriched[0]!.key)!
    // A runtime no scope lists, whose provider is named as the account is.
    const stray = runtime('cc.other', title, 'claude-opus-5-5')
    // A second runtime of the same account that asks the same model as cc.opus.
    const twin = runtime('cc.twin', 'Claude Code', 'claude-opus-5-5')
    const sibling = runtime('cc.haiku', 'Claude Code', 'claude-haiku-5-5')
    const scopeWith = { ...scope, runtime_ids: ['cc.opus', 'cc.twin', 'cc.haiku'] }
    const accounts = enrichQuotaScopes({
      scopes: [scopeWith], accountEmails: new Map(), runtimes: [...runtimes, twin, sibling, stray], lanes: [], assignments: [],
      history: null, nowUnix: NOW,
    })
    draw({
      accounts: { kind: 'ready', data: accounts },
      resolved: {
        kind: 'ready',
        data: { ...resolved.data, runtimes: [...runtimes, twin, sibling, stray] },
      },
      turns: turnsOf([
        ['a-opus', inTurn(preview({ activity: 'streaming', runtime_id: 'cc.opus' }))],
        ['b-twin', inTurn(preview({ activity: 'waiting', runtime_id: 'cc.twin' }))],
        ['c-haiku', inTurn(preview({ activity: 'waiting', runtime_id: 'cc.haiku' }))],
        ['d-stray', inTurn(preview({ activity: 'waiting', runtime_id: 'cc.other' }))],
        ['e-blind', { status: 'ok', active: { lane: 'main', owner_key: 'o', started_at_unix: NOW - 60, preview: null } }],
      ]),
    })

    const groups = [...host.querySelectorAll('[data-testid="qo-now-turn-account-group"]')].map((group) => [
      group.querySelector('[data-testid="qo-now-turn-account"]')?.textContent,
      group.querySelector('[data-testid="qo-now-turn-count"]')?.textContent?.trim(),
      [...group.querySelectorAll('[data-testid="qo-now-turn-model-group"]')].map((held) => [
        held.querySelector('.qo-now-turn-model')?.textContent?.replace(/\s+/g, ' ').trim(),
        [...held.querySelectorAll('.qo-now-turn-keeper')].map((keeper) => keeper.textContent),
      ]),
      [...group.querySelectorAll('.qo-now-turn-keeper')].map((keeper) => keeper.textContent),
    ])
    expect(groups).toEqual([
      // Two accounts that read alike are two groups; the listed account first.
      [title, '· 턴 3', [
        ['claude-haiku-5-5', ['c-haiku']],
        // Two runtimes asking one model share a header that names both.
        ['claude-opus-5-5 · cc.opus, cc.twin', ['a-opus', 'b-twin']],
      ], ['c-haiku', 'a-opus', 'b-twin']],
      [title, '· 턴 1', [['claude-opus-5-5', ['d-stray']]], ['d-stray']],
      ['런타임 모름', '· 턴 1', [], ['e-blind']],
    ])
    // The counts of the groups add up to the head's.
    expect(host.querySelector('[data-testid="qo-now-running-head"]')?.textContent?.startsWith('턴 5')).toBe(true)
  })

  it('names the provider where no account is read, and a turn before its attempt apart', () => {
    draw({
      accounts: { kind: 'admin_only' },
      turns: turnsOf([
        ['alpha', inTurn(preview({ activity: 'streaming', runtime_id: 'cc.opus' }))],
        ['early', inTurn(preview({ activity: 'preparing' }))],
      ]),
    })

    expect(under('alpha').account).toBe('Claude Code')
    expect(cell('early', 'activity')).toBe('준비 중')
    expect(under('early')).toEqual({ account: '런타임 고르기 전', model: undefined })
  })

  it('says when nothing runs, which turns it could not read, and when the read failed', () => {
    draw({ turns: turnsOf([['resting', { status: 'ok', active: null }], ['lost', { status: 'unavailable', active: null }]]) })
    expect(host.querySelector('[data-testid="qo-now-running-none"]')?.textContent).toBe('지금 도는 턴이 없습니다.')
    expect(host.querySelector('[data-testid="qo-now-running-head"]')?.textContent).toBe('턴 0')
    expect(host.querySelector('[data-testid="qo-now-running-unread"]')?.textContent?.replace(/\s+/g, ' ').trim())
      .toBe('턴을 읽지 못한 Keeper 1 · lost')

    draw({ turns: { kind: 'failed', retryable: true, error: { kind: 'network', status: null, code: null, message: 'offline', retryable: true } } })
    expect(host.querySelector('[data-testid="qo-now-running"]')?.textContent).toContain('턴 조회 오류: offline')
    expect(host.querySelector('[data-testid="qo-now-running-head"]')).toBeNull()
  })
})

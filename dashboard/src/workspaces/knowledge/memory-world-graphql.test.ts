// @vitest-environment jsdom
import { graphqlOperation } from '../../test-support/graphql-request'
import { cleanup, fireEvent, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { resetTimeWindowForTests } from '../../core/time-window'
import { html } from '../../lib/html'
import { MEMORY_ANALYSIS_PATH, MEMORY_JOB_PATH, ROUTE } from '../../routes/paths'
import { resetRouterForTests } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { isCuratorStatus, navigateMemory, openMemoryDetails, reconnectMemoryTab } from '../../test-support/memory-tab'
import { renderInShell } from '../../test-support/relay-shell'
import { RoutedScreen } from '../../test-support/routed-screen'
import { fakeWorldLog } from '../../test-support/world-log-graphql'
import { isWorldMemoryGraphql, type WorldMemorySaid, worldMemoryGraphqlBody } from '../../test-support/world-memory-graphql'
import { MemoryTab } from './memory-tab'

describe('what the Memory tab says of the shared memory', () => {
  let answer: () => unknown

  beforeEach(() => {
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    resetTimeWindowForTests()
    resetRouterForTests(MEMORY_ANALYSIS_PATH)
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
    const log = fakeWorldLog()
    vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input, init) => {
      if (isCuratorStatus(input)) return Response.json({ owner: null })
      if (isWorldMemoryGraphql(input)) return Response.json(answer())
      return log.answer(input, init)
    }))
  })

  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    resetAuthStateForTests()
  })

  async function open(said: WorldMemorySaid) {
    answer = () => worldMemoryGraphqlBody(said)
    const view = renderInShell(html`<${RoutedScreen} screen=${MemoryTab} subroute="memory" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await openMemoryDetails(view.container)
    const briefing = within(await view.findByRole('region', { name: '브리핑' }))
    return { view, briefing }
  }
  /** The memory job has a screen of its own, so it takes the place of what was open. */
  async function openMemoryJob(view: Awaited<ReturnType<typeof open>>['view']) {
    await navigateMemory(MEMORY_JOB_PATH)
    return view.getByRole('region', { name: '기억 정리' })
  }
  const total = (view: Awaited<ReturnType<typeof open>>['view'], name: string) =>
    view.queryByText(name, { selector: '.ov-kpi-k' })?.nextElementSibling?.textContent?.trim()

  it('opens at the memory job of each Keeper when the address names it', async () => {
    resetRouterForTests(MEMORY_JOB_PATH)
    answer = () => worldMemoryGraphqlBody({
      writers: { errorCount: 0, warnCount: 0, keepers: [
        { keeper: 'beta', state: 'RESTING', level: 'OK', alarms: [], backlog: 'CAUGHT_UP', hasLane: true, stopReason: null, availableActs: ['RESUME'], snapshotFile: null },
      ] },
    })
    const view = renderInShell(html`<${RoutedScreen} screen=${MemoryTab} subroute="memory" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const table = await view.findByRole('region', { name: '기억 정리' })
    expect(table.textContent).toContain('beta')
    expect(view.queryByRole('button', { name: '관계와 상세' })).toBeNull()
    await navigateMemory(ROUTE.knowledgeMemory)
    expect((await view.findByRole('link', { name: '정리 작업' })).getAttribute('href')).toBe('#' + MEMORY_JOB_PATH)
    expect(view.queryByRole('region', { name: '기억 정리' })).toBeNull()
  })

  it('keeps request gaps and unprocessed records separate and removes resolved warnings on refresh', async () => {
    resetRouterForTests(MEMORY_JOB_PATH)
    const calm = { state: 'IDLE', level: 'OK', alarms: [], backlog: 'CAUGHT_UP', hasLane: true, stopReason: null, availableActs: [], snapshotFile: null } as const
    answer = () => worldMemoryGraphqlBody({
      writers: { errorCount: 1, warnCount: 1, keepers: [
        { ...calm, keeper: 'waiting', backlog: 'PENDING' },
        { ...calm, keeper: 'gap', level: 'WARN', alarms: ['W2', 'W3'] },
        { ...calm, keeper: 'failure', level: 'ERROR', alarms: ['E3', 'W2'], backlog: 'PENDING', state: 'ASKING' },
      ] },
    })
    const view = renderInShell(html`<${RoutedScreen} screen=${MemoryTab} subroute="memory" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const job = within(await view.findByRole('region', { name: '기억 정리' }))
    const [failure, gap, waiting] = job.getAllByRole('row').slice(1)
    expect(failure!.textContent).toMatch(/failure.*오류.*읽을 기록 있음.*E3.*W2/s)
    expect(gap!.textContent).toMatch(/gap.*경고.*읽을 기록 없음.*W2.*빈 구간.*W3/s)
    expect(waiting!.textContent).toMatch(/waiting.*읽을 기록 있음/s)
    expect(waiting!.textContent).not.toMatch(/W2|빈 구간/)
    expect(within(gap!).queryByRole('button')).toBeNull()
    expect(within(gap!).getByText('복구 작업 없음')).toBeTruthy()
    expect(job.getByText('경고 1')).toBeTruthy()
    answer = () => worldMemoryGraphqlBody({
      writers: { errorCount: 0, warnCount: 0, keepers: [{ ...calm, keeper: 'gap' }] },
    })
    await reconnectMemoryTab()
    await waitFor(() => expect(job.queryAllByText('W2')).toHaveLength(0))
    expect(job.getByRole('row', { name: /gap/ })).toBeTruthy()
    expect(job.queryByText('경고 1')).toBeNull()
  })

  it('distinguishes unread work without a model, a disabled writer and an unreadable log', async () => {
    resetRouterForTests(MEMORY_JOB_PATH)
    const missing = { state: 'IDLE', level: 'WARN', alarms: ['W1'], hasLane: false, stopReason: null, availableActs: [], snapshotFile: null } as const
    answer = () => worldMemoryGraphqlBody({
      writers: { errorCount: 0, warnCount: 2, keepers: [
        { ...missing, keeper: 'missing', backlog: 'PENDING' },
        { ...missing, keeper: 'disabled', level: 'OK', alarms: [], backlog: 'PAUSED' },
        { ...missing, keeper: 'broken', backlog: 'CHECK_FAILED' },
      ] },
    })
    const view = renderInShell(html`<${RoutedScreen} screen=${MemoryTab} subroute="memory" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const job = within(await view.findByRole('region', { name: '기억 정리' }))
    const row = (name: RegExp) => job.getByRole('row', { name })
    expect(row(/missing/).textContent).toMatch(/읽을 기록 있음.*모델 설정/s)
    expect(row(/disabled/).textContent).toContain('자동 읽기 꺼짐')
    expect(row(/disabled/).textContent).not.toMatch(/모델 설정|W1/)
    expect(row(/broken/).textContent).toMatch(/확인 실패.*턴 기록/s)
    expect(row(/broken/).textContent).not.toMatch(/읽을 기록 있음|모델 설정/)
  })

  it('leads from the shared memory to the memory job when it fails for a Keeper, and only then', async () => {
    const said = (errorCount: number) => worldMemoryGraphqlBody({ writers: { errorCount, warnCount: 1, keepers: [] } })
    const links = (view: HTMLElement) => view.querySelectorAll(`a[href="#${MEMORY_JOB_PATH}"]`).length
    answer = () => said(2)
    const view = renderInShell(html`<${RoutedScreen} screen=${MemoryTab} subroute="memory" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await waitFor(() => expect(links(view.container)).toBe(1))
    answer = () => said(0)
    await reconnectMemoryTab()
    await waitFor(() => expect(links(view.container)).toBe(0))
  })

  it('gives the numbers and the state that the server gave', async () => {
    const { view, briefing } = await open({
      digest: { text: 'Two decisions stand.', factCount: 2, digestRevision: 15 },
      claims: [{ claimId: 'wf-1', claim: 'First' }, { claimId: 'wf-2', claim: 'Second' }],
      edges: [{ fromFactId: 'wf-2', toFactId: 'wf-1', kind: 'REFINES' }],
      writers: { errorCount: 1, warnCount: 2, keepers: [
        { keeper: 'beta', state: 'IDLE', level: 'WARN', alarms: ['W2'], backlog: 'CAUGHT_UP', hasLane: true, stopReason: null, availableActs: [], snapshotFile: { kind: 'ABSENT', sha: null, bytes: null } },
      ] },
    })
    expect(total(view, 'Claims')).toBe('2')
    expect(view.getByRole('tab', { name: '관계도' })).toBeTruthy()
    expect(total(view, '판 번호 · 관계 수')?.replace(/\s+/g, ' ')).toBe('r15 · 1')
    expect(briefing.getByText('Two decisions stand.')).toBeTruthy()
    expect(briefing.getByText('출처 2')).toBeTruthy()
    const writers = await openMemoryJob(view)
    for (const said of ['오류 1', '경고 2', 'beta', 'absent']) expect(writers.textContent).toContain(said)
  })

  it('leaves out a relation of a memory with itself', async () => {
    const { view } = await open({
      claims: [{ claimId: 'wf-1', claim: 'First' }],
      edges: [{ fromFactId: 'wf-1', toFactId: 'wf-1', kind: 'REFINES' }],
    })
    expect(total(view, '판 번호 · 관계 수')?.replace(/\s+/g, ' ')).toBe('없음 · 0')
  })

  it('counts nothing where there is no shared memory, no briefing and no Librarian', async () => {
    const { view, briefing } = await open({ state: 'MISSING' })
    expect(total(view, 'Claims')).toBe('없음')
    expect(total(view, '공개 기억 간 충돌')).toBe('—')
    expect(total(view, '판 번호 · 관계 수')).toBeUndefined()
    for (const uncounted of ['Claims', '충돌']) expect(view.getByRole('tab', { name: uncounted })).toBeTruthy()
    expect(view.queryByRole('tab', { name: '관계도' })).toBeNull()
    expect(briefing.queryByText(/출처/)).toBeNull()
    const writers = await openMemoryJob(view)
    expect(within(writers).getByText('이 서버에서 돌지 않음')).toBeTruthy()
    expect(writers.textContent).not.toMatch(/오류|경고/)
  })

  it('tells a list without conflicts from one that is not there and from one that could not be read', async () => {
    const { view } = await open({ state: 'MISSING' })
    fireEvent.click(view.getByRole('tab', { name: '충돌' }))
    const conflicts = view.getByRole('region', { name: '활성 충돌 비교' })
    expect(conflicts.textContent).toContain('공유 기억 저장소가 없습니다.')
    expect(conflicts.textContent).not.toContain('0건')

    answer = () => worldMemoryGraphqlBody({})
    await reconnectMemoryTab()
    await waitFor(() => expect(conflicts.textContent).toContain('현재 충돌로 연결된 공개 기억이 없습니다.'))

    answer = () => ({ data: null, errors: [{ message: 'world memory db unavailable: locked' }] })
    await reconnectMemoryTab()
    await waitFor(() => expect(view.container.textContent).toContain('world memory db unavailable: locked'))
    expect(conflicts.textContent).toContain('현재 충돌 목록을 확인할 수 없습니다.')
    expect(conflicts.textContent).not.toContain('현재 충돌로 연결된 공개 기억이 없습니다.')
  })

  it.each([true, false])('reads Curator conflicts on demand after the first World read fails (history available=%s)', async historyAvailable => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    const entry = { id: 'conflict-1', text: 'The opening times differ.',
      members: [{ sourceState: 'UNAVAILABLE', currentClaim: null }] }
    const readLedger = vi.fn(() => Response.json({
      data: { workspaceMemoryLedger: { status: 'AVAILABLE', conflicts: [entry] } },
    }))
    const log = fakeWorldLog()
    if (!historyAvailable) log.unavailable = 'history unavailable'
    vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input, init) => {
      if (isCuratorStatus(input)) return Response.json({ owner: null })
      if (isWorldMemoryGraphql(input)) {
        return Response.json({ data: null, errors: [{ message: 'world memory db unavailable: locked' }] })
      }
      return graphqlOperation(input, init) === 'CuratorConflictsQuery' ? readLedger() : log.answer(input, init)
    }))

    const view = renderInShell(html`<${RoutedScreen} screen=${MemoryTab} subroute="memory" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await waitFor(() => {
      expect(resourceCache.observe('kn:memory:world').value.kind).toBe('failed')
      expect(resourceCache.observe('kn:memory:diff:24h').value.kind).toBe(historyAvailable ? 'value' : 'failed')
    })
    await openMemoryDetails(view.container)
    fireEvent.click(await view.findByRole('tab', { name: '충돌' }))
    const panel = within(await view.findByRole('tabpanel', { name: '충돌' }))
    expect(readLedger).not.toHaveBeenCalled()
    fireEvent.click(panel.getByRole('button', { name: '분류 읽기' }))
    const card = await panel.findByRole('article')
    expect(readLedger).toHaveBeenCalledTimes(1)
    expect(card.textContent).toContain(entry.id)
    expect(card.textContent).toContain(entry.text)
    expect(panel.getByText('현재 충돌 목록을 확인할 수 없습니다.')).toBeTruthy()
    expect(panel.queryByText('현재 충돌로 연결된 공개 기억이 없습니다.')).toBeNull()
  })
})

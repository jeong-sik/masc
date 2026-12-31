// @vitest-environment jsdom
import { isWorkspacePathsRead, workspacePathsReply } from '../../test-support/workspace-paths-graphql'
import { graphqlOperation } from '../../test-support/graphql-request'
import { describe, expect, it, vi } from 'vitest'
import {
  isKeepersRosterGqlUrl,
  isKeepersTurnsGqlUrl,
  makeKeepersRosterGqlEnvelope,
  makeKeepersTurnsGqlEnvelope,
} from '../../test-support/keepers-graphql'
import {
  isKeeperMemoryFactsGqlUrl,
  isKeeperMemoryInternalsGqlUrl,
  isKeeperMemoryJournalGqlUrl,
} from '../../test-support/keeper-memory-graphql'
import {
  isKeeperSandboxGqlUrl,
  keeperSandboxForbiddenGqlBody,
  keeperSandboxFoundGqlBody,
} from '../../test-support/sandboxes-graphql'
import { html } from '../../lib/html'
import { act, render, fireEvent, waitFor } from '@testing-library/react'
import { observedValue } from '../../core/resource-cache'
import { authSession } from '../../core/auth'
import { canFetchPortraitForSession } from '../../lib/portrait-cache'
import { makePlayerSession, makeSignedInSession, makeSignedOutSession } from '../../test-support/auth-session'
import { openKeeperSettings, RoutedScreen } from '../../test-support/routed-screen'
import { toolCallsRead } from '../../test-support/tool-calls-graphql'
import { navigate } from '../../routes/router'
import { fetchKeeperSandbox } from '../../api/sandboxes-relay'
import { runQueuedChatOperationNext } from './chat-queue-api'
import { recoverCutReplyFromJournal } from './chat-reply-journal'
import { transcribeVoiceAudio } from '../../api/voice-transcribe'
import { KeeperDebugCompanion } from './keeper-debug-companion'
import { KEEPER_CHAT_INPUT_LABEL } from './keeper-chat-composer'
import { KeeperChatTab } from './keeper-chat-tab'
import { KeeperHeader } from './keeper-header'
import { KeeperMemoryTab } from './keeper-memory-tab'
import { KeeperPortraitCandleTab } from './keeper-portrait-candle-tab'
import { KeeperReadNotice } from './keeper-read'
import { KeeperRoster } from './keeper-roster'
import { KeeperWorkSandboxTab } from './keeper-work-sandbox-tab'
import { KeeperConfigTab } from './keeper-config-tab'
import { KeeperPromptTab } from './keeper-prompt-tab'
import { KeepersWorkspace } from './index'
import { makeRosterKeeper, queuedOperations, setUpKeeperScreens } from './keeper-screens.test-fixture'

describe('what each account may do with a Keeper', () => {
  setUpKeeperScreens()

  it('enforces D4 Person Keeper Owner-only privacy for Memory, Chat, Prompt, Debug, and Work while allowing Admin sandbox telemetry and emergency shutdown', async () => {
    const otherPersonOwnership = { kind: 'person' as const, ownerAccountId: 'acct-alice' }
    const otherPersonKeeper = makeRosterKeeper({
      name: 'alice-personal',
      ownership: otherPersonOwnership,
    })
    // Non-owner Admin: DENIED private reads/writes (memory, chat, prompt, debug, operator-note/tool-calls)
    // ALLOWED sandbox telemetry + emergency shutdown (D4)
    authSession.value = makeSignedInSession({ accountId: 'acct-admin', role: 'admin', csrfToken: 'csrf-admin' })
    const paths: string[] = []
    const urls: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (isWorkspacePathsRead(input, init)) return workspacePathsReply('/room')
      const url = new URL(String(input), 'http://localhost')
      paths.push(url.pathname)
      urls.push(url.toString())
      if (url.pathname === '/graphql' && url.searchParams.get('operationName') === 'KeeperLinkedTasksApiQuery') {
        return Response.json({
          data: {
            tasks: {
              __typename: 'TasksSnapshot',
              backlog: { todo: 0, claimed: 0, inProgress: 0, awaitingVerification: 0, done: 0, cancelled: 0 },
              currentTasks: [],
            },
          },
        })
      }
      if (isKeeperSandboxGqlUrl(url.toString(), 'alice-personal')) {
        return Response.json(keeperSandboxFoundGqlBody({ keeper: 'alice-personal', backend: 'docker' }))
      }
      if (url.pathname === '/api/v1/keepers/alice-personal/shutdown') {
        return Response.json({ ok: true, action: 'shutdown', name: 'alice-personal', already_absent: true })
      }
      return Response.json({ ok: true })
    }))

    // 1. Memory tab -> Owner-only notice, 0 memory fetches
    const mem = render(html`<${RoutedScreen} screen=${KeeperMemoryTab} keeperName="alice-personal" ownership=${otherPersonOwnership} />`)
    expect(mem.getByTestId('keeper-memory-owner-only')).toBeTruthy()
    mem.unmount()

    // 2. Chat tab -> Owner-only notice, 0 chat fetches
    const chat = render(html`<${KeeperChatTab} keeper=${otherPersonKeeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    expect(chat.getByTestId('keeper-chat-owner-only')).toBeTruthy()
    chat.unmount()

    // 3. Prompt tab -> Owner-only notice, 0 prompt fetches
    const prompt = render(html`<${KeeperPromptTab} keeperName="alice-personal" ownership=${otherPersonOwnership} />`)
    expect(prompt.getByTestId('keeper-prompt-owner-only')).toBeTruthy()
    prompt.unmount()

    // 4. Debug companion -> Owner-only notice, 0 trace/memory/prompt fetches
    const dbg = render(html`<${KeeperDebugCompanion} keeperName="alice-personal" ownership=${otherPersonOwnership} onClose=${vi.fn()} onInspect=${vi.fn()} />`)
    expect(dbg.getByTestId('keeper-debug-owner-only')).toBeTruthy()
    dbg.unmount()

    // 5. Work & Sandbox -> Admin sees sandbox totals and the terminal. Per-tool stats stay private.
    const work = render(html`<${KeeperWorkSandboxTab} keeperName="alice-personal" ownership=${otherPersonOwnership} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    expect(work.getByTestId('keeper-work-owner-only')).toBeTruthy()
    expect(work.queryByRole('textbox', { name: '다음 턴에 전할 말 입력' })).toBeNull()
    await waitFor(() => {
      expect(urls.some((u) => isKeeperSandboxGqlUrl(u, 'alice-personal'))).toBe(true)
      expect(work.getByRole('region', { name: /이 Keeper의 도구 호출/ }).textContent).toContain('0건')
    })
    expect(paths.some((p) => p.includes('/memory-') || p.includes('/chat/') || p.includes('/prompt-') || p.includes('/tool-stats') || p.includes('/operator-note'))).toBe(false)
    expect(urls.some((u) => isKeeperMemoryFactsGqlUrl(u) || isKeeperMemoryJournalGqlUrl(u) || isKeeperMemoryInternalsGqlUrl(u)
      || toolCallsRead(u) !== null)).toBe(false)
    work.unmount()

    // 6. Header -> Admin CAN trigger Emergency Shutdown on Person Keeper, CANNOT Boot/Pause/Delete
    const hdr = render(html`<${KeeperHeader} keeper=${otherPersonKeeper} activeTab="work-sandbox" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`)
    expect(hdr.getByTestId('keeper-ownership-badge').textContent).toContain('Person Keeper')
    expect(hdr.queryByRole('button', { name: '일시정지' })).toBeNull()
    expect(hdr.queryByRole('button', { name: '삭제' })).toBeNull()
    fireEvent.click(hdr.getByTestId('keeper-emergency-shutdown-btn'))
    await waitFor(() => {
      expect(paths).toContain('/api/v1/keepers/alice-personal/shutdown')
    })
    hdr.unmount()

    // 7. Non-owner Worker: CANNOT trigger Emergency Shutdown or read Sandbox telemetry on another user's Person Keeper
    authSession.value = makeSignedInSession({ accountId: 'acct-bob', role: 'worker' })
    const bobHdr = render(html`<${KeeperHeader} keeper=${otherPersonKeeper} activeTab="work-sandbox" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`)
    expect(bobHdr.queryByTestId('keeper-emergency-shutdown-btn')).toBeNull()
    bobHdr.unmount()

    paths.length = 0
    urls.length = 0
    const bobWork = render(html`<${KeeperWorkSandboxTab} keeperName="alice-personal" ownership=${otherPersonOwnership} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    expect(bobWork.getByTestId('keeper-sandbox-access-denied')).toBeTruthy()
    expect(bobWork.queryByTestId('keeper-sandbox-terminal')).toBeNull()
    expect(urls.some((u) => isKeeperSandboxGqlUrl(u) || u.includes('/infra/sandboxes'))).toBe(false)
    bobWork.unmount()

    // 8. Owner (Alice, Worker): CAN trigger Emergency Shutdown & recover cut journal on her own Person Keeper;
    //    non-owner Admin is denied journal recovery on Alice's Person Keeper; Voice STT stays Admin-only.
    authSession.value = makeSignedInSession({ accountId: 'acct-alice', role: 'worker' })
    const aliceHdr = render(html`<${KeeperHeader} keeper=${otherPersonKeeper} activeTab="work-sandbox" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`)
    expect(aliceHdr.getByTestId('keeper-emergency-shutdown-btn')).toBeTruthy()
    aliceHdr.unmount()

    const aliceChat = render(html`<${KeeperChatTab} keeper=${otherPersonKeeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    expect(aliceChat.queryByRole('button', { name: '마이크' })).toBeNull()
    expect(aliceChat.queryByRole('button', { name: '음성 파일 전사' })).toBeNull()
    aliceChat.unmount()

    authSession.value = makeSignedInSession({ accountId: 'acct-admin', role: 'admin' })
    const adminRecover = await recoverCutReplyFromJournal('alice-personal', 'op-1', { ownership: otherPersonOwnership })
    expect(adminRecover.ok).toBe(false)
    if (!adminRecover.ok) expect(adminRecover.error.code).toBe('owner_only')

    // 9. #55931 scope sync: external route navigation without ?scope=personal resets back to operator scope
    navigate('/keepers?scope=personal')
    const scopedView = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" onNavigate=${navigate} onInspect=${vi.fn()} />`)
    await waitFor(() => {
      expect(scopedView.getByTestId('keepers-scope-personal').getAttribute('aria-pressed')).toBe('true')
    })
    act(() => { navigate('/keepers/code-reviewer-sister/chat') })
    await waitFor(() => {
      expect(scopedView.getByTestId('keepers-scope-operator').getAttribute('aria-pressed')).toBe('true')
    })
    scopedView.unmount()
  })

  it('gates Keeper config schema, roster create, and companion config-diff for non-admin workers and renders compact retained refresh pill', async () => {
    authSession.value = makeSignedInSession({ accountId: 'u-worker', role: 'worker', csrfToken: 'csrf-worker' })
    const seenUrls: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      seenUrls.push(url)
      if (url.includes('/api/v1/keepers/oauth/attached-tools')) {
        return new Response(JSON.stringify({ keeper: new URL(url, 'http://localhost').searchParams.get('keeper'), providers: [] }), { status: 200, headers: { 'Content-Type': 'application/json' } })
      }
      return new Response(JSON.stringify({ entries: [], turns: [] }), { status: 200, headers: { 'Content-Type': 'application/json' } })
    }))

    // 1. KeeperConfigTab skips /api/v1/config/schema and renders admin-locked state for config & secrets, while reading attached-tools read-only
    const cfg = render(html`<${RoutedScreen} screen=${KeeperConfigTab} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} onMutated=${vi.fn()} />`)
    expect(cfg.getByTestId('keeper-config-admin-locked')).toBeTruthy()
    openKeeperSettings('code-reviewer-sister', 'secrets')
    expect(cfg.getByTestId('keeper-secrets-admin-locked')).toBeTruthy()
    expect(cfg.queryByRole('button', { name: '시크릿 저장' })).toBeNull()
    openKeeperSettings('code-reviewer-sister', 'services')
    expect(cfg.getByTestId('keeper-oauth-admin-locked')).toBeTruthy()
    expect(seenUrls.some((u) => u.includes('/api/v1/config/schema'))).toBe(false)
    await waitFor(() => {
      expect(seenUrls.some((u) => u.includes('/api/v1/keepers/oauth/attached-tools'))).toBe(true)
    })
    openKeeperSettings('code-reviewer-sister')
    cfg.unmount()

    // 2. KeeperRoster hides the button that makes a Keeper from a worker
    const rosterView = render(
      html`<${KeeperRoster} roster=${observedValue([makeRosterKeeper()])} turnsObservation=${null} selectedKeeper="code-reviewer-sister" onSelectKeeper=${vi.fn()} onCreatedKeeper=${vi.fn()} />`,
    )
    expect(rosterView.queryByRole('button', { name: /Keeper 만들기/ })).toBeNull()
    rosterView.unmount()

    // 3. KeeperDebugCompanion skips /api/v1/config/schema on Config Diff tab and renders admin-locked state
    const cmp = render(html`<${KeeperDebugCompanion} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} onClose=${vi.fn()} onInspect=${vi.fn()} />`)
    fireEvent.click(cmp.getByRole('tab', { name: '설정 비교' }))
    expect(cmp.getByTestId('companion-config-diff-admin-locked')).toBeTruthy()
    expect(seenUrls.some((u) => u.includes('/api/v1/config/schema'))).toBe(false)
    cmp.unmount()

    // 4. KeeperReadNotice uses compact .kp-pill for retained background refresh vs .kp-empty for cold load
    const retainedView = render(
      html`<${KeeperReadNotice} label="상태" read=${{ data: { ok: true }, received: true, loading: true, error: null, refresh: async () => {} }} />`,
    )
    expect(retainedView.container.querySelector('.kp-pill[data-tone="info"]')).not.toBeNull()
    expect(retainedView.container.querySelector('.kp-empty')).toBeNull()
    retainedView.unmount()

    const coldView = render(
      html`<${KeeperReadNotice} label="상태" read=${{ data: null, received: false, loading: true, error: null, refresh: async () => {} }} />`,
    )
    expect(coldView.container.querySelector('.kp-empty')).not.toBeNull()
    coldView.unmount()
  })

  it('provides #55931 Operator Fleet vs My Personal Keepers scope switcher, portrait gating, sandbox 403 ownership UX, and unified RBAC', async () => {
    const seenUrls: string[] = []
    const adminSession = makeSignedInSession({ accountId: 'acc-admin', role: 'admin', csrfToken: 'csrf-admin' })
    authSession.value = adminSession
    expect(canFetchPortraitForSession(adminSession)).toBe(true)

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      seenUrls.push(url)
      const operation = graphqlOperation(url, init)
      if (operation === 'PersonalKeepersWireListQuery') {
        return new Response(JSON.stringify({ data: { personalKeepers: [] } }), { status: 200, headers: { 'Content-Type': 'application/json' } })
      }
      if (operation === 'PersonalKeepersWireProviderAccountsQuery') {
        return new Response(JSON.stringify({ data: { providerAccounts: { accounts: [], runtimes: [] } } }), { status: 200, headers: { 'Content-Type': 'application/json' } })
      }
      if (operation === 'IntegrationsReadQuery') {
        return new Response(JSON.stringify({ data: { personIntegrations: [] } }), { status: 200, headers: { 'Content-Type': 'application/json' } })
      }
      if (isKeepersRosterGqlUrl(url)) {
        return new Response(JSON.stringify(makeKeepersRosterGqlEnvelope({ keepers: [] })), { status: 200, headers: { 'Content-Type': 'application/json' } })
      }
      if (isKeepersTurnsGqlUrl(url)) {
        return new Response(JSON.stringify(makeKeepersTurnsGqlEnvelope({ keepers: [] })), { status: 200, headers: { 'Content-Type': 'application/json' } })
      }
      if (isKeeperSandboxGqlUrl(url, 'other-keeper')) {
        return new Response(JSON.stringify(keeperSandboxForbiddenGqlBody('not owner')), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      if (url.includes('/api/v1/keepers/oauth/attached-tools')) {
        return new Response(JSON.stringify({
          keeper: 'code-reviewer-sister',
          providers: [{ provider: 'github', provider_label: 'GitHub', attached: true, enabled: true, tools: ['gh_pr'] }],
        }), { status: 200, headers: { 'Content-Type': 'application/json' } })
      }
      return new Response(JSON.stringify({ ok: true }), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      })
    }))

    // 1. #55931 Scope Switcher: starts on Operator Fleet and switches cleanly to My Personal Keepers
    const navCalls: string[] = []
    const wsView = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" onNavigate=${(p: string) => navCalls.push(p)} onInspect=${vi.fn()} />`)
    expect(wsView.getByTestId('keepers-scope-switcher')).toBeTruthy()
    await waitFor(() => {
      expect(seenUrls.some((u) => isKeepersRosterGqlUrl(u))).toBe(true)
      expect(seenUrls.some((u) => u.includes('/api/v1/gate/keepers'))).toBe(false)
    })
    const operator = wsView.getByTestId('keepers-scope-operator')
    const personal = wsView.getByTestId('keepers-scope-personal')
    act(() => { operator.focus() })
    fireEvent.keyDown(operator, { key: 'ArrowRight' })
    expect(document.activeElement).toBe(personal)
    expect(operator.tabIndex).toBe(-1)
    expect(navCalls).not.toContain('/keepers?scope=personal')
    fireEvent.click(personal)
    expect(navCalls).toContain('/keepers?scope=personal')
    expect(document.activeElement).toBe(wsView.getByTestId('keepers-scope-personal'))
    await waitFor(() => {
      expect(wsView.getByTestId('ma-personal-keepers-workspace')).toBeTruthy()
      expect(seenUrls.some((u) => graphqlOperation(u) === 'PersonalKeepersWireListQuery')).toBe(true)
      expect(seenUrls.some((u) => graphqlOperation(u) === 'PersonalKeepersWireProviderAccountsQuery')).toBe(true)
    })
    wsView.unmount()

    // Signed-out and Player sessions render mode notice with 0x fetches
    for (const denied of [makeSignedOutSession(), makePlayerSession()]) {
      seenUrls.length = 0
      authSession.value = denied
      const deniedView = await act(async () => render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`))
      expect(deniedView.getByTestId('keepers-mode-notice')).toBeTruthy()
      expect(seenUrls).toEqual([])
      deniedView.unmount()
    }
    authSession.value = adminSession

    // Sandbox 403 surfaces clear ownership message
    const sandboxRes = await fetchKeeperSandbox('other-keeper')
    expect(sandboxRes.ok).toBe(false)
    if (!sandboxRes.ok) {
      expect(sandboxRes.error.message).toContain('소유')
    }

    // 2. Worker: GET /keepers/oauth/attached-tools stays readable while mutations/CanAdmin fail closed
    seenUrls.length = 0
    authSession.value = makeSignedInSession({ accountId: 'acc-worker', role: 'worker' })
    expect(canFetchPortraitForSession(authSession.value)).toBe(true)

    const cfgView = render(html`<${RoutedScreen} screen=${KeeperConfigTab} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} onMutated=${vi.fn()} />`)
    expect(cfgView.getByTestId('keeper-config-admin-locked')).toBeTruthy()
    expect(seenUrls.some((u) => u.includes('/api/v1/config/schema'))).toBe(false)
    openKeeperSettings('code-reviewer-sister', 'services')
    await waitFor(() => {
      expect(seenUrls.some((u) => u.includes('/api/v1/keepers/oauth/attached-tools'))).toBe(true)
    })
    openKeeperSettings('code-reviewer-sister', 'secrets')
    expect(cfgView.getByTestId('keeper-secrets-admin-locked')).toBeTruthy()
    expect(seenUrls.some((u) => u.includes('/api/v1/config/schema'))).toBe(false)
    openKeeperSettings('code-reviewer-sister')
    cfgView.unmount()

    // KeeperMemoryTab & KeeperHeader & KeeperWorkSandboxTab enforce CanAdmin for Worker
    seenUrls.length = 0
    const memView = render(html`<${RoutedScreen} screen=${KeeperMemoryTab} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} />`)
    expect(memView.getByTestId('keeper-memory-admin-locked')).toBeTruthy()
    expect(seenUrls).toEqual([])
    memView.unmount()

    const hdrView = render(
      html`<${KeeperHeader} keeper=${makeRosterKeeper()} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`,
    )
    expect(hdrView.queryByRole('button', { name: '일시정지' })).toBeNull()
    expect(hdrView.queryByRole('button', { name: '삭제' })).toBeNull()
    hdrView.unmount()

    const workView = await act(async () => render(html`<${KeeperWorkSandboxTab} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`))
    expect(workView.getByTestId('keeper-tool-calls-admin-locked')).toBeTruthy()
    expect(seenUrls.some((u) => toolCallsRead(u) !== null)).toBe(false)
    workView.unmount()

    // CanAdmin chat helpers reject before fetch() for Worker
    seenUrls.length = 0
    const sttRes = await transcribeVoiceAudio(new Uint8Array([1, 2, 3]), 'audio/webm')
    expect(sttRes.ok).toBe(false)
    const runNextRes = await runQueuedChatOperationNext('code-reviewer-sister', 'op-1')
    expect(runNextRes.ok).toBe(false)
    expect(seenUrls).toEqual([])

    // 3. KeeperDebugCompanion Context tab under Worker: skips CanAdmin /prompt-captures, /prompt-capture, /checkpoints, /provider-input
    seenUrls.length = 0
    const workerCmp = render(html`<${KeeperDebugCompanion} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} onClose=${vi.fn()} onInspect=${vi.fn()} />`)
    fireEvent.click(workerCmp.getByRole('tab', { name: '컨텍스트' }))
    await waitFor(() => {
      expect(seenUrls.some((u) => u.includes('/turn-records'))).toBe(true)
    })
    expect(workerCmp.getByTestId('companion-last-prompt-admin-locked')).toBeTruthy()
    expect(workerCmp.getByTestId('companion-checkpoints-admin-locked')).toBeTruthy()
    expect(seenUrls.some((u) => u.includes('/prompt-capture'))).toBe(false)
    expect(seenUrls.some((u) => u.includes('/last-prompt'))).toBe(false)
    expect(seenUrls.some((u) => u.includes('/checkpoints'))).toBe(false)
    expect(seenUrls.some((u) => u.includes('/provider-input'))).toBe(false)
    workerCmp.unmount()

    // 4. Player session: 0x workspace reads across Debug Companion, Portrait/Items, and Portrait cache (D2)
    seenUrls.length = 0
    authSession.value = makePlayerSession()
    expect(canFetchPortraitForSession(authSession.value)).toBe(false)
    const playerCmp = render(html`<${KeeperDebugCompanion} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} onClose=${vi.fn()} onInspect=${vi.fn()} />`)
    expect(playerCmp.getByTestId('companion-turn-records-locked')).toBeTruthy()
    await act(async () => {
      fireEvent.click(playerCmp.getByRole('tab', { name: '컨텍스트' }))
    })
    expect(playerCmp.getByTestId('companion-context-locked')).toBeTruthy()
    expect(playerCmp.getByTestId('companion-last-prompt-admin-locked')).toBeTruthy()
    expect(seenUrls).toEqual([])
    playerCmp.unmount()

    const portraitTab = render(
      html`<${RoutedScreen} screen=${KeeperPortraitCandleTab} keeper=${makeRosterKeeper()} onMutated=${vi.fn()} />`,
    )
    await waitFor(() => expect(portraitTab.queryByTestId('candle-catalog-member-locked')).not.toBeNull())
    expect(seenUrls).toEqual([])
    portraitTab.unmount()
  })

  it('gates chat /tool-result, /chat/events recovery, and voice transcribe on Admin while allowing Interrupt Turn for Worker and denying Player', async () => {
    const seenUrls: string[] = []
    const json = (data: unknown) =>
      new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      seenUrls.push(url)
      if (url.includes('/chat/history/page')) {
        return json({
          has_more: false,
          next_cursor: null,
          messages: [
            {
              id: 'asst-tool-1',
              role: 'assistant',
              content: '',
              ts: 1_700_000_010,
              tool_calls: [{ id: 'tc-1', execution_id: 'exec-rbac-1', name: 'bash', args: '{"cmd":"ls"}' }],
            },
          ],
        })
      }
      if (url.includes('/chat/operations')) return json(queuedOperations())
      if (url.includes('/api/v1/keepers/chat/stream')) {
        // Cut stream without RUN_FINISHED -> must NOT hit /chat/events for Worker
        const sse = `data: ${JSON.stringify({ type: 'TEXT_MESSAGE_CONTENT', delta: 'Partial before cut' })}\n\n`
        return new Response(sse, { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
      }
      if (url.includes('/api/v1/keepers/turn/interrupt')) {
        return json({ keeper_name: makeRosterKeeper().name, actor: 'worker', signalled: true, interrupt_token: 'cbd9ed04-5dfa-434c-8cfb-8d6a759034e2', chat_control_token: 'next' })
      }
      if (graphqlOperation(url, init) === 'KeeperToolApprovalModesQuery') {
        return json({
          data: { keeperToolApprovalModes: { defaultMode: 'AUTO', overrides: [], restoreError: null } },
        })
      }
      return json({ ok: true })
    }))

    // 1. Direct recoverCutReplyFromJournal fails closed for Worker and Player
    for (const nonAdmin of [makeSignedInSession({ role: 'worker' }), makePlayerSession()]) {
      authSession.value = nonAdmin
      const rec = await recoverCutReplyFromJournal('code-reviewer-sister', 'op-cut-1', { ownership: { kind: 'operator' } })
      expect(rec.ok).toBe(false)
    }
    expect(seenUrls.some((u) => u.includes('/chat/events'))).toBe(false)

    // 2. KeeperChatTab under Worker: expanding tool card & cut stream fire 0x /tool-result or /chat/events
    seenUrls.length = 0
    authSession.value = makeSignedInSession({ role: 'worker' })
    const chat = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
    )
    await waitFor(() => {
      expect(chat.container.querySelector('[data-testid="chat-tool-result-admin-locked"]')).not.toBeNull()
    })
    expect(chat.queryByRole('button', { name: '실행 결과 불러오기' })).toBeNull()

    // Trigger cut stream under Worker -> 0x /chat/events & no button that asks for it
    const composer = chat.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    fireEvent.input(composer, { target: { value: 'Trigger cut stream' } })
    fireEvent.keyDown(composer, { key: 'Enter' })
    await waitFor(() => expect(chat.container.textContent).toContain('Partial before cut'))
    await new Promise((r) => setTimeout(r, 20))
    expect(seenUrls.some((u) => u.includes('/tool-result'))).toBe(false)
    expect(seenUrls.some((u) => u.includes('/chat/events'))).toBe(false)
    expect(chat.queryByRole('button', { name: '전송 상태 확인' })).toBeNull()
    chat.unmount()

    // 3. KeeperHeader: Interrupt Turn IS available for Worker on Operator Keeper while Pause/Delete stay locked
    seenUrls.length = 0
    const activeTurnKeeper = makeRosterKeeper({
      keepalive_running: true,
      status: 'running',
      phase: 'running',
      paused: false,
      active_turn: { lane: 'chat_operation', started_at_unix: 1_700_000_000, interrupt_token: 'cbd9ed04-5dfa-434c-8cfb-8d6a759034e2' },
    })
    const workerHdr = render(
      html`<${KeeperHeader} keeper=${activeTurnKeeper} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`,
    )
    expect(workerHdr.queryByRole('button', { name: '일시정지' })).toBeNull()
    expect(workerHdr.queryByRole('button', { name: '삭제' })).toBeNull()
    const interruptBtn = workerHdr.getByRole('button', { name: '현재 턴 중단' })
    fireEvent.click(interruptBtn)
    await waitFor(() => {
      expect(seenUrls.some((u) => u.includes('/api/v1/keepers/turn/interrupt'))).toBe(true)
    })
    workerHdr.unmount()

    // Idle booted keeper under Worker exposes Interrupt Turn in overflow menu without Delete
    const idleHdr = render(
      html`<${KeeperHeader} keeper=${makeRosterKeeper()} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`,
    )
    fireEvent.click(idleHdr.getByTestId('keeper-actions-menu'))
    expect(idleHdr.getByTestId('keeper-actions-popover').textContent).toContain('현재 턴 중단')
    expect(idleHdr.getByTestId('keeper-actions-popover').textContent).not.toContain('삭제')
    idleHdr.unmount()

    // Player cannot see Interrupt Turn
    authSession.value = makePlayerSession()
    const playerHdr = render(
      html`<${KeeperHeader} keeper=${activeTurnKeeper} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`,
    )
    expect(playerHdr.queryByRole('button', { name: '현재 턴 중단' })).toBeNull()
    playerHdr.unmount()
  })
})

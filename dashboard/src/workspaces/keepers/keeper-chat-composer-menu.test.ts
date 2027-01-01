// @vitest-environment jsdom

import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { keeperRosterSources } from '../../core/observer'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { ok } from '../../lib/result'
import { keeperPath } from '../../routes/paths'
import { currentRoute, navigate, resetRouterForTests, routeAddress } from '../../routes/router'
import { pendingApprovals, resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { keeperRosterRows } from '../../test-support/keeper-rows'
import { describeLiveTurn, type LiveTurn } from './chat-live-turn'
import { folderChangesKey, loadWorkFolders, workFoldersKey } from './keeper-changed-files-api'
import { KEEPER_CHAT_INPUT_LABEL, KeeperChatComposer } from './keeper-chat-composer'
import {
  detectComposerTrigger,
  parseSteerSlashCommand,
  replaceComposerToken,
} from './keeper-chat-composer-menu'
import { keeperChatDraft, type KeeperChatDraft } from './keeper-chat-draft'
import { KeeperChatTab } from './keeper-chat-tab'
import type { KeeperListing } from './keeper-roster-read'

const ADMIN = makeSignedInSession({ role: 'admin', accountId: 'admin-1' })
const WORKER = makeSignedInSession({ role: 'worker', accountId: 'worker-1' })
const TURN_UUID = '11111111-2222-4333-8444-555555555555'

const [runningKeeper, pausedKeeper, activeTurnKeeperBase] = keeperRosterRows([
  { name: 'scout', phase: 'running', paused: false, keepalive_running: true, ownership: { kind: 'operator' } },
  { name: 'dreamer', phase: 'paused', paused: true, keepalive_running: false, ownership: { kind: 'operator' } },
  { name: 'runner', phase: 'running', paused: false, keepalive_running: true, ownership: { kind: 'operator' } },
])
const activeTurnKeeper = {
  ...activeTurnKeeperBase!,
  active_turn: {
    lane: 'chat_operation' as const,
    interrupt_token: TURN_UUID,
    started_at_unix: 1700000000,
  },
}

const IDLE_TURN: LiveTurn = describeLiveTurn({
  read: undefined,
  row: undefined,
  confirmed: null,
  activeTurn: null,
  previews: [],
  invalidatedRows: undefined,
  isConnected: false,
})

function renderComposer(opts: {
  readonly keeper?: typeof runningKeeper
  readonly draft?: KeeperChatDraft
  readonly onSubmit?: (intent: 'queue' | 'steer') => Promise<void>
  readonly onOpenBtw?: () => void
  readonly onToggleDebug?: () => void
  readonly onMutated?: () => void
} = {}) {
  const keeper = opts.keeper ?? runningKeeper!
  const draft = opts.draft ?? keeperChatDraft(null)
  const onSubmit = opts.onSubmit ?? vi.fn(async () => {})
  const onOpenBtw = opts.onOpenBtw ?? vi.fn()
  const onToggleDebug = opts.onToggleDebug ?? vi.fn()
  const onMutated = opts.onMutated ?? vi.fn()
  const inputRef = { current: null as HTMLTextAreaElement | null }
  const approvalsRef = { current: null }
  const view = render(html`
    <${KeeperChatComposer}
      latest=${null}
      keeper=${keeper}
      draft=${draft}
      draftScope=${null}
      turn=${IDLE_TURN}
      isQueueing=${false}
      inputRef=${inputRef}
      approvalsRef=${approvalsRef}
      onSubmit=${onSubmit}
      onOpenBtw=${onOpenBtw}
      onToggleDebug=${onToggleDebug}
      onMutated=${onMutated}
    />
  `)
  const textarea = screen.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
  return { view, textarea, draft, onSubmit, onOpenBtw, onToggleDebug, onMutated }
}

describe('KeeperChatComposer `/` slash & `@` mention menu', () => {
  beforeEach(() => {
    bumpSessionEpoch()
    resourceCache.clearAll()
    resetShellStateForTests()
    resetAuthStateForTests()
    resetRouterForTests(keeperPath('scout', 'chat'))
    authSession.value = ADMIN
    vi.stubGlobal('matchMedia', (query: string) => ({ matches: query === '(pointer: fine)' }))
  })

  afterEach(() => {
    cleanup()
    resourceCache.clearAll()
    resetShellStateForTests()
    resetAuthStateForTests()
    resetRouterForTests()
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
  })

  it('enforces trigger boundaries: / only at index 0, @ at start or whitespace, never during IME', () => {
    expect(detectComposerTrigger('/', 1, false)).toEqual({ trigger: '/', query: '', start: 0, end: 1 })
    expect(detectComposerTrigger('/bt', 3, false)).toEqual({ trigger: '/', query: 'bt', start: 0, end: 3 })
    expect(detectComposerTrigger('src/foo/bar', 11, false)).toBeNull()
    expect(detectComposerTrigger('check /btw', 10, false)).toBeNull()
    expect(detectComposerTrigger(' /btw', 5, false)).toBeNull()

    expect(detectComposerTrigger('@sc', 3, false)).toEqual({ trigger: '@', query: 'sc', start: 0, end: 3 })
    expect(detectComposerTrigger('check @src/app', 14, false)).toEqual({ trigger: '@', query: 'src/app', start: 6, end: 14 })
    expect(detectComposerTrigger('user@example.com', 16, false)).toBeNull()

    // IME composing suppresses all triggers
    expect(detectComposerTrigger('/승', 2, true)).toBeNull()
    expect(detectComposerTrigger('@산', 2, true)).toBeNull()

    expect(parseSteerSlashCommand('/steer 지금 멈춰')).toEqual({ body: '지금 멈춰' })
    expect(parseSteerSlashCommand('/steer')).toEqual({ body: '' })
    expect(parseSteerSlashCommand('hello')).toBeNull()

    expect(replaceComposerToken('see @sc now', { trigger: '@', query: 'sc', start: 4, end: 7 }, '@scout'))
      .toEqual({ nextText: 'see @scout now', nextCursor: 11 })
  })

  it('shows only real slash commands (no /compact), gates lifecycle commands by RBAC & state, and handles /btw, /steer, /clear, /files, /memory, /debug', async () => {
    pendingApprovals.value = [{
      approvalId: 'ap-1',
      keeper: 'scout',
      toolCallId: 'tc-1',
      tool: 'git_push',
      args: '{}',
      question: 'Allow?',
      because: 'guard',
      askedAt: 1700000000,
      timeoutSec: 600,
      workspaceId: 'default',
      pushedToOperator: null,
      viewerCanAnswer: true,
      revision: 'rev-1',
    }]

    const { textarea, draft, onSubmit, onOpenBtw, onToggleDebug } = renderComposer()
    fireEvent.input(textarea, { target: { value: '/' } })

    const menu = screen.getByTestId('keeper-composer-menu')
    expect(menu.textContent).toContain('/btw')
    expect(menu.textContent).toContain('/steer')
    expect(menu.textContent).toContain('/승인')
    expect(menu.textContent).toContain('1건')
    expect(menu.textContent).toContain('/거절')
    expect(menu.textContent).toContain('/pause')
    expect(menu.textContent).toContain('/files')
    expect(menu.textContent).toContain('/memory')
    expect(menu.textContent).toContain('/debug')
    expect(menu.textContent).toContain('/clear')
    expect(menu.textContent).toContain('서버 대화 기록 유지')
    // Must NEVER expose fake /compact or ineligible /resume, /interrupt
    expect(menu.textContent).not.toContain('/compact')
    expect(menu.textContent).not.toContain('/resume')
    expect(menu.textContent).not.toContain('/interrupt')

    // /btw opens side-query and clears trigger
    fireEvent.click(screen.getByRole('option', { name: /\/btw/ }))
    expect(onOpenBtw).toHaveBeenCalledTimes(1)
    expect(draft.text.peek()).toBe('')

    // /debug toggles Debug Companion
    fireEvent.input(textarea, { target: { value: '/deb' } })
    fireEvent.keyDown(textarea, { key: 'Enter' })
    expect(onToggleDebug).toHaveBeenCalledTimes(1)

    // /files navigates to keeper files tab
    fireEvent.input(textarea, { target: { value: '/fil' } })
    fireEvent.keyDown(textarea, { key: 'Tab' })
    expect(routeAddress(currentRoute.peek())).toBe(keeperPath('scout', 'files'))

    // /memory navigates to keeper memory tab
    fireEvent.input(textarea, { target: { value: '/mem' } })
    fireEvent.keyDown(textarea, { key: 'Enter' })
    expect(routeAddress(currentRoute.peek())).toBe(keeperPath('scout', 'memory'))

    // /steer inserts prefix, then Enter strips prefix and calls onSubmit('steer')
    fireEvent.input(textarea, { target: { value: '/st' } })
    fireEvent.keyDown(textarea, { key: 'Enter' })
    expect(draft.text.peek()).toBe('/steer ')
    fireEvent.input(textarea, { target: { value: '/steer 테스트 먼저 실행해' } })
    fireEvent.keyDown(textarea, { key: 'Enter' })
    expect(draft.text.peek()).toBe('테스트 먼저 실행해')
    expect(onSubmit).toHaveBeenCalledWith('steer')

    // /clear clears local draft + problem + revokes attachment preview without any network call
    const revokeSpy = vi.spyOn(URL, 'revokeObjectURL').mockImplementation(() => {})
    draft.problem.value = 'old error'
    draft.attachments.value = [{
      localId: 'att-1',
      file: null,
      filename: 'shot.png',
      mimeType: 'image/png',
      kind: 'image',
      bytes: 12,
      width: null,
      height: null,
      previewUrl: 'blob:local-shot',
      status: 'ready',
      error: null,
      ref: null,
    }]
    fireEvent.input(textarea, { target: { value: '/cl' } })
    fireEvent.keyDown(textarea, { key: 'Enter' })
    expect(draft.text.peek()).toBe('')
    expect(draft.problem.peek()).toBeNull()
    expect(draft.attachments.peek()).toEqual([])
    expect(revokeSpy).toHaveBeenCalledWith('blob:local-shot')
    await act(async () => { await Promise.resolve() })
    expect(document.activeElement).toBe(textarea)
    expect(textarea.selectionStart).toBe(0)
  })

  it('executes real /resume and /interrupt commands and hides /pause for workers', async () => {
    const requests: { readonly path: string; readonly body: unknown }[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), window.location.origin)
      if (url.pathname === '/graphql') {
        return Response.json({
          data: {
            dashboardShell: {
              paths: {
                effectiveBasePath: '/srv/masc',
                effectiveMascRoot: '/srv/masc/.masc',
              },
            },
          },
        })
      }
      if (url.pathname === '/api/v1/keepers/dreamer/directive') {
        const body = JSON.parse(String(init?.body ?? '{}'))
        requests.push({ path: url.pathname, body })
        return Response.json({
          ok: true,
          action: 'resume',
          name: 'dreamer',
          committed: true,
          operation: 'resume_owner',
          commit_status: 'committed',
          projection: 'running',
          receipt: {
            operation: 'resume_owner',
            keeper_name: 'dreamer',
            operator_operation_id: body.operator_operation_id,
            expected_trace_id: 'trace-1',
            requested_at: 1700000000,
          },
        })
      }
      if (url.pathname === '/api/v1/keepers/turn/interrupt') {
        const body = JSON.parse(String(init?.body ?? '{}'))
        requests.push({ path: url.pathname, body })
        return Response.json({
          keeper_name: 'runner',
          actor: 'admin-1',
          interrupt_token: TURN_UUID,
          chat_control_token: 'ctrl-1',
          signalled: true,
        })
      }
      return Response.json({})
    }))

    // Paused keeper offers /resume (not /pause)
    const paused = renderComposer({ keeper: pausedKeeper })
    fireEvent.input(paused.textarea, { target: { value: '/' } })
    expect(screen.getByTestId('keeper-composer-menu').textContent).toContain('/resume')
    expect(screen.getByTestId('keeper-composer-menu').textContent).not.toContain('/pause')
    await act(async () => {
      fireEvent.click(screen.getByRole('option', { name: /\/resume/ }))
    })
    await waitFor(() => expect(requests.some((r) => r.path === '/api/v1/keepers/dreamer/directive')).toBe(true))
    expect(paused.onMutated).toHaveBeenCalled()
    expect(shellToasts.value.some((t) => t.message.includes('dreamer 재개'))).toBe(true)
    cleanup()

    // Active turn keeper offers /interrupt
    const active = renderComposer({ keeper: activeTurnKeeper })
    fireEvent.input(active.textarea, { target: { value: '/int' } })
    await act(async () => {
      fireEvent.keyDown(active.textarea, { key: 'Enter' })
    })
    await waitFor(() => expect(requests.some((r) => r.path === '/api/v1/keepers/turn/interrupt')).toBe(true))
    expect(requests.find((r) => r.path === '/api/v1/keepers/turn/interrupt')?.body).toEqual({
      name: 'runner',
      interrupt_token: TURN_UUID,
    })
    cleanup()

    // Worker session must NOT see /pause on running operator keeper
    authSession.value = WORKER
    const workerView = renderComposer({ keeper: runningKeeper })
    fireEvent.input(workerView.textarea, { target: { value: '/' } })
    expect(screen.getByTestId('keeper-composer-menu').textContent).not.toContain('/pause')
  })

  it('loads @ Keepers and Changed Files lazily for authorized admin and blocks git fetches for workers', async () => {
    const listing: KeeperListing = {
      rows: [runningKeeper!, pausedKeeper!],
      observerInstance: 'obs-1',
      hasCandleProjection: false,
      readOrder: 1,
    }
    await resourceCache.fetch<KeeperListing>(keeperRosterSources.listing, async () => ok(listing))

    const gitUrls: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(String(input), window.location.origin)
      gitUrls.push(`${url.pathname}${url.search}`)
      if (url.pathname === '/api/v1/git/checkouts') {
        return Response.json({
          folders: [{ path: '', state: 'branch', branch: 'main', worked_at_ms: null }],
          complete: true,
        })
      }
      if (url.pathname === '/api/v1/git/changes') {
        return Response.json({
          root: '',
          uncommitted: {
            files: [{ path: 'src/shell/command-palette.ts', change: 'modified' }],
            total: 1,
            withheld: 0,
          },
          committed: { kind: 'since_unknown' },
        })
      }
      return Response.json({})
    }))

    // Worker cannot read operator keeper private files -> 0 git fetches on `@`
    authSession.value = WORKER
    const workerView = renderComposer({ keeper: runningKeeper })
    fireEvent.input(workerView.textarea, { target: { value: '@' } })
    await act(async () => { await Promise.resolve() })
    expect(gitUrls).toEqual([])
    expect(screen.getByTestId('keeper-composer-menu').textContent).toContain('@scout')
    cleanup()

    // Admin lazily fetches checkouts -> changes on first `@` open and inserts file mention
    authSession.value = ADMIN
    const adminView = renderComposer({ keeper: runningKeeper })
    expect(gitUrls).toEqual([])
    fireEvent.input(adminView.textarea, { target: { value: '확인 @' } })
    await waitFor(() => {
      expect(screen.getByTestId('keeper-composer-menu').textContent).toContain('@src/shell/command-palette.ts')
    })
    fireEvent.click(screen.getByRole('option', { name: /@src\/shell\/command-palette\.ts/ }))
    expect(adminView.draft.text.peek()).toBe('확인 @src/shell/command-palette.ts ')
  })

  it('preserves Escape focus contract (close menu without blur, then blur when closed) and ignores IME composition', () => {
    const { textarea } = renderComposer()
    textarea.focus()
    expect(document.activeElement).toBe(textarea)

    // IME composition must not open menu or commit
    fireEvent.compositionStart(textarea)
    fireEvent.input(textarea, { target: { value: '/승' } })
    expect(screen.queryByTestId('keeper-composer-menu')).toBeNull()
    fireEvent.keyDown(textarea, { key: 'Enter', isComposing: true })
    fireEvent.compositionEnd(textarea, { target: { value: '/승' } })
    expect(screen.getByTestId('keeper-composer-menu')).not.toBeNull()

    // ArrowDown tracks aria-activedescendant
    const firstId = textarea.getAttribute('aria-activedescendant')
    expect(firstId).toBeTruthy()
    fireEvent.keyDown(textarea, { key: 'ArrowDown' })
    expect(textarea.getAttribute('aria-activedescendant')).toBeTruthy()

    // First Escape closes menu WITHOUT blurring textarea
    fireEvent.keyDown(textarea, { key: 'Escape' })
    expect(screen.queryByTestId('keeper-composer-menu')).toBeNull()
    expect(document.activeElement).toBe(textarea)

    // Second Escape (menu closed) blurs textarea
    fireEvent.keyDown(textarea, { key: 'Escape' })
    expect(document.activeElement).toBe(document.body)

    // Starting IME composition while menu is already open closes menu immediately
    textarea.focus()
    fireEvent.input(textarea, { target: { value: '/' } })
    expect(screen.getByTestId('keeper-composer-menu')).not.toBeNull()
    fireEvent.compositionStart(textarea)
    expect(screen.queryByTestId('keeper-composer-menu')).toBeNull()
    fireEvent.compositionEnd(textarea, { target: { value: '/' } })
    expect(screen.getByTestId('keeper-composer-menu')).not.toBeNull()
  })

  it('offers the next folders on demand and inserts a file beyond the first group', async () => {
    let worked = 100
    const folders = Array.from({ length: 10 }, (_, i) => ({
      path: 'work' + i, state: 'branch', branch: 'main', worked_at_ms: null,
    }))
    const read: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(String(input), window.location.origin)
      if (url.pathname === '/api/v1/git/checkouts') return Response.json({
        folders: folders.map(folder => ({ ...folder, worked_at_ms: worked })), complete: true,
      })
      if (url.pathname === '/api/v1/git/changes') {
        const root = url.searchParams.get('path')
        if (!root) throw new Error('missing checkout')
        read.push(root)
        const files = root === 'work9' ? [{ path: 'work9/late.ml', change: 'added' }] : []
        return Response.json({
          root,
          uncommitted: { files, total: files.length, withheld: 0 },
          committed: { kind: 'since_fork', default_branch: 'main', fork: 'abc', changes: { files: [], total: 0, withheld: 0 } },
        })
      }
      return Response.json({})
    }))
    const { textarea, draft, onSubmit } = renderComposer()
    fireEvent.input(textarea, { target: { value: '참고 @late' } })
    const more = await screen.findByRole('button', { name: '다음 2개 폴더 읽기' })
    expect(new Set(read)).toEqual(new Set(folders.slice(0, 8).map(folder => folder.path)))
    expect(screen.getByText(/작업 폴더 8\/10개 확인/)).toBeTruthy()
    expect(screen.queryByRole('option', { name: /late\.ml/ })).toBeNull()
    fireEvent.click(more)
    const late = { name: /@work9\/late\.ml/ }
    await screen.findByRole('option', late)
    expect(read.slice(8).sort()).toEqual(['work8', 'work9'])
    expect(document.activeElement).toBe(textarea)
    expect(screen.queryByRole('button', { name: /다음 .*폴더 읽기/ })).toBeNull()
    act(() => { resourceCache.invalidateKey(workFoldersKey('scout')) })
    expect(await screen.findByText(/이전 조회의 작업 폴더/)).toBeTruthy()
    expect(screen.queryByRole('option', late)).toBeNull()
    worked++
    await act(async () => { await loadWorkFolders('scout', 'manual') })
    expect(await screen.findByRole('option', late)).toBeTruthy()
    expect(read).toHaveLength(10)
    expect(screen.queryByRole('button', { name: /다음 .*폴더 읽기/ })).toBeNull()

    folders[9]!.branch = 'next'
    await act(async () => { await loadWorkFolders('scout', 'manual') })
    const again = await screen.findByRole('button', { name: '다음 2개 폴더 읽기' })
    expect(screen.queryByRole('option', late)).toBeNull()
    fireEvent.click(again)
    fireEvent.click(await screen.findByRole('option', late))
    expect(read.slice(10)).toEqual(['work9'])
    expect(draft.text.peek()).toBe('참고 @work9/late.ml ')
    expect(onSubmit).not.toHaveBeenCalled()
  })

  it('reports incomplete file coverage without losing selectable paths or disclosing it to a worker', async () => {
    const listing: KeeperListing = {
      rows: [runningKeeper!], observerInstance: 'obs-1', hasCandleProjection: false, readOrder: 1,
    }
    await resourceCache.fetch<KeeperListing>(keeperRosterSources.listing, async () => ok(listing))
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(String(input), window.location.origin)
      if (url.pathname === '/api/v1/git/checkouts') {
        return Response.json({ folders: [{ path: '', state: 'branch', branch: 'main', worked_at_ms: null }], complete: false })
      }
      return Response.json({
        root: '',
        uncommitted: { files: [{ path: 'kept.ts', change: 'deleted' }, { path: 'kept.ts', change: 'new' }], total: 7, withheld: 2 },
        committed: { kind: 'fork_not_fetched', default_branch: 'main' },
      })
    }))
    const { textarea } = renderComposer()
    fireEvent.input(textarea, { target: { value: '@kept' } })
    const item = await screen.findByRole('option', { name: /kept\.ts/ })
    expect(item.textContent).toContain('삭제됨')
    expect(item.textContent).toContain('새 파일')
    const info = document.getElementById(textarea.getAttribute('aria-describedby') ?? '')
    expect(info?.textContent).toContain('일부 폴더')
    expect(info?.textContent).toContain('일부 파일')
    expect(info?.textContent).toContain('숨겨진')
    expect(info?.textContent).toContain('커밋 범위 미확인')
    fireEvent.input(textarea, { target: { value: '@' } })
    act(() => { resourceCache.invalidateKey(keeperRosterSources.listing) })
    expect(await screen.findByText(/이전 Keeper 명단/)).toBeTruthy()
    expect(screen.getByRole('option', { name: /@scout/ })).toBeTruthy()
    expect(screen.getByRole('option', { name: /kept\.ts/ })).toBeTruthy()
    act(() => { authSession.value = WORKER })
    await waitFor(() => expect(screen.queryByRole('option', { name: /kept\.ts/ })).toBeNull())
    expect(screen.queryByText(/커밋 범위 미확인/)).toBeNull()
    expect(screen.queryByText(/일부 폴더/)).toBeNull()
  })

  it('keeps a mismatched checkout out of @ suggestions and retries on reopen', async () => {
    let reads = 0
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(String(input), window.location.origin)
      if (url.pathname === '/api/v1/git/checkouts') {
        return Response.json({ folders: [{ path: '', state: 'branch', branch: 'main', worked_at_ms: null }], complete: true })
      }
      if (url.pathname === '/api/v1/git/changes') {
        reads += 1
        const path = reads === 1 ? 'other/deferred.ml' : 'correct.ml'
        return Response.json({
          root: reads === 1 ? 'other' : '',
          uncommitted: { files: [{ path, change: 'modified' }], total: 1, withheld: 0 },
          committed: { kind: 'since_unknown' },
        })
      }
      return Response.json({})
    }))
    const { textarea, draft } = renderComposer({ keeper: runningKeeper })
    fireEvent.input(textarea, { target: { value: '@' } })
    const key = folderChangesKey(runningKeeper!.name, { path: '', head: { kind: 'branch', name: 'main' }, workedAtMs: null })
    await waitFor(() => expect(resourceCache.peek(key)?.kind).toBe('failed'))
    expect(screen.getByTestId('keeper-composer-menu').textContent).not.toContain('other/deferred.ml')
    expect(await screen.findByText(/1개를 읽지 못했습니다/)).toBeTruthy()
    fireEvent.keyDown(textarea, { key: 'Escape' })
    fireEvent.input(textarea, { target: { value: '@correct' } })
    const file = await screen.findByRole('option', { name: /@correct\.ml/ })
    fireEvent.click(file)
    expect(draft.text.peek()).toBe('@correct.ml ')
    expect(reads).toBe(2)
  })

  it('reloads folder changes on reopening @ if @ was closed while checkouts was in-flight', async () => {
    let resolveCheckouts!: (res: Response) => void
    const checkoutsPending = new Promise<Response>((resolve) => { resolveCheckouts = resolve })
    let changesCalls = 0
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(String(input), window.location.origin)
      if (url.pathname === '/api/v1/git/checkouts') return checkoutsPending
      if (url.pathname === '/api/v1/git/changes') {
        changesCalls += 1
        return Response.json({
          root: '',
          uncommitted: {
            files: [{ path: 'src/shell/command-palette-mru.ts', change: 'added' }],
            total: 1,
            withheld: 0,
          },
          committed: { kind: 'since_unknown' },
        })
      }
      return Response.json({})
    }))

    const { textarea } = renderComposer({ keeper: runningKeeper })
    // Open `@` -> starts checkouts fetch
    fireEvent.input(textarea, { target: { value: '@' } })
    expect(screen.getByTestId('keeper-composer-menu')).not.toBeNull()

    // Close `@` via Escape BEFORE checkouts resolves
    fireEvent.keyDown(textarea, { key: 'Escape' })
    expect(screen.queryByTestId('keeper-composer-menu')).toBeNull()

    // Now resolve checkouts while menu is closed
    await act(async () => {
      resolveCheckouts(Response.json({
        folders: [{ path: '', state: 'branch', branch: 'main', worked_at_ms: null }],
        complete: true,
      }))
      await Promise.resolve()
    })
    expect(changesCalls).toBe(0)

    // Reopen `@` -> must dispatch loadFolderChanges and surface the changed file
    fireEvent.input(textarea, { target: { value: '@src' } })
    await waitFor(() => {
      expect(screen.getByTestId('keeper-composer-menu').textContent).toContain('@src/shell/command-palette-mru.ts')
    })
    expect(changesCalls).toBe(1)
  })

  it('opens Debug Companion on ?panel=debug in KeeperChatTab and strips only panel while keeping chatPicture', async () => {
    vi.stubGlobal('fetch', vi.fn(async () => Response.json({ messages: [], rows: [], has_more: false, next_cursor: null })))
    navigate(`${keeperPath('scout', 'chat')}?panel=debug&chatPicture=ink`)

    const { container } = render(
      html`<${KeeperChatTab} keeper=${runningKeeper!} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
    )

    await waitFor(() => {
      expect(container.querySelector('.kp-chat-shell')?.getAttribute('data-companion-open')).toBe('true')
    })
    expect(currentRoute.peek().query).toEqual({ chatPicture: 'ink' })
  })

  it('never fires /승인 on partial /app or when trailing text exists, and submits only on exact /승인 + Enter', () => {
    const { textarea, draft, onSubmit } = renderComposer({ keeper: runningKeeper })

    // Partial English alias `/app` + Enter inserts `/승인 ` instead of firing approval
    fireEvent.input(textarea, { target: { value: '/app' } })
    fireEvent.keyDown(textarea, { key: 'Enter' })
    expect(onSubmit).not.toHaveBeenCalled()
    expect(draft.text.peek()).toBe('/승인 ')

    // Trailing text `/승인 하지 마` with caret right after `/승인` preserves trailing text and never submits
    fireEvent.input(textarea, { target: { value: '/승인 하지 마' } })
    textarea.setSelectionRange(3, 3)
    fireEvent.select(textarea)
    expect(screen.getByTestId('keeper-composer-menu')).not.toBeNull()
    fireEvent.keyDown(textarea, { key: 'Enter' })
    expect(onSubmit).not.toHaveBeenCalled()
    expect(draft.text.peek()).toBe('/승인 하지 마')

    // Exact `/승인` (entire draft, no trailing text) + Enter submits immediately
    fireEvent.input(textarea, { target: { value: '/승인' } })
    textarea.setSelectionRange(3, 3)
    fireEvent.select(textarea)
    fireEvent.keyDown(textarea, { key: 'Enter' })
    expect(onSubmit).toHaveBeenCalledTimes(1)
    expect(onSubmit).toHaveBeenCalledWith('queue')
  })
})

// @vitest-environment jsdom
import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import {
  activeWorkspaceId, authSession, currentSessionEpoch, resetAuthStateForTests, selectWorkspace,
} from '../../core/auth'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { isKeeperMemoryInternalsGqlUrl, keeperMemoryInternalsFromLegacy } from '../../test-support/keeper-memory-graphql'
import { KeeperCheckpointActions } from './checkpoint-actions'
import { KeeperDebugCompanion } from './keeper-debug-companion'
import type { CheckpointInventoryData, KeeperOwnership } from './types'

const keeper = 'maple'
const trace = 'trace-maple'
const operator: KeeperOwnership = { kind: 'operator' }
const inventory: CheckpointInventoryData = {
  keeper, trace_id: trace, current_status: 'available', current_error: null,
  current: { snapshot_id: 'head.json', message_count: 27, created_at: 1, latest_preview: null },
  history: [], unreadable_history: 0,
}
const report = {
  messages_before: 27, messages_after: 23, messages_dropped_at_structural_break: 4,
  bytes_before: 9300, bytes_after: 2048, bytes_removed: 7252,
  reasoning_blocks_stripped: 1, tool_results_cleared: 2,
}
const preview = {
  ok: true, schema: 'masc.keeper_checkpoint_purge.v1', keeper, trace_id: trace,
  action: 'preview_purge', apply_allowed: true, applied: false, backup_path: null,
  report, history_count: 2, warnings: [], preview_id: 'a'.repeat(64),
}
const receipt = {
  ...preview, action: 'apply_previewed_purge', applied: true, preview_id: null,
  backup_path: '/artifacts/checkpoint-purge-backups/backup', warnings: ['archive entry kept'],
}
const json = (value: unknown, status = 200) => new Response(JSON.stringify(value), {
  status, headers: { 'Content-Type': 'application/json' },
})

function serve(...responses: readonly (Response | Promise<Response> | (() => Response | Promise<Response>))[]) {
  const posts: unknown[] = []
  const reads = vi.fn()
  const fetcher: typeof fetch = async (input, init) => {
    const url = String(input)
    if (url.endsWith(`/api/v1/keepers/${keeper}/checkpoints`)) {
      if (init?.method === 'POST') {
        posts.push(JSON.parse(String(init.body)))
        const response = responses[posts.length - 1]
        return typeof response === 'function' ? response() : response ?? json({ error: 'unexpected request' }, 500)
      }
      reads()
      return json({ ...inventory, history_errors: [] })
    }
    if (isKeeperMemoryInternalsGqlUrl(url)) return json(keeperMemoryInternalsFromLegacy({}, keeper))
    return json({ keeper, entries: [], turns: [], count: 0, skipped_rows: 0 })
  }
  vi.stubGlobal('fetch', fetcher)
  return { posts, reads }
}

const refresh = vi.fn()
const clear = vi.fn(async () => undefined)
const reset = vi.fn(async () => undefined)
function actions(data: CheckpointInventoryData | null = inventory, ownership: KeeperOwnership = operator) {
  const workspace = activeWorkspaceId.peek()
  const epoch = currentSessionEpoch()
  return html`<${KeeperCheckpointActions} key=${JSON.stringify([workspace, epoch, data?.keeper])}
    keeper=${data?.keeper ?? keeper} epoch=${epoch} workspace=${workspace} inventory=${data}
    ownership=${ownership} clear=${clear} reset=${reset} refresh=${refresh} />`
}

const previewButton = () => screen.getByRole('button', { name: '정리 미리보기' })
const applyButton = () => screen.queryByRole('button', { name: '백업 후 청소' })
const confirmInput = () => screen.findByRole('textbox', { name: /정리할 Keeper 이름/ })

async function confirm() {
  fireEvent.click(previewButton())
  fireEvent.change(await confirmInput(), { target: { value: keeper } })
  fireEvent.click(screen.getByRole('button', { name: '백업 후 청소' }))
}

beforeEach(() => {
  resetAuthStateForTests()
  authSession.value = makeSignedInSession()
})
afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
  vi.clearAllMocks()
})

describe('checkpoint cleanup', () => {
  it('previews from Context, applies the reviewed id once and keeps the backup after the inventory refresh', async () => {
    const { posts, reads } = serve(json(preview), json(receipt))
    const onMutated = vi.fn()
    render(html`<${KeeperDebugCompanion} keeperName=${keeper} ownership=${operator}
      onClose=${vi.fn()} onInspect=${vi.fn()} onMutated=${onMutated} />`)
    fireEvent.click(screen.getByRole('tab', { name: '컨텍스트' }))
    await waitFor(() => expect(previewButton()).toHaveProperty('disabled', false))
    fireEvent.click(previewButton())
    const input = await confirmInput()
    expect(screen.getByText(/메시지 4개/)).toBeTruthy()
    expect(screen.getByText(/과거 이력은 백업으로 복구할 수 없습니다/)).toBeTruthy()
    fireEvent.change(input, { target: { value: 'other' } })
    expect(applyButton()).toHaveProperty('disabled', true)
    expect(posts).toEqual([{ action: 'preview_purge' }])
    fireEvent.change(input, { target: { value: keeper } })
    const apply = screen.getByRole('button', { name: '백업 후 청소' })
    fireEvent.click(apply)
    fireEvent.click(apply)
    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(1))
    await waitFor(() => expect(reads).toHaveBeenCalledTimes(2))
    expect(posts).toEqual([
      { action: 'preview_purge' },
      { action: 'apply_previewed_purge', preview_id: preview.preview_id },
    ])
    expect(screen.getByText(receipt.backup_path)).toBeTruthy()
    expect(screen.getByText('archive entry kept')).toBeTruthy()
    expect(applyButton()).toBeNull()
  })

  it('never offers the action to a personal Keeper owner, worker, unknown owner or shared reader', () => {
    const { posts } = serve()
    const view = render(actions(inventory, { kind: 'person', ownerAccountId: 'acct-admin-1' }))
    expect(screen.queryByRole('button', { name: '정리 미리보기' })).toBeNull()
    view.rerender(actions(inventory, { kind: 'unknown' }))
    expect(screen.queryByRole('button', { name: '정리 미리보기' })).toBeNull()
    for (const session of [makeSignedInSession({ role: 'worker' }), makeSignedInSession({ contentAccess: 'shared_read_only' })]) {
      act(() => { authSession.value = session })
      view.rerender(actions())
      expect(screen.queryByRole('button', { name: '정리 미리보기' })).toBeNull()
    }
    expect(posts).toHaveLength(0)
  })

  it('does not let a registered Keeper or a no-op preview become an apply request', async () => {
    const noChange = {
      ...report, messages_after: 27, messages_dropped_at_structural_break: 0,
      bytes_after: 9300, bytes_removed: 0, reasoning_blocks_stripped: 0, tool_results_cleared: 0,
    }
    const { posts } = serve(
      json({ ...preview, apply_allowed: false, preview_id: null }),
      json({ ...preview, report: noChange, history_count: 0, preview_id: null }),
    )
    render(actions())
    fireEvent.click(previewButton())
    expect(await screen.findByText(/Keeper를 완전히 멈추고/)).toBeTruthy()
    expect(applyButton()).toBeNull()
    fireEvent.click(screen.getByRole('button', { name: '다시 미리보기' }))
    expect(await screen.findByText('정리할 내용이 없습니다.')).toBeTruthy()
    expect(applyButton()).toBeNull()
    expect(posts).toEqual([{ action: 'preview_purge' }, { action: 'preview_purge' }])
  })

  it('shows the actual refusal when stopping the Keeper cannot fix a broken checkpoint', async () => {
    const detail = 'checkpoint purge refused: unreadable transcript'
    const { posts } = serve(json({ error: detail }, 409))
    render(actions())
    fireEvent.click(previewButton())
    expect((await screen.findByRole('alert')).textContent).toContain(detail)
    expect(applyButton()).toBeNull()
    expect(posts).toEqual([{ action: 'preview_purge' }])
  })

  it.each([
    { keeper: 'elm' }, { trace_id: 'other' }, { history_count: -1 },
    { preview_id: undefined }, { preview_id: 'bad' }, { applied: true },
    { report: { ...report, messages_dropped_at_structural_break: 0 } },
  ])('rejects a mismatched or incomplete preview %j', async (change) => {
    const { posts } = serve(json({ ...preview, ...change }))
    render(actions())
    fireEvent.click(previewButton())
    await screen.findByRole('alert')
    expect(applyButton()).toBeNull()
    expect(posts).toHaveLength(1)
    expect(refresh).not.toHaveBeenCalled()
  })

  it('invalidates confirmation on inventory refresh, cancellation and workspace switch', async () => {
    const { posts } = serve(json(preview), json(preview), json(preview))
    const view = render(actions())
    fireEvent.click(previewButton())
    fireEvent.change(await confirmInput(), { target: { value: keeper } })
    view.rerender(actions({ ...inventory }))
    expect(applyButton()).toBeNull()
    fireEvent.click(screen.getByRole('button', { name: '다시 미리보기' }))
    expect(await confirmInput()).toHaveProperty('value', '')
    fireEvent.click(screen.getByRole('button', { name: '취소' }))
    fireEvent.click(previewButton())
    await confirmInput()
    act(() => { selectWorkspace('other') })
    view.rerender(actions())
    expect(applyButton()).toBeNull()
    expect(posts).toEqual(Array.from({ length: 3 }, () => ({ action: 'preview_purge' })))
  })

  it.each([
    () => json({ error: 'source changed' }, 409),
    () => json({ ...receipt, backup_path: null }),
    () => json({ ...receipt, report: { ...report, tool_results_cleared: 1 } }),
    () => Promise.reject<Response>(new TypeError('network unavailable')),
  ])('discards the approval and reloads after a rejected or unconfirmed write', async (answer) => {
    const { posts } = serve(json(preview), answer)
    render(actions())
    await confirm()
    await screen.findByRole('alert')
    expect(refresh).toHaveBeenCalledWith(false)
    expect(screen.queryByText(receipt.backup_path)).toBeNull()
    expect(applyButton()).toBeNull()
    expect(posts).toHaveLength(2)
  })

  it('keeps a pending write and its receipt across a round trip to the trace tab', async () => {
    let finish: (value: Response) => void = () => undefined
    const pending = new Promise<Response>((resolve) => { finish = resolve })
    const { posts, reads } = serve(json(preview), pending)
    const onMutated = vi.fn()
    render(html`<${KeeperDebugCompanion} keeperName=${keeper} ownership=${operator}
      onClose=${vi.fn()} onInspect=${vi.fn()} onMutated=${onMutated} />`)
    const context = () => screen.getByRole('tab', { name: '컨텍스트' })
    fireEvent.click(context())
    await waitFor(() => expect(previewButton()).toHaveProperty('disabled', false))
    await confirm()
    await waitFor(() => expect(posts).toHaveLength(2))
    fireEvent.click(screen.getByRole('tab', { name: '실행 추적' }))
    fireEvent.click(context())
    await waitFor(() => expect(reads).toHaveBeenCalledTimes(2))
    expect(screen.queryByRole('button', { name: '정리 미리보기' })).toBeNull()
    finish(json(receipt))
    await waitFor(() => expect(onMutated).toHaveBeenCalledOnce())
    await waitFor(() => expect(reads).toHaveBeenCalledTimes(3))
    expect(screen.getByText(receipt.backup_path)).toBeTruthy()
    expect(screen.getByText('archive entry kept')).toBeTruthy()
  })

  it('ignores a late receipt after switching Keepers', async () => {
    let respond: (value: Response) => void = () => undefined
    const pending = new Promise<Response>((resolve) => { respond = resolve })
    const { posts } = serve(json(preview), pending)
    const view = render(actions())
    await confirm()
    await waitFor(() => expect(posts).toHaveLength(2))
    view.rerender(actions({ ...inventory, keeper: 'elm', trace_id: 'trace-elm' }))
    await act(async () => { respond(json(receipt)); await pending })
    expect(refresh).not.toHaveBeenCalled()
    expect(screen.queryByText(receipt.backup_path)).toBeNull()
  })

  it('keeps clear and reset separate and blocks an old confirmation after a revision change', async () => {
    const { posts } = serve()
    const view = render(actions())
    fireEvent.click(screen.getByRole('button', { name: 'Clear Context…' }))
    view.rerender(actions({ ...inventory, current: null, current_status: 'missing' }))
    expect(screen.getByRole('button', { name: 'Clear Context 실행 확인' }).matches(':disabled')).toBe(true)
    expect(clear).not.toHaveBeenCalled()
    fireEvent.click(screen.getByRole('button', { name: 'Reset Keeper…' }))
    fireEvent.click(screen.getByRole('button', { name: 'Reset Keeper 실행 확인' }))
    await waitFor(() => expect(reset).toHaveBeenCalledOnce())
    expect(posts).toHaveLength(0)
  })
})

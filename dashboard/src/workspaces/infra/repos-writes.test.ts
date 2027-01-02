// @vitest-environment happy-dom

import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { html } from '../../lib/html'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { observedFailed, observedValue, type ApiError } from '../../core'
import { currentRoute, navigate } from '../../routes/router'
import { groupWritesByFile } from './repos-model'
import { decodeRepoActivityData, repoActivityFailureText } from './repos-reads'
import { DiffLines, KeeperFilesSection } from './repos-writes'
import type { RepoActivityChange } from './types'

afterEach(cleanup)

const patch = ['--- a/lib/a.ml', '+++ b/lib/a.ml', '@@ -1 +1 @@', '-let x = 1', '+let x = "two"'].join('\n')

function lines(container: Element) {
  return Array.from(container.querySelectorAll<HTMLElement>('.rp-diff > span'))
}

describe('DiffLines', () => {
  it('lexes each line in the language of the file the patch changes, one row per line', async () => {
    const { container } = render(html`<${DiffLines} patch=${patch} path="lib/a.ml" maxLines=${10} fromFirstHunk />`)
    await waitFor(() => {
      expect(container.querySelector('.rp-diff .tok-str')?.textContent).toBe('"two"')
    })
    expect(lines(container).map((line) => [line.dataset['line'], line.textContent]))
      .toEqual([['hunk', '@@ -1 +1 @@'], ['del', '-let x = 1'], ['add', '+let x = "two"']])
    expect(lines(container)[1]?.querySelector('.tok-kw')?.textContent).toBe('let')
  })

  it('draws plain lines for a file no language owns and exposes keyboard-focusable diff pre', () => {
    const { container } = render(html`<${DiffLines} patch=${patch} path="Makefile" maxLines=${10} />`)
    expect(lines(container)).toHaveLength(5)
    expect(container.querySelector('.rp-diff [class^="tok-"]')).toBeNull()
    const pre = container.querySelector<HTMLPreElement>('pre.rp-diff')!
    expect(pre.tabIndex).toBe(0)
    expect(pre.getAttribute('aria-label')).toBe('Makefile 변경 내용')
  })
})

describe('repository-activity turn_ref decoding, causal waterfall deep-link, and 503 handling', () => {
  const baseRow = {
    at: 1_700_000_123,
    keeper: 'scout',
    turn: 2,
    task_id: 'task-1',
    location: { kind: 'repo', repo_id: 'repo-masc', path: 'lib/run.ml' },
    change: { kind: 'edit', before: 'a', after: 'b' },
    succeeded: true,
  }

  it('decodes additive nullable turn_ref strictly and tolerates omitted turn_ref', () => {
    const decoded = decodeRepoActivityData({
      incomplete: 0,
      unattributed: 0,
      changes: [
        { ...baseRow, turn_ref: 'trace-1#2' },
        { ...baseRow, turn_ref: null },
        { ...baseRow },
      ],
    })
    expect(decoded.changes.map((c) => c.turn_ref)).toEqual(['trace-1#2', null, null])
    expect(() => decodeRepoActivityData({
      incomplete: 0,
      unattributed: 0,
      changes: [{ ...baseRow, turn_ref: 42 }],
    })).toThrow(/turn_ref/)
  })

  it('renders causal waterfall deep-link only when turn_ref is present and Keeper is accessible', () => {
    const changes: readonly RepoActivityChange[] = [
      {
        at: 1_700_000_200,
        keeper: 'scout',
        turn: 2,
        turn_ref: 'trace-1#2',
        task_id: null,
        path: 'lib/run.ml',
        change: { kind: 'edit', before: 'a', after: 'b' },
        succeeded: true,
      },
      {
        at: 1_700_000_150,
        keeper: 'private-other',
        turn: 3,
        turn_ref: 'trace-9#3',
        task_id: null,
        path: 'lib/run.ml',
        change: { kind: 'edit', before: 'b', after: 'c' },
        succeeded: true,
      },
      {
        at: 1_700_000_100,
        keeper: 'scout',
        turn: 1,
        turn_ref: null,
        task_id: null,
        path: 'lib/run.ml',
        change: { kind: 'write', content: 'a' },
        succeeded: true,
      },
    ]
    const files = groupWritesByFile(changes, (w) => w.path)
    navigate('/settings/repos')

    const view = render(html`
      <${KeeperFilesSection}
        activity=${observedValue({ incomplete: 0, unattributed: 0, changes })}
        files=${files}
        patchOf=${() => patch}
        onInspect=${vi.fn()}
        onRetry=${vi.fn()}
        canOpenCausalWaterfall=${(keeper: string) => keeper === 'scout'}
      />
    `)

    fireEvent.click(view.container.querySelector('.rp-file-toggle')!)
    const links = view.getAllByTestId('repo-write-causal-link') as HTMLAnchorElement[]
    expect(links).toHaveLength(1)
    expect(links[0]!.textContent).toBe('인과 흐름 ↗')
    expect(links[0]!.getAttribute('aria-label')).toBe('scout trace-1#2 인과 흐름 열기')
    expect(links[0]!.getAttribute('href')).toBe('#/keepers/scout/chat?panel=debug&debugTab=causal&turnRef=trace-1%232')

    fireEvent.click(links[0]!)
    expect(currentRoute.peek().path).toBe('/keepers/scout/chat')
    expect(currentRoute.peek().query).toEqual({
      panel: 'debug',
      debugTab: 'causal',
      turnRef: 'trace-1#2',
    })
  })

  it('surfaces PR 1A HTTP 503 tool_call_store_unavailable honestly instead of rendering an empty activity list', () => {
    const err503: ApiError = {
      kind: 'server',
      status: 503,
      code: 'tool_call_store_unavailable',
      message: 'sqlite index rebuilding',
      retryable: true,
    }
    const onRetry = vi.fn()
    const view = render(html`
      <${KeeperFilesSection}
        activity=${observedFailed(err503)}
        files=${[]}
        patchOf=${() => patch}
        onInspect=${vi.fn()}
        onRetry=${onRetry}
      />
    `)

    const alert = view.getByRole('alert')
    expect(alert.textContent).toContain(repoActivityFailureText(err503))
    expect(view.container.textContent).not.toContain('최근 24시간 동안 Keeper가 이 저장소에 쓴 파일이 없습니다.')
    fireEvent.click(view.getByRole('button', { name: '다시 시도' }))
    expect(onRetry).toHaveBeenCalledTimes(1)
  })
})

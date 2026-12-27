// @vitest-environment jsdom

import { act, renderHook } from '@testing-library/react'
import { useLayoutEffect } from 'react'
import { expect, it, onTestFinished, vi } from 'vitest'
import { useWikiComparison } from './use-wiki-comparison'
import { computeMarkdownLineDiff } from './wiki-diff'
import type { WikiComparisonRequest } from './wiki-diff-worker'

it.each(['cancel', 'ignore'] as const)('observes superseded comparison commits with %s', mode => {
  const jobs: Array<() => void> = []
  vi.useFakeTimers({ toFake: ['requestAnimationFrame', 'cancelAnimationFrame'] })
  if (mode === 'ignore') vi.spyOn(globalThis, 'cancelAnimationFrame').mockImplementation(() => {})
  onTestFinished(() => {
    vi.restoreAllMocks()
    vi.useRealTimers()
    vi.unstubAllGlobals()
  })
  vi.stubGlobal('Worker', class {
    onmessage: ((event: { data: ReturnType<typeof computeMarkdownLineDiff> }) => void) | null = null
    postMessage(pair: WikiComparisonRequest) {
      jobs.push(() => this.onmessage?.({ data: computeMarkdownLineDiff(pair.server, pair.draft) }))
    }
    terminate() { this.onmessage = null }
  })
  function finishNext() {
    const finish = jobs.shift()
    if (!finish) throw new Error('expected a pending comparison')
    act(finish)
  }
  let commits = 0
  const { result, rerender, unmount } = renderHook((draft: string) => {
    const value = useWikiComparison('server', draft)
    useLayoutEffect(() => { commits++ })
    return value
  }, { initialProps: 'first' })
  finishNext()
  rerender('latest')
  const before = commits
  act(() => { vi.advanceTimersToNextFrame() })
  const staleCommits = commits - before
  expect(result.current.changes).toBeNull()
  expect(staleCommits).toBe(mode === 'cancel' ? 0 : 1)
  finishNext()
  act(() => { vi.advanceTimersToNextFrame() })
  expect(result.current.changes).toEqual(computeMarkdownLineDiff('server', 'latest'))
  console.log('WIKI_FRAME ' + JSON.stringify({ mode, staleCommits, pendingUntilLatest: true, matched: true }))
  unmount()
})

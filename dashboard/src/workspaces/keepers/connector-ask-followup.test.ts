import { act, cleanup, render } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import * as observer from '../../core/observer'
import { graphqlOperation } from '../../test-support/graphql-request'
import { html } from '../../lib/html'
import { AskFollowup } from './connector-ask-followup'

const { fetch } = globalThis

afterEach(() => {
  cleanup()
  vi.restoreAllMocks()
  globalThis.fetch = fetch
})

it('follows the answer until a turn completes with it', async () => {
  const listeners = new Set<(frame: observer.ObserverFrame) => void>()
  vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
    listeners.add(listener)
    return () => { listeners.delete(listener) }
  })
  let turn = { state: 'STARTED', at: 700, disposition: null as string | null }
  let reads = 0
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
    expect(graphqlOperation(String(input))).toBe('ConnectorAskFollowupQuery')
    reads += 1
    return Response.json({ data: { node: { __typename: 'KeeperAsk', id: 'studio/ask01', resolution: {
      __typename: 'KeeperAskAnswered', turn, toolResults: { succeeded: 0, failed: 0, unconfirmed: 0, latest: null },
    } } } })
  }) as typeof fetch
  const turnFinished = () => act(async () => {
    for (const listener of [...listeners]) {
      listener({ data: { type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic: 'keeper_turns' } } as observer.ObserverFrame)
    }
  })

  const view = render(html`<${AskFollowup} id="studio/ask01" />`)
  await view.findByText(/끝난 기록은 아직 없습니다/)
  // The answer stays in the queue after each of these, and another turn takes it.
  const unfinished: [string, RegExp][] = [
    ['CHECKPOINTED', /중간 저장하고 멈췄습니다/],
    ['INPUT_REQUIRED', /다른 입력을 기다리며 멈췄습니다/],
    ['FAILED', /실패했습니다/],
    ['RESTED', /런타임이 휴식 중이라/],
  ]
  for (const [disposition, text] of unfinished) {
    turn = { state: 'FINISHED', at: 760, disposition }
    await turnFinished()
    await view.findByText(text)
  }
  turn = { state: 'FINISHED', at: 790, disposition: 'COMPLETED' }
  await turnFinished()
  await view.findByText(/답을 받은 턴이 끝났습니다/)
  expect(reads).toBe(6)
  // Another Keeper's turn cannot change this one any more.
  await turnFinished()
  expect(reads).toBe(6)
})

// @vitest-environment jsdom

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { bumpSessionEpoch } from '../../core/auth'
import { acquireViewStream, releaseAllViewStreams } from '../../core/view-stream-slot'
import { setDocumentHidden } from '../../test-support/document-hidden'
import { chatFrame, chatResponse, runFinished, runStarted } from '../../test-support/keeper-run-frames'
import { streamKeeperChat } from './chat-stream'

const OPERATION = 'op-1'
const WHY = 'Keeper owner is not ready'

type Answer = (signal: AbortSignal) => Response

const head = () => chatFrame(runStarted({ operationId: OPERATION, state: 'Running', queuedCount: 0 }))
const said = (id: string, delta: string) => chatFrame({ type: 'TEXT_MESSAGE_CONTENT', delta }, id)
const end = () => chatFrame(runFinished())
/** The Keeper goes on writing after these words. */
const writing: Answer = (signal) => chatResponse([head(), said('1:0', 'The plan '), said('2:0', 'has ')], signal)
const unreachable: Answer = () => { throw new TypeError('Failed to fetch') }

/** Sends a message whose request is answered with the next of `answers` each time that it goes out. */
function ask(...answers: readonly Answer[]) {
  const requests: Record<string, unknown>[] = []
  const words: string[] = []
  const callbacks = {
    onAccepted: vi.fn(), onRefused: vi.fn(), onError: vi.fn(), onTextDelta: (delta: string) => { words.push(delta) },
  }
  const controller = new AbortController()
  const reply = streamKeeperChat({
    keeper: 'scout',
    message: 'Plan it',
    operationId: OPERATION,
    mode: { kind: 'queue' },
    signal: controller.signal,
    fetchImpl: async (_input, init) => {
      requests.push(JSON.parse(String(init?.body)))
      return (answers[requests.length - 1] ?? answers.at(-1)!)(init!.signal!)
    },
    callbacks,
  })
  return { requests, words, callbacks, controller, reply }
}

/** Hides the tab once the Keeper has begun to answer. */
async function hideWhileWriting({ words }: ReturnType<typeof ask>) {
  await vi.waitFor(() => expect(words).toEqual(['The plan ', 'has ']))
  setDocumentHidden(true)
  await settled()
}
const settled = () => new Promise((resolve) => setTimeout(resolve, 20))

beforeEach(() => {
  bumpSessionEpoch()
  setDocumentHidden(false)
})

afterEach(() => {
  vi.useRealTimers()
  releaseAllViewStreams()
  setDocumentHidden(false)
})

describe('a reply whose tab is hidden', () => {
  it('goes on from where it stopped once the tab is shown', async () => {
    const asked = ask(writing, () => chatResponse([
      head(), said('2:0', 'has '), said('2:1', 'three '), said('3:0', 'steps'), end(),
    ]))
    await hideWhileWriting(asked)
    expect(asked.requests).toHaveLength(1)
    setDocumentHidden(false)
    expect(await asked.reply).toEqual({ terminal: true, error: null })
    expect(asked.words).toEqual(['The plan ', 'has ', 'three ', 'steps'])
    expect(asked.requests[1]).toEqual({ ...asked.requests[0], since_seq: 2 })
    expect(asked.callbacks.onAccepted).toHaveBeenCalledTimes(1)
  })

  it('is read from its beginning when the Keeper had not begun', async () => {
    const asked = ask((signal) => chatResponse([head()], signal), () => chatResponse([head(), said('1:0', 'Done'), end()]))
    await vi.waitFor(() => expect(asked.callbacks.onAccepted).toHaveBeenCalled())
    setDocumentHidden(true)
    setDocumentHidden(false)
    await asked.reply
    expect(asked.words).toEqual(['Done'])
    expect(asked.requests[1]).toEqual(asked.requests[0])
  })

  it('is asked for again while the server does not answer', async () => {
    const asked = ask(
      writing, unreachable, () => Response.json({ error: WHY }, { status: 503 }),
      () => chatResponse([head(), said('3:0', 'three steps'), end()]),
    )
    await hideWhileWriting(asked)
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    setDocumentHidden(false)
    await vi.waitFor(async () => {
      await vi.advanceTimersByTimeAsync(1_000)
      expect(asked.words).toEqual(['The plan ', 'has ', 'three steps'])
    }, { timeout: 5_000 })
    expect(await asked.reply).toEqual({ terminal: true, error: null })
  })

  it('stops asking when the server stays away', async () => {
    const asked = ask(writing, unreachable)
    await hideWhileWriting(asked)
    let outcome: unknown = null
    void asked.reply.then((ended) => { outcome = ended })
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    setDocumentHidden(false)
    await vi.waitFor(async () => {
      await vi.advanceTimersByTimeAsync(10_000)
      expect(outcome).toEqual({ terminal: false, error: 'Failed to fetch' })
    }, { timeout: 5_000 })
  })

  it.each<[string, Answer]>([
    ['is answered with an error', () => Response.json({ error: WHY }, { status: 409 })],
    ['opens with a run error', () => chatResponse([chatFrame({ type: 'RUN_ERROR', message: WHY, code: 'owner_unavailable' })])],
  ])('is not reported as failed when asking again %s', async (_how, refuse) => {
    const asked = ask(writing, refuse)
    await hideWhileWriting(asked)
    setDocumentHidden(false)
    expect(await asked.reply).toEqual({ terminal: false, error: WHY })
    expect(asked.callbacks.onError).not.toHaveBeenCalled()
    expect(asked.callbacks.onRefused).not.toHaveBeenCalled()
  })

  it.each<[string, (asked: ReturnType<typeof ask>) => void]>([
    ['the chat gave it up', ({ controller }) => controller.abort()],
    ['another view took its place', () => { acquireViewStream('logs:tail', () => {}) }],
    ['the account changed', () => { bumpSessionEpoch() }],
  ])('is not asked for again once %s', async (_why, leave) => {
    const asked = ask(writing)
    await hideWhileWriting(asked)
    leave(asked)
    expect((await asked.reply).terminal).toBe(false)
    setDocumentHidden(false)
    await settled()
    expect(asked.requests).toHaveLength(1)
  })
})

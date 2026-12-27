// @vitest-environment jsdom
import { describe, expect, it, vi } from 'vitest'
import { runFinished, runStarted } from '../../test-support/keeper-run-frames'
import { waitFor } from '@testing-library/react'
import { currentSessionEpoch } from '../../core/auth'
import { fetchKeeperChatHistoryPageApi } from './chat-history-api'
import { streamKeeperChat } from './chat-stream'
import { createChatStreamFrameDispatcher } from './chat-stream-frames'
import { enqueueKeeperChat } from './chat-submit'
import { getActiveViewStreamKey } from '../../core/view-stream-slot'
import { setUpKeeperScreens } from './keeper-screens.test-fixture'

describe('the chat stream client', () => {
  setUpKeeperScreens()

  it('keeps stored images and completed images of this attempt while rejecting late frames', async () => {
    const before = `/api/v1/media/${'a'.repeat(64)}`
    const after = `/api/v1/media/${'b'.repeat(64)}`
    const next = `/api/v1/media/${'c'.repeat(64)}`
    vi.stubGlobal('fetch', vi.fn(async () => new Response(JSON.stringify({
      messages: [{
        id: 'saved', role: 'assistant', content: '',
        blocks: [
          { t: 'image', src: after, cap: '보고서' },
          { t: 'image', src: `//example.com${before}` },
        ],
      }],
    }), { headers: { 'Content-Type': 'application/json' } })))
    const history = await fetchKeeperChatHistoryPageApi('code-reviewer-sister')
    const workspaceEpoch = currentSessionEpoch()
    expect(history.ok && history.value.messages[0]?.retainedImages)
      .toEqual([{ path: after, caption: '보고서', workspaceEpoch }])

    const media = (contentGeneration: number, path: string) => ({
      type: 'CUSTOM', name: 'masc.KEEPER_MEDIA_DELTA',
      value: {
        index: 0, media_type: 'image/png', source_type: 'base64', media_ref: path,
        response: { content_generation: contentGeneration, stream_scope: 1 },
      },
    })
    const events = [
      media(1, before),
      { type: 'CUSTOM', name: 'masc.KEEPER_RUNTIME_ATTEMPT_STARTED', value: {} },
      media(2, after),
      media(1, before),
      { type: 'CUSTOM', name: 'masc.KEEPER_STREAM_MESSAGE_START', value: { content_generation: 3, stream_scope: 2 } },
      media(2, before),
      media(4, next),
      runFinished(),
    ]
    const onRetainedImages = vi.fn()
    await streamKeeperChat({
      keeper: 'code-reviewer-sister', message: 'Draw', operationId: 'op-images', mode: { kind: 'queue' },
      fetchImpl: vi.fn(async () => new Response(
        events.map((event) => `data: ${JSON.stringify(event)}\n\n`).join(''),
        { headers: { 'Content-Type': 'text/event-stream' } },
      )),
      callbacks: { onRetainedImages },
    })
    expect(onRetainedImages.mock.calls).toEqual([
      [[{ path: before, workspaceEpoch }]],
      [[{ path: after, workspaceEpoch }]],
      [[{ path: after, workspaceEpoch }, { path: next, workspaceEpoch }]],
    ])
  })

  describe('one request of the chat stream', () => {
    const enc = new TextEncoder()
    const sse = (frames: unknown[]) =>
      new Response(
        new ReadableStream({
          start(c) {
            for (const f of frames) c.enqueue(enc.encode(`data: ${JSON.stringify(f)}\n\n`))
            c.close()
          },
        }),
        { status: 200, headers: { 'Content-Type': 'text/event-stream' } },
      )

    it('ends a replayed reply on the RUN_FINISHED of its record', async () => {
      const deltas: string[] = []
      let finishedCount = 0
      const replayOutcome = await streamKeeperChat({
        keeper: 'alpha',
        message: 'hi',
        operationId: 'op-replay-ok',
        mode: { kind: 'queue' },
        fetchImpl: vi.fn(async () =>
          sse([
            runStarted({ operationId: 'op-replay-ok', state: 'Succeeded', queuedCount: 0 }),
            { type: 'TEXT_MESSAGE_CONTENT', delta: 'replayed reply' },
            runFinished(),
          ]),
        ),
        callbacks: {
          onTextDelta: (d) => deltas.push(d),
          onFinished: () => { finishedCount += 1 },
        },
      })
      expect(replayOutcome).toEqual({ terminal: true, error: null })
      expect(deltas).toEqual(['replayed reply'])
      expect(finishedCount).toBe(1)
    })

    it('ends a failed operation on its RUN_ERROR, and leaves a stream cut after the head open', async () => {
      const errors: string[] = []
      let failedFinished = 0
      const failedOutcome = await streamKeeperChat({
        keeper: 'alpha',
        message: 'hi',
        operationId: 'op-replay-fail',
        mode: { kind: 'btw' },
        fetchImpl: vi.fn(async () =>
          sse([
            runStarted({ operationId: 'op-replay-fail', state: 'Failed', queuedCount: 0 }),
            { type: 'RUN_ERROR', timestamp: 1, message: 'The operation could not complete.', code: 'Turn_exception' },
          ]),
        ),
        callbacks: {
          onError: (m) => errors.push(m),
          onFinished: () => { failedFinished += 1 },
        },
      })
      expect(failedOutcome.terminal).toBe(true)
      expect(errors).toEqual(['The operation could not complete.'])
      expect(failedFinished).toBe(0)

      const cutErrors: string[] = []
      const cutOutcome = await streamKeeperChat({
        keeper: 'alpha',
        message: 'hi',
        operationId: 'op-replay-cut',
        mode: { kind: 'btw' },
        fetchImpl: vi.fn(async () => sse([runStarted({ operationId: 'op-replay-cut', state: 'Failed', queuedCount: 0 })])),
        callbacks: { onError: (m) => cutErrors.push(m) },
      })
      expect(cutOutcome).toEqual({ terminal: false, error: null })
      expect(cutErrors).toEqual([])
    })

    it('drops the late text and thinking of an attempt that was started over', () => {
      const seenText: string[] = []
      const seenThinking: string[] = []
      const dispatcher = createChatStreamFrameDispatcher({
        operationId: 'op-attempt',
        startEpoch: currentSessionEpoch(),
        callbacks: {
          onTextDelta: (d) => seenText.push(d),
          onThinkingDelta: (d) => seenThinking.push(d),
        },
      })
      dispatcher.dispatch({
        type: 'TEXT_MESSAGE_CONTENT',
        delta: 'attempt1',
        metadata: { masc: { textResponse: { content_generation: 0, stream_scope: 1 } } },
      })
      dispatcher.dispatch({ type: 'CUSTOM', name: 'masc.KEEPER_RUNTIME_ATTEMPT_STARTED', value: { attempt: 2 } })
      // Late frames from retired generation 0 must be dropped
      dispatcher.dispatch({
        type: 'TEXT_MESSAGE_CONTENT',
        delta: 'stale-text',
        metadata: { masc: { textResponse: { content_generation: 0, stream_scope: 1 } } },
      })
      dispatcher.dispatch({
        type: 'REASONING_MESSAGE_CONTENT',
        messageId: 'keeper-reasoning-run-1-0-1-0',
        delta: 'stale-think',
        metadata: { masc: { reasoningResponse: { content_generation: 0, stream_scope: 1 }, thinkingBlockIndex: 0 } },
      })
      // New attempt generation 1 succeeds
      dispatcher.dispatch({
        type: 'TEXT_MESSAGE_CONTENT',
        delta: 'attempt2',
        metadata: { masc: { textResponse: { content_generation: 1, stream_scope: 0 } } },
      })
      expect(seenText).toEqual(['attempt1', 'attempt2'])
      expect(seenThinking).toEqual([])
    })

    it('tells an enqueue nobody confirmed from one the server refused', async () => {
      const trunc = await enqueueKeeperChat({
        keeper: 'alpha',
        message: 'queued',
        operationId: 'op-trunc',
        mode: { kind: 'queue' },
        fetchImpl: vi.fn(async () => sse([])),
      })
      expect(trunc.accepted).toBe(false)
      expect(trunc.rejected).toBe(false)
      expect(trunc.error).toBe('acceptance_unconfirmed')

      const httpRej = await enqueueKeeperChat({
        keeper: 'alpha',
        message: 'queued-rej',
        operationId: 'op-rej',
        mode: { kind: 'queue' },
        fetchImpl: vi.fn(async () => Response.json({ error: 'queue full' }, { status: 429 })),
      })
      expect(httpRej.accepted).toBe(false)
      expect(httpRej.rejected).toBe(true)
      expect(httpRej.error).toBe('queue full')
    })

    it('does not stop the running reply for a side question', async () => {
      let releaseMain!: () => void
      let mainAborted = false
      const mainPromise = streamKeeperChat({
        keeper: 'alpha',
        message: 'main',
        operationId: 'op-main-live',
        mode: { kind: 'queue' },
        fetchImpl: vi.fn(async (_input, init) => {
          init?.signal?.addEventListener('abort', () => { mainAborted = true })
          return new Response(
            new ReadableStream({
              start(c) {
                c.enqueue(enc.encode(`data: ${JSON.stringify({ type: 'TEXT_MESSAGE_CONTENT', delta: 'live' })}\n\n`))
                releaseMain = () => {
                  c.enqueue(enc.encode(`data: ${JSON.stringify(runFinished())}\n\n`))
                  c.close()
                }
              },
            }),
            { status: 200, headers: { 'Content-Type': 'text/event-stream' } },
          )
        }),
        callbacks: {},
      })
      await waitFor(() => expect(getActiveViewStreamKey()).toContain('op-main-live'))
      const btwRes = await streamKeeperChat({
        keeper: 'alpha',
        message: 'side question',
        operationId: 'op-btw-live',
        mode: { kind: 'btw' },
        fetchImpl: vi.fn(async () => sse([{ type: 'TEXT_MESSAGE_CONTENT', delta: 'side' }, runFinished()])),
        callbacks: {},
      })
      expect(btwRes.terminal).toBe(true)
      expect(mainAborted).toBe(false)
      releaseMain()
      await mainPromise
    })
  })
})

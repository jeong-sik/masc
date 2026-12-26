import { describe, expect, it, vi } from 'vitest'
import { runFinished } from '../../test-support/keeper-run-frames'
import {
  acceptedReplyState,
  appendStreamNotice,
  providerRetryLabel,
  runtimeAttemptLabel,
} from './chat-stream-notices'
import { createChatStreamFrameDispatcher, type StreamKeeperChatCallbacks } from './chat-stream-frames'

const dispatch = (callbacks: StreamKeeperChatCallbacks, name: string, value: unknown) =>
  createChatStreamFrameDispatcher({ operationId: 'op-1', startEpoch: 1, callbacks }).dispatch({
    type: 'CUSTOM', timestamp: 1, name, value, metadata: { masc: { threadId: 'keeper:wkbl-growth' } },
  })

const retryValue = {
  attempt: { routing_run_id: 'run-1', runtime_id: 'glm-coding.glm-5.3-flash', lane_attempt_index: 2 },
  retry: { observation_id: 'obs-1', attempt: 2, max_retries: 5, retry_delay_ms: 4000, error_status: 529 },
}

describe('keeper chat stream notices', () => {
  it('does not call a failed or cancelled operation delivered', () => {
    expect(acceptedReplyState('Failed').delivery).toBe('Failed')
    expect(acceptedReplyState('Cancelled').delivery).toBe('Failed')
    expect(acceptedReplyState('Queued').delivery).toBe('Queued')
    expect(acceptedReplyState('Running').delivery).toBe('Pending_processing')
    expect(acceptedReplyState('Succeeded')).toEqual({ delivery: 'Delivered', detail: null })
  })

  it('reads a provider retry through the stream contract', () => {
    const onProviderRetry = vi.fn()
    dispatch({ onProviderRetry }, 'masc.KEEPER_PROVIDER_RETRY', retryValue)
    const retry = { runtimeId: 'glm-coding.glm-5.3-flash', attempt: 2, maxRetries: 5, delayMs: 4000, errorStatus: 529 }
    expect(onProviderRetry).toHaveBeenCalledWith(retry)
    expect(providerRetryLabel(retry, null))
      .toBe('제공자 재시도 2/5 · HTTP 529 · 4초 뒤 · glm-coding.glm-5.3-flash')
  })

  it('says which runtime streams and that a later attempt replaced the earlier text', () => {
    const onAttemptStarted = vi.fn()
    dispatch({ onAttemptStarted }, 'masc.KEEPER_RUNTIME_ATTEMPT_STARTED',
      { runtime_id: 'glm-coding.glm-5.3-flash', attempt_index: 2 })
    expect(onAttemptStarted).toHaveBeenCalledWith({ runtimeId: 'glm-coding.glm-5.3-flash', attemptIndex: 2 })
    expect(runtimeAttemptLabel({ runtimeId: 'glm-coding.glm-5.3-flash', attemptIndex: 2 }, null))
      .toBe('glm-coding.glm-5.3-flash · 다시 시도 #2')
    expect(runtimeAttemptLabel({ runtimeId: 'claude', attemptIndex: 1 }, null)).toBe('claude')
    expect(runtimeAttemptLabel({ runtimeId: null, attemptIndex: 1 }, null)).toBeNull()
  })

  it('names the quarantined tool occurrence of a protocol error', () => {
    const onStreamProtocolError = vi.fn()
    dispatch({ onStreamProtocolError }, 'masc.KEEPER_STREAM_PROTOCOL_ERROR', {
      kind: 'tool_args_without_start', reason: 'unterminated string',
      quarantined_occurrence: { toolStreamScope: 3, toolCallBlockIndex: 1 },
    })
    expect(onStreamProtocolError).toHaveBeenCalledWith({
      message: 'tool_args_without_start · unterminated string',
      quarantinedStreamKey: 'occ:3:1',
    })
  })

  it('shows a payload outside the contract as a protocol problem, and still resets the reply', () => {
    const callbacks: StreamKeeperChatCallbacks = {
      onAttemptStarted: vi.fn(),
      onProviderRetry: vi.fn(),
      onStreamProtocolError: vi.fn(),
    }
    dispatch(callbacks, 'masc.KEEPER_PROVIDER_RETRY', { attempt: {} })
    expect(callbacks.onProviderRetry).not.toHaveBeenCalled()
    expect(callbacks.onStreamProtocolError).toHaveBeenCalledTimes(1)
    dispatch(callbacks, 'masc.KEEPER_RUNTIME_ATTEMPT_STARTED', { attempt_index: 'two' })
    expect(callbacks.onAttemptStarted).toHaveBeenCalledWith(null)
  })

  it('goes on with the reply after a frame that it cannot read', () => {
    const heard: string[] = []
    const reply = createChatStreamFrameDispatcher({
      operationId: 'op-1',
      startEpoch: 1,
      callbacks: {
        onTextDelta: (delta) => heard.push(delta),
        onToolStart: (name) => heard.push(`tool ${name}`),
        onStreamProtocolError: () => heard.push('notice'),
        onFinished: () => heard.push('finished'),
        onError: () => heard.push('error'),
      },
    })
    reply.dispatch({ type: 'TEXT_MESSAGE_CONTENT', delta: 'before' })
    // The call has no name.
    reply.dispatch({ type: 'TOOL_CALL_START', metadata: { masc: { toolStreamScope: 0, toolCallBlockIndex: 0 } } })
    reply.dispatch({ type: 'TEXT_MESSAGE_CONTENT', delta: 'after' })
    reply.dispatch(runFinished())
    expect(heard).toEqual(['before', 'notice', 'after', 'finished'])
  })

  it('reads a continuation checkpoint message', () => {
    const onContinuationCheckpoint = vi.fn()
    dispatch({ onContinuationCheckpoint }, 'masc.KEEPER_CONTINUATION_CHECKPOINT', { message: 'paused at step 4' })
    expect(onContinuationCheckpoint).toHaveBeenCalledWith('paused at step 4')
    // The server sends a blank one when it has nothing to add: the chat then says its own sentence.
    dispatch({ onContinuationCheckpoint }, 'masc.KEEPER_CONTINUATION_CHECKPOINT', { message: '' })
    expect(onContinuationCheckpoint).toHaveBeenLastCalledWith(undefined)
  })

  it('keeps one copy of a notice repeated back to back', () => {
    const once = appendStreamNotice(undefined, { kind: 'checkpoint', text: 'a' })
    expect(appendStreamNotice(once, { kind: 'checkpoint', text: 'a' })).toHaveLength(1)
    expect(appendStreamNotice(once, { kind: 'protocol_error', text: 'a' })).toHaveLength(2)
  })
})

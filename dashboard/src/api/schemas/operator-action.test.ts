import { describe, expect, it } from 'vitest'

import {
  OperatorActionSchemaDriftError,
  parseOperatorBroadcastConfirmation,
  parseOperatorBroadcastPreview,
} from './operator-action'

import { broadcastPreview, broadcastSaved, broadcastDenied } from '../../test-support/operator-broadcast'

const preview = broadcastPreview('hello')
const committed = broadcastSaved('hello')
const rejected = (reason: string) => broadcastSaved('hello', 'rejected', 'alpha', reason)

describe('the preview of an operator broadcast', () => {
  it('is read with the token its confirmation needs', () => {
    expect(parseOperatorBroadcastPreview(preview)).toEqual(preview)
  })

  it.each([
    ['no token', { ...preview, confirm_token: '' }],
    ['no confirmation to wait for', { ...preview, confirm_required: false }],
    ['another action', { ...preview, preview: { ...preview.preview, action_type: 'pause' } }],
    ['no object', null],
  ])('is refused with %s', (_name, payload) => {
    expect(() => parseOperatorBroadcastPreview(payload)).toThrow(OperatorActionSchemaDriftError)
  })
})

describe('the answer to a confirmed broadcast', () => {
  it.each([
    committed,
    broadcastDenied('hello'),
    broadcastSaved('hello', 'pending', 'alpha'),
    broadcastSaved('hello', 'accepted', 'alpha'),
    broadcastSaved('hello', 'already_accepted', 'alpha'),
    rejected('target_not_configured'),
  ])('is read: $status $decision', payload => {
    expect(parseOperatorBroadcastConfirmation(payload)).toEqual(payload)
  })

  const invalid: Array<[string, unknown]> = [
    ['a denial that was deferred', { ...broadcastDenied('hello'), status: 'deferred' }],
    ['a denial with an execution result', { ...broadcastDenied('hello'), result: committed.result }],
    ['a reason nobody named', rejected('too_busy')],
    ['no decision', { status: 'ok' }],
    ['no receipt', { status: 'ok', decision: 'confirm' }],
    ['a contradictory failure', { ...committed, error: 'failed' }],
    ['a deferred status with a successful delivery', { ...committed, status: 'deferred' }],
    ...[{ seq: 0 }, { error: 'write refused' }, { seq: -1 }, { seq: 0.1 }, { seq: 2 ** 55 }, { request_id: ' ' }, { ok: false },
      { content: '' }, { mention_delivery: { kind: 'unknown' } },
    ].map((change): [string, unknown] => ['invalid stored message', {
      ...committed, result: { ...committed.result, result: { ...committed.result.result, ...change } },
    }]),
  ]
  it.each(invalid)('is refused with %s', (_name, payload) => {
    expect(() => parseOperatorBroadcastConfirmation(payload)).toThrow(OperatorActionSchemaDriftError)
  })
})

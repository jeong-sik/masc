import { describe, expect, it } from 'vitest'

import {
  OperatorActionSchemaDriftError,
  parseOperatorBroadcastConfirmation,
  parseOperatorBroadcastPreview,
} from './operator-action'

const preview = {
  status: 'ok',
  confirm_required: true,
  confirm_token: 'abc123',
  preview: { action_type: 'broadcast', target_type: 'workspace', payload: { message: 'hello' } },
}

const rejected = (reason: string) => ({
  status: 'error',
  decision: 'confirm',
  result: {
    tool_name: 'masc_broadcast',
    result: { mention: 'alpha', mention_delivery: { kind: 'rejected', reason } },
  },
})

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
    { status: 'ok', decision: 'confirm' },
    { status: 'ok', decision: 'deny' },
    { status: 'deferred', decision: 'confirm' },
    rejected('target_not_configured'),
  ])('is read: $status $decision', payload => {
    expect(parseOperatorBroadcastConfirmation(payload)).toEqual(payload)
  })

  it.each([
    ['a denial that was deferred', { status: 'deferred', decision: 'deny' }],
    ['a reason nobody named', rejected('too_busy')],
    ['no decision', { status: 'ok' }],
  ])('is refused with %s', (_name, payload) => {
    expect(() => parseOperatorBroadcastConfirmation(payload)).toThrow(OperatorActionSchemaDriftError)
  })
})

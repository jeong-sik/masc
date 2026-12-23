import { describe, expect, it } from 'vitest'

import {
  decodeKeeperChatDeliveryProvenance,
} from './api/schemas/keeper-chat-delivery-provenance'

// Each key below is the object delivery_key_to_yojson writes for one
// delivery_key constructor
// (lib/keeper_chat_delivery_identity/keeper_chat_delivery_identity.ml).
const checkpointKey = {
  kind: 'operation_checkpoint',
  operation_id: 'kmsg-3',
  trace_id: 'trace-3',
  turn_count: 4,
  sha256: 'a'.repeat(64),
}
const nativeKey = {
  kind: 'operation_native',
  operation_id: 'kmsg-4',
  continuation_id: 'thread-4',
}
const autonomousKey = { kind: 'autonomous_turn', turn_ref: 'trace-fixture#7' } as const
const approvalInputs = [
  { approval_id: 'approval-a', input_fingerprint: 'a'.repeat(64) },
  { approval_id: 'approval-b', input_fingerprint: 'b'.repeat(64) },
] as const
const inputBinding = { kind: 'autonomous_input_binding', inputs: approvalInputs } as const

describe('keeper chat delivery provenance', () => {

  it.each([
    [{ kind: 'operation', operation_id: 'kmsg-1' }, { kind: 'accepted_user' }],
    [{ kind: 'operation', operation_id: 'kmsg-1' }, { kind: 'settled_failure' }],
    [checkpointKey, { kind: 'tool_call', execution_id: 'exec-3', ordinal: 0 }],
    [nativeKey, { kind: 'tool_delivery', ordinal: 2 }],
    [{ kind: 'connector_message', event_id: 'original-event-1' }, { kind: 'accepted_user' }],
    [{ kind: 'workspace_message', request_id: 'workspace-message-1' }, {
      kind: 'tool_call',
      execution_id: 'exec-1',
      ordinal: 0,
    }],
    [{ kind: 'operation', operation_id: 'kmsg-2' }, {
      kind: 'tool_delivery',
      ordinal: 1,
    }],
    [{ kind: 'approval_lifecycle', approval_id: 'approval-1' }, { kind: 'approval_request' }],
    [autonomousKey, inputBinding],
    [autonomousKey, { kind: 'tool_call', execution_id: 'exec-a', ordinal: 0 }],
    [autonomousKey, { kind: 'tool_delivery', ordinal: 1 }],
    [{ kind: 'operator_reply', operation_id: 'discord-reply-1' }, { kind: 'terminal_result' }],
  ])('decodes every backend delivery-key variant with its transcript slot', (deliveryKey, slot) => {
    const decoded = decodeKeeperChatDeliveryProvenance(deliveryKey, slot)
    expect(decoded.status).toBe('valid')
    expect(decoded.value).toEqual({ delivery_key: deliveryKey, transcript_slot: slot })
  })

  it.each([
    [{ kind: 'operation', operation_id: 'kmsg-1', extra: true }, { kind: 'accepted_user' }],
    [{ kind: 'operation', operation_id: 'bad id' }, { kind: 'accepted_user' }],
    [{ kind: 'connector_message', event_id: 'bad id' }, { kind: 'accepted_user' }],
    [{ kind: 'connector_message', event_id: 'original', request_id: 'different' }, { kind: 'accepted_user' }],
    [{ kind: 'operation', operation_id: 'kmsg-1' }, {
      kind: 'tool_call',
      execution_id: 'call-1',
      ordinal: -1,
    }],
    [{ kind: 'operation', operation_id: 'kmsg-1' }, {
      kind: 'tool_call',
      execution_id: ' ',
      ordinal: 0,
    }],
    [{ kind: 'operation', operation_id: 'kmsg-1' }, {
      kind: 'tool_delivery',
      execution_id: 'provider-call',
      ordinal: 0,
    }],
    [{ kind: 'operation_resume', operation_id: 'kmsg-1' }, { kind: 'accepted_user' }],
    [{ ...checkpointKey, sha256: 'A'.repeat(64) }, { kind: 'accepted_user' }],
    [{ ...checkpointKey, turn_count: -1 }, { kind: 'accepted_user' }],
    [{ ...checkpointKey, turn_count: Number.MAX_SAFE_INTEGER + 1 }, { kind: 'accepted_user' }],
    [{ kind: 'operation', operation_id: 'kmsg-1' }, {
      kind: 'tool_delivery',
      ordinal: Number.MAX_SAFE_INTEGER + 1,
    }],
    [{ ...checkpointKey, trace_id: 'trace.3' }, { kind: 'accepted_user' }],
    [{ kind: 'operation_native', operation_id: 'kmsg-4' }, { kind: 'accepted_user' }],
    [{ ...autonomousKey, turn_ref: 'trace-fixture' }, inputBinding],
    [{ ...autonomousKey, turn_ref: '#7' }, inputBinding],
    [{ ...autonomousKey, turn_ref: 'trace-fixture#07' }, inputBinding],
    [{ ...autonomousKey, turn_ref: 'trace-fixture#-0' }, inputBinding],
    [autonomousKey, { kind: 'accepted_user' }],
    [{ kind: 'approval_lifecycle', approval_id: 'approval-a' }, inputBinding],
    [autonomousKey, { ...inputBinding, inputs: [] }],
    [autonomousKey, { ...inputBinding, inputs: [approvalInputs[0], approvalInputs[0]] }],
    [autonomousKey, { ...inputBinding, inputs: [{ ...approvalInputs[0], input_fingerprint: 'A'.repeat(64) }] }],
    [autonomousKey, { ...inputBinding, inputs: [{ ...approvalInputs[0], input_fingerprint: 'bad' }] }],
    [autonomousKey, { ...inputBinding, inputs: [{ ...approvalInputs[0], approval_id: 'bad id' }] }],
    [autonomousKey, { ...inputBinding, inputs: [{ ...approvalInputs[0], extra: true }] }],
  ])('rejects provenance that is outside the backend contract', (deliveryKey, slot) => {
    expect(decodeKeeperChatDeliveryProvenance(deliveryKey, slot)).toEqual({
      status: 'invalid',
      value: null,
    })
  })

  it('distinguishes an absent pair from a half-written pair', () => {
    expect(decodeKeeperChatDeliveryProvenance(undefined, undefined).status).toBe('absent')
    expect(
      decodeKeeperChatDeliveryProvenance(
        { kind: 'operation', operation_id: 'kmsg-1' },
        undefined,
      ).status,
    ).toBe('invalid')
  })

  it('reads a settled failure as its own slot', () => {
    const key = { kind: 'operation' as const, operation_id: 'kmsg-settled' }
    expect(decodeKeeperChatDeliveryProvenance(key, { kind: 'settled_failure' })).toEqual({
      status: 'valid',
      value: { delivery_key: key, transcript_slot: { kind: 'settled_failure' } },
    })
  })
})

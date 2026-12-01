import { apiMutate } from '../core/transport'
import { parseOperatorBroadcastConfirmation, parseOperatorBroadcastPreview } from './schemas/operator-action'

export function previewOperatorBroadcast(message: string, signal: AbortSignal) {
  return apiMutate(
    'POST',
    '/api/v1/operator/action',
    { action_type: 'broadcast', target_type: 'workspace', payload: { message } },
    { signal, decode: parseOperatorBroadcastPreview },
  )
}

export function confirmOperatorBroadcast(token: string, decision: 'confirm' | 'deny', signal: AbortSignal) {
  return apiMutate(
    'POST',
    '/api/v1/operator/confirm',
    { confirm_token: token, decision },
    { signal, decode: parseOperatorBroadcastConfirmation },
  )
}

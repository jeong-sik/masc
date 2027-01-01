import { apiMutate } from '../core/transport'
import { confirmationFor, parseOperatorBroadcastPreview, type BroadcastPreview } from './schemas/operator-action'

export function previewOperatorBroadcast(message: string, signal: AbortSignal) {
  return apiMutate(
    'POST',
    '/api/v1/operator/action',
    { action_type: 'broadcast', target_type: 'workspace', payload: { message } },
    { signal, decode: (data, status) => {
      if (status !== 200) throw new Error('방송 미리보기가 완료되지 않았습니다.')
      return parseOperatorBroadcastPreview(data)
    } },
  )
}

export function confirmOperatorBroadcast(preview: BroadcastPreview, decision: 'confirm' | 'deny', signal: AbortSignal) {
  return apiMutate(
    'POST',
    '/api/v1/operator/confirm',
    { confirm_token: preview.confirm_token, decision },
    { signal, decode: (data, status) => {
      if (status !== 200) throw new Error('방송 처리 결과를 확인하지 못했습니다.')
      return confirmationFor(preview, decision, data)
    } },
  )
}

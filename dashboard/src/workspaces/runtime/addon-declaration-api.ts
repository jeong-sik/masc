import { apiMutate, apiReadOnce, isMoot, type ApiError } from '../../core/transport'
import {
  DECLARATION_PATH, declarationRequest, decodeDeclarationDocument, decodeDeclarationReceipt,
  type DeclarationReceipt, type DeclarationWrite,
} from './addon-declaration'
import { failureOutcome } from './write-outcome'

/** Each editor and confirmation reads its own revision, including after a mutation. */
export function readDeclaration(sourcePath: string, signal?: AbortSignal) {
  return apiReadOnce({
    method: 'GET', cache: 'no-store',
    path: `${DECLARATION_PATH}?source_path=${encodeURIComponent(sourcePath)}`,
  }, {
    signal,
    decode: raw => decodeDeclarationDocument(raw, `GET ${DECLARATION_PATH}`, sourcePath),
  })
}

export type DeclarationOutcome = DeclarationReceipt
  | { readonly kind: 'stale' }
  | { readonly kind: 'refused'; readonly error: ApiError }
  | { readonly kind: 'unknown'; readonly message: string }

export async function writeDeclaration(change: DeclarationWrite): Promise<DeclarationOutcome> {
  const result = await apiMutate('POST', DECLARATION_PATH, declarationRequest(change), {
    decode: raw => decodeDeclarationReceipt(raw, change),
  })
  if (result.ok) return result.value
  if (isMoot(result.error)) return { kind: 'stale' }
  if (failureOutcome(result.error.kind) === 'refused') return { kind: 'refused', error: result.error }
  return { kind: 'unknown', message: `선언 변경 결과를 확인하지 못했습니다. ${result.error.message} 모듈 목록에서 현재 파일을 확인하세요.` }
}

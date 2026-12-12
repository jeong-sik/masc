import type { ApiError } from '../core/transport'
import { resolveCopy } from './copy'

/** Keep the server's explanation. A client timeout has only a technical message. */
export function readFailureMessage(error: ApiError): string {
  return error.kind === 'timeout'
    ? resolveCopy({ ko: '응답 시간이 초과되었습니다.', en: 'The request timed out.' })
    : error.message
}

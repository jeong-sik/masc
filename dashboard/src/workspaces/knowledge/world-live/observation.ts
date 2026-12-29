import { apiPostStream, classifyHttpError, decodeFailed, type ApiError } from '../../../core/transport'
import { err, ok, type Result } from '../../../lib/result'
import { isSseResponse, readSse } from '../../../lib/sse-reader'
import { Schema } from '../../../lib/wire-schema'

const Progress = Schema.Struct({
  stage: Schema.Literal('select', 'narrate', 'review'),
  activity: Schema.Literal('choosing', 'waiting', 'measuring', 'requesting'),
})
export type ObservationProgress = Schema.Schema.Type<typeof Progress>
const readProgress = Schema.decodeUnknownSync(Progress)
const readRefusal = Schema.decodeUnknownSync(Schema.Struct({
  status: Schema.Int.pipe(Schema.between(400, 599)), body: Schema.Unknown,
}))

// No shared subscription. One POST owns all its progress and one final
// answer. A refusal after the headers has the same shape as an HTTP error
// but cannot trigger transport retries of a request already admitted.
export async function postObservation<T>(
  body: unknown,
  signal: AbortSignal,
  report: (progress: ObservationProgress) => void,
  decode: (value: unknown) => T,
): Promise<Result<T, ApiError>> {
  function answer(raw: unknown): Result<T, ApiError> {
    try {
      return ok(decode(raw))
    } catch (cause) {
      return err(decodeFailed(cause instanceof Error ? cause.message : '해설의 출처를 확인할 수 없습니다.'))
    }
  }
  async function read(response: Response, active: AbortSignal): Promise<Result<T, ApiError>> {
    // An older server completes the very same request as JSON.
    const mime = response.headers.get('content-type')?.split(';', 1)[0]?.trim().toLowerCase()
    if (mime === 'application/json') return answer(await response.json())
    if (!isSseResponse(response)) return err(decodeFailed('해설 응답 형식을 확인할 수 없습니다.'))
    let final: Result<T, ApiError> | undefined
    try {
      await readSse(response.body, (event, data) => {
        if (active.aborted || final) return
        switch (event) {
          case 'progress': report(readProgress(JSON.parse(data))); break
          case 'answer': final = answer(JSON.parse(data)); break
          case 'refused': {
            const refusal = readRefusal(JSON.parse(data))
            final = err(classifyHttpError(refusal.status, refusal.body))
            break
          }
        }
      }, { signal: active, until: () => final !== undefined })
    } catch (cause) {
      if (active.aborted) throw cause
      return err(decodeFailed('해설을 끝까지 읽지 못했습니다. 자동으로 다시 요청하지 않습니다.'))
    }
    return final ?? err(decodeFailed('검토 결과를 받기 전에 해설 연결이 끊겼습니다.'))
  }
  const reply = await apiPostStream('/api/v1/dashboard/world-observer', body, signal, read)
  return reply.ok ? reply.value : reply
}

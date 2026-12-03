import type { ExactSlotObservation, SlotHttpBinding, SlotObservationState } from '../../api/exact-slot-observations'
import type { ExactLaneUsage } from '../../api/exact-lane-wire'

type Call = { visit: ExactSlotObservation; binding: SlotHttpBinding; usage: ExactLaneUsage | null }

function disagree(left: ExactLaneUsage, right: ExactLaneUsage): boolean {
  return left.inputTokens !== right.inputTokens || left.outputTokens !== right.outputTokens ||
    left.cacheCreationInputTokens !== right.cacheCreationInputTokens ||
    left.cacheReadInputTokens !== right.cacheReadInputTokens || left.costUsd !== right.costUsd
}

function sameCall(prior: Call, visit: ExactSlotObservation, binding: SlotHttpBinding): boolean {
  return prior.visit.slotId === visit.slotId && prior.visit.flowId === visit.flowId &&
    prior.visit.visitOrdinal === visit.visitOrdinal && prior.visit.planFingerprint === visit.planFingerprint &&
    prior.visit.requestBodySha256 === visit.requestBodySha256 && prior.binding.providerId === binding.providerId &&
    prior.binding.providerKind === binding.providerKind && prior.binding.modelId === binding.modelId &&
    prior.binding.endpoint === binding.endpoint
}

const counts = new Intl.NumberFormat('ko-KR')
const tokens = (input: bigint | number, output: bigint | number) =>
  `입력 ${counts.format(input)}토큰 · 출력 ${counts.format(output)}토큰`

/** Display the unique dispatched HTTP generations that have an original slot
 * observation. The answering report can be the same generation as a visit. */
export function exactRunTokenLines(
  state: SlotObservationState | undefined, answering: ExactLaneUsage | null | undefined,
  selectedSlot: string | null | undefined,
): string[] {
  const answer = answering ? [`선택된 응답 · ${tokens(answering.inputTokens, answering.outputTokens)}`] : []
  if (state?.state !== 'available') return answer
  const calls = new Map<string, Call>()
  let cliInvoked = false
  let acceptedCall: string | null = null
  const ambiguous = 'HTTP 생성 요청의 호출 기록이 누락되었거나 서로 달라 토큰 합계를 확인할 수 없습니다.'
  for (const visit of state.observations) {
    if (!visit.generationDispatched) continue
    if (visit.binding.kind === 'official_client') { cliInvoked = true; continue }
    if (visit.binding.kind !== 'http' || !visit.callId || !visit.flowId ||
        !visit.requestBodySha256 || !/^[0-9a-f]{64}$/.test(visit.requestBodySha256)) {
      return [ambiguous, ...answer]
    }
    if (visit.slotId === selectedSlot && visit.outcome.kind === 'accepted') acceptedCall = visit.callId
    const prior = calls.get(visit.callId)
    if (prior && (!sameCall(prior, visit, visit.binding.value) ||
        (prior.usage && visit.usage && disagree(prior.usage, visit.usage)))) {
      return [ambiguous, ...answer]
    }
    if (!prior || (!prior.usage && visit.usage)) calls.set(visit.callId, { visit, binding: visit.binding.value, usage: visit.usage })
  }
  let reported = 0, input = 0n, output = 0n
  for (const { usage } of calls.values()) {
    if (!usage) continue
    reported++
    input += BigInt(usage.inputTokens)
    output += BigInt(usage.outputTokens)
  }
  const lines: string[] = []
  if (calls.size > 0) {
    const coverage = `관측된 HTTP 생성 요청 ${counts.format(calls.size)}건 중 ${counts.format(reported)}건 사용량 보고`
    lines.push(reported ? `${coverage} · 보고된 소계 ${tokens(input, output)}` : coverage)
  }
  if (cliInvoked) lines.push('공식 CLI 호출의 공급자 토큰은 미보고입니다.')
  const soleAccepted = calls.size === 1 && !cliInvoked && acceptedCall !== null ? calls.get(acceptedCall)?.usage : null
  if (answering && (!soleAccepted || disagree(soleAccepted, answering))) lines.push(...answer)
  return lines
}

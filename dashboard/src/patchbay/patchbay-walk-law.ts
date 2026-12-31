/**
 * The walk laws an enabled patch can break, and the sentence an operator reads for each.
 *
 * The server checks the laws when it saves a patch that is switched on, and names each one it refuses the patch
 * for (`PatchbayWalkLaw`) with the walk or the Keeper the refusal is about. This screen checks no law itself.
 */

import type { PatchbayWalkLaw } from '../__generated__/PatchbayRelaySavePatchMutation.graphql'
import { err, ok, type Result } from '../lib/result'

// Keep the names on the shelf and in the server's refusal messages alike.
const WALK_LAW_TEXT = {
  DUPLICATE_WALK: '같은 ID의 walk가 이 패치에 둘 이상 있습니다.',
  HOST_NOT_OPERATOR: '운영 Keeper가 아닌 Keeper를 빌립니다. walk는 운영 Keeper만 빌릴 수 있습니다.',
  DIGEST_SENDS_OUTSIDE: '기억 요약을 읽는 walk는 masc 밖으로 글을 보내는 도구를 가질 수 없습니다.',
  DIGEST_ANSWER_ELSEWHERE: '기억 요약을 읽는 walk의 답은 빌린 Keeper의 받은함으로만 갈 수 있습니다. 다른 잭에 꽂거나 Add-on의 요청에 답하게 할 수 없습니다.',
  REVIEW_MISSING: '검토자로 적은 walk가 이 패치에 없습니다.',
  REVIEWER_HAS_REVIEW: '검토자로 적힌 walk는 자기 검토자를 둘 수 없습니다.',
  REVIEWER_SENDS_OUTSIDE: '검토자로 적힌 walk는 masc 밖으로 글을 보내는 도구를 가질 수 없습니다.',
  REVIEWER_WIRED: '검토자로 적힌 walk의 잭에는 케이블을 꽂을 수 없습니다.',
  PRIVATE_ANSWER_ELSEWHERE: '로그인한 화면을 볼 수 있는 walk의 답은 빌린 Keeper의 받은함으로만 갈 수 있습니다. 다른 잭에 꽂거나 Add-on의 요청에 답하게 할 수 없습니다.',
  SITES_MISSING: '브라우저로 보는 walk에는 볼 사이트를 하나 이상 적어 주세요.',
  UNKNOWN_WALK: '케이블이 가리키는 이 walk가 패치에 없습니다.',
  CONNECTOR_MESSAGE_ELSEWHERE: '채널 메시지는 같은 Keeper의 채널 턴에 연결하세요.',
  CONNECTOR_TURN_OTHER_INPUT: '채널 턴은 같은 Keeper의 채널 메시지만 받습니다.',
  CONNECTOR_ANSWER_ELSEWHERE: '채널 답변은 같은 Keeper의 채널로 답장에 연결하세요.',
  CONNECTOR_REPLY_OTHER_INPUT: '채널로 답장에는 같은 Keeper의 채널 답변만 연결할 수 있습니다.',
  CONNECTOR_REVIEWER_ELSEWHERE: '채널 답변을 검토하는 walk는 같은 Keeper를 사용해야 합니다.',
  CONNECTOR_MESSAGE_TWICE: '채널 메시지를 받는 케이블의 작성자가 겹칩니다. 켜진 패치에서 원문 작성자를 나눠 주세요.',
  CONNECTOR_ANSWER_TWICE: '채널 답변을 보내는 케이블의 작성자가 겹칩니다. 켜진 패치에서 원문 작성자를 나눠 주세요.',
  CONNECTOR_PATH_UNPAIRED: '같은 Keeper의 두 경로를 함께 연결하세요. 채널 메시지 → 채널 턴, 채널 답변 → 채널로 답장.',
  TOOL_INPUT_ELSEWHERE: '도구 호출은 같은 Keeper의 도구 실행에 연결하세요.',
  TOOL_RUN_OTHER_INPUT: '도구 실행은 같은 Keeper의 도구 호출만 받습니다.',
  TOOL_INPUT_UNJUDGED: '도구 호출 케이블에 심판을 골라 주세요.',
  TOOL_JUDGE_UNKNOWN: '도구 호출 케이블에 적힌 심판이 이 패치에 없습니다.',
  TOOL_INPUT_TWICE: '도구 호출 케이블의 작업 종류가 겹칩니다. 켜진 패치에서 작업 종류를 나눠 주세요.',
} as const satisfies Record<Exclude<PatchbayWalkLaw, '%future added value'>, string>

export type WalkLaw = keyof typeof WALK_LAW_TEXT

/** What a refusal is about: a walk of the patch, or the cables the patch plugs into a Keeper's connector or tool
 *  jacks. */
export type WalkRefusalAbout =
  | { readonly kind: 'walk'; readonly walk: string }
  | { readonly kind: 'keeper_cables'; readonly keeper: string }

export interface WalkRefusal {
  readonly law: WalkLaw
  readonly about: WalkRefusalAbout
}

function isWalkLaw(raw: string): raw is WalkLaw {
  return Object.hasOwn(WALK_LAW_TEXT, raw)
}

/** One refusal as the server sent it. A law this screen has no sentence for, or a refusal that names both a walk
 *  and a Keeper or neither, is an error. */
export function decodeWalkRefusal(raw: {
  readonly law: string
  readonly walk: string | null | undefined
  readonly keeper: string | null | undefined
}): Result<WalkRefusal, string> {
  if (!isWalkLaw(raw.law)) return err(`Unknown PatchbayWalkLaw: ${raw.law}`)
  const walk = raw.walk ?? null
  const keeper = raw.keeper ?? null
  if (walk !== null && keeper === null) return ok({ law: raw.law, about: { kind: 'walk', walk } })
  if (keeper !== null && walk === null) return ok({ law: raw.law, about: { kind: 'keeper_cables', keeper } })
  return err(`PatchbayWalkRefusal ${raw.law} names ${walk === null ? 'neither a walk nor a Keeper' : 'both a walk and a Keeper'}`)
}

export function walkLawText(law: WalkLaw): string {
  return WALK_LAW_TEXT[law]
}

/** The sentence with what it is about in front, as the alert lists it. */
export function walkRefusalText(refusal: WalkRefusal): string {
  const about = refusal.about.kind === 'walk' ? `walk ${refusal.about.walk}` : `Keeper ${refusal.about.keeper}`
  return `${about} · ${walkLawText(refusal.law)}`
}

export const WALK_REFUSED_LEAD = '패치 규칙에 걸려 저장하지 않았습니다.'

/** Every refusal of one save as one message. */
export function walkRefusalsMessage(refusals: readonly WalkRefusal[]): string {
  // Two cables can break one law for one walk; the sentence is said once.
  return [WALK_REFUSED_LEAD, ...new Set(refusals.map(walkRefusalText))].join(' ')
}

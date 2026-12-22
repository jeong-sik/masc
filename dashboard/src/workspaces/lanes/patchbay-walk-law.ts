/**
 * The walk laws an enabled patch can break, and the sentence an operator reads for each.
 *
 * The server checks the laws when it saves a patch that is switched on, and names each one it refuses the patch
 * for (`PatchbayWalkLaw`) with the walk or the Keeper the refusal is about. This screen checks no law itself.
 */

import type { PatchbayWalkLaw } from '../../__generated__/PatchbayRelaySavePatchMutation.graphql'
import { err, ok, type Result } from '../../lib/result'

// A law the schema adds fails to compile here until it has a sentence. The jack names are the ones the shelf
// draws: 실행 and 답함 on a walk, 손님 메시지, 손님에게 답장 and 받은함 on a Keeper. 손님 턴 and 손님 답 are the names
// the guest jack RFC gives the two Keeper jacks the shelf does not draw yet.
const WALK_LAW_TEXT = {
  DUPLICATE_WALK: '같은 ID의 walk가 이 패치에 둘 이상 있습니다.',
  HOST_NOT_OPERATOR: '운영 Keeper가 아닌 Keeper를 빌립니다. walk는 운영 Keeper만 빌릴 수 있습니다.',
  DIGEST_SENDS_OUTSIDE: '기억 요약을 읽는 walk는 masc 밖으로 글을 보내는 도구를 가질 수 없습니다.',
  DIGEST_ANSWER_ELSEWHERE: '기억 요약을 읽는 walk의 답함 잭은 빌린 Keeper의 받은함에만 꽂을 수 있습니다.',
  REVIEW_MISSING: '검토자로 적은 walk가 이 패치에 없습니다.',
  REVIEWER_HAS_REVIEW: '검토자로 적힌 walk는 자기 검토자를 둘 수 없습니다.',
  REVIEWER_SENDS_OUTSIDE: '검토자로 적힌 walk는 masc 밖으로 글을 보내는 도구를 가질 수 없습니다.',
  REVIEWER_WIRED: '검토자로 적힌 walk의 잭에는 케이블을 꽂을 수 없습니다.',
  UNKNOWN_WALK: '케이블이 가리키는 이 walk가 패치에 없습니다.',
  GUEST_MESSAGE_ELSEWHERE: '손님 메시지 잭은 같은 Keeper의 손님 턴 잭에만 꽂을 수 있습니다.',
  GUEST_TURN_OTHER_INPUT: '손님 턴 잭에는 같은 Keeper의 손님 메시지 잭만 꽂을 수 있습니다.',
  GUEST_ANSWER_ELSEWHERE: '손님 답 잭은 같은 Keeper의 손님에게 답장 잭에만 꽂을 수 있습니다.',
  GUEST_REPLY_OTHER_INPUT: '손님에게 답장 잭에는 같은 Keeper의 손님 답 잭만 꽂을 수 있습니다. walk의 답함 잭은 꽂을 수 없습니다.',
  GUEST_REVIEWER_ELSEWHERE: '손님 답을 검토하는 walk는 그 손님의 Keeper를 빌려야 합니다.',
  GUEST_MESSAGE_TWICE: '이 Keeper의 손님 메시지 잭에서 나가는 케이블이 켜진 패치에 둘 이상 있습니다. 손님 말 하나는 턴 하나가 됩니다.',
  GUEST_ANSWER_TWICE: '이 Keeper의 손님 답 잭에서 나가는 케이블이 켜진 패치에 둘 이상 있습니다. 답 하나는 손님에게 한 번 갑니다.',
  GUEST_PATH_UNPAIRED: '손님 길은 두 케이블이 함께 있어야 합니다. 손님 메시지에서 손님 턴으로, 손님 답에서 손님에게 답장으로.',
} as const satisfies Record<Exclude<PatchbayWalkLaw, '%future added value'>, string>

export type WalkLaw = keyof typeof WALK_LAW_TEXT

/** What a refusal is about: a walk of the patch, or the cables the patch plugs into a Keeper's guest jacks. */
export type WalkRefusalAbout =
  | { readonly kind: 'walk'; readonly walk: string }
  | { readonly kind: 'guest_cables'; readonly keeper: string }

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
  if (keeper !== null && walk === null) return ok({ law: raw.law, about: { kind: 'guest_cables', keeper } })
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

export const WALK_REFUSED_LEAD = 'walk 규칙에 걸려 저장하지 않았습니다.'

/** Every refusal of one save as one message. */
export function walkRefusalsMessage(refusals: readonly WalkRefusal[]): string {
  // Two cables can break one law for one walk; the sentence is said once.
  return [WALK_REFUSED_LEAD, ...new Set(refusals.map(walkRefusalText))].join(' ')
}

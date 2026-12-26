/** The faces of this look. Behind each stands what the system has for a letter it lacks. */

import { tailStart, type Measure } from '../kit/words'

export const FACE = {
  number: `'look-cult-number', 'AppleMyungjo', serif`,
  name: `'look-cult-name', 'AppleSDGothicNeo-Bold', sans-serif`,
  korean: `'look-cult-korean', 'AppleSDGothicNeo-Heavy', 'Apple SD Gothic Neo', 'Noto Sans KR', sans-serif`,
  small: `'look-cult-small', 'Apple SD Gothic Neo', 'Noto Sans KR', sans-serif`,
} as const

export type Face = keyof typeof FACE

export const NAME_SPACE = 3
export const NAME_SIZES = { gallery: { head: 12, tail: 15 }, crypt: { head: 12, tail: 14 } } as const

/** The small prefix is printed above the tail. Reserve the wider line. */
export function roomForName(name: string, place: keyof typeof NAME_SIZES, measure: Measure): number {
  const at = tailStart(name)
  const sizes = NAME_SIZES[place], font = fontAt('name')
  return NAME_SPACE + Math.ceil(Math.max(
    measure(name.slice(0, at), font(sizes.head)), measure(name.slice(at), font(sizes.tail)),
  ))
}

/** The drawn faces have one weight, so what stands behind them is named with the weight it needs. */
const WEIGHT: Record<Face, number> = { number: 400, name: 400, korean: 400, small: 700 }

export const fontAt = (face: Face) => (size: number): string => `${WEIGHT[face]} ${size}px ${FACE[face]}`

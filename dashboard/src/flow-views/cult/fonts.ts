/** The faces of this look. Behind each stands what the system has for a letter it lacks. */

export const FACE = {
  number: `'look-cult-number', 'AppleMyungjo', serif`,
  name: `'look-cult-name', 'AppleSDGothicNeo-Bold', sans-serif`,
  korean: `'look-cult-korean', 'AppleSDGothicNeo-Heavy', 'Apple SD Gothic Neo', 'Noto Sans KR', sans-serif`,
  small: `'look-cult-small', 'Apple SD Gothic Neo', 'Noto Sans KR', sans-serif`,
} as const

export type Face = keyof typeof FACE

/** The drawn faces have one weight, so what stands behind them is named with the weight it needs. */
const WEIGHT: Record<Face, number> = { number: 400, name: 400, korean: 400, small: 700 }

export const fontAt = (face: Face) => (size: number): string => `${WEIGHT[face]} ${size}px ${FACE[face]}`

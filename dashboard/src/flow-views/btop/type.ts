/** The two faces of this look. Behind each stands what the system has for a letter it lacks. */

const NUMBER = `'look-btop-number', 'Apple SD Gothic Neo', monospace`
const KOREAN = `'look-btop-korean', 'Apple SD Gothic Neo', 'Noto Sans KR', sans-serif`

export const numberFont = (size: number, weight = 700): string => `${weight} ${size}px ${NUMBER}`
export const koreanFont = (size: number, weight = 600): string => `${weight} ${size}px ${KOREAN}`

// Structured accessibility checks: APCA-W3 0.0.98G-4g, WCAG 2.2 contrast, and
// the main landmark. Names, headings and the keyboard are looked at in
// eyes/heard.ts. Unmeasurable values and check errors are never reported as pass.
import { APCA_VERSION, apcaHex, contrast, fromHex } from './colour.ts'

export type A11yStatus = 'pass' | 'fail' | 'unmeasurable' | 'error'

export interface A11yWindow {
  readonly from_ms: number
  readonly to_ms: number
}

export interface A11yCheck {
  readonly id: string
  readonly rule: string
  readonly status: A11yStatus
  readonly threshold?: number
  readonly measured?: number
  readonly at?: string
  readonly window?: A11yWindow
  readonly say: string
}

/** True ONLY when status is strictly 'pass'. Unmeasurable values and errors are never pass. */
export const isA11yPass = (check: Pick<A11yCheck, 'status'>): boolean => check.status === 'pass'

export const WCAG_CONTRAST_RULE = 'WCAG 2.2 1.4.3'
export const A11Y_LANDMARK_RULE = 'WCAG 2.2 1.3.1/2.4.1'

const LARGE_PX = 24, LARGE_BOLD_PX = 18.66, BOLD_WEIGHT = 700, BODY_PX = 16
const isLargeText = (sizePx: number, weight: number): boolean =>
  sizePx >= LARGE_PX || (sizePx >= LARGE_BOLD_PX && weight >= BOLD_WEIGHT)

/** APCA-W3 0.0.98G-4g minimum |Lc| lookup by font size and weight (separate from WCAG 2.2). */
export function apcaThreshold(sizePx: number, weight: number): number {
  if (isLargeText(sizePx, weight)) return 45
  if (sizePx >= BODY_PX) return 60
  return 75
}

export interface ContrastInput {
  readonly textHex?: string | undefined
  readonly backgroundHex?: string | undefined
  readonly sizePx: number
  readonly weight?: number
  readonly threshold?: number
  readonly at?: string
  readonly error?: string
}

/** Evaluates APCA-W3 0.0.98G-4g as a separate perceptual contrast metric. */
export function evaluateApca(input: ContrastInput): A11yCheck {
  const place = input.at === undefined ? {} : { at: input.at }
  const where = input.at ? ` at ${input.at}` : ''
  if (input.error !== undefined) {
    return { id: 'apca', rule: APCA_VERSION, status: 'error', ...place, say: `APCA check error${where}: ${input.error} (${APCA_VERSION})` }
  }
  const weight = input.weight ?? 400
  if (!Number.isFinite(input.sizePx) || input.sizePx <= 0 || !Number.isFinite(weight) || !input.textHex || !input.backgroundHex) {
    return { id: 'apca', rule: APCA_VERSION, status: 'unmeasurable', ...place, say: `APCA contrast unmeasurable${where} (${APCA_VERSION})` }
  }
  const threshold = input.threshold ?? apcaThreshold(input.sizePx, weight)
  if (!Number.isFinite(threshold) || threshold <= 0) {
    return { id: 'apca', rule: APCA_VERSION, status: 'unmeasurable', ...place, say: `APCA threshold unmeasurable${where} (${APCA_VERSION})` }
  }
  const lc = apcaHex(input.textHex, input.backgroundHex)
  if (lc === undefined || !Number.isFinite(lc)) {
    return { id: 'apca', rule: APCA_VERSION, status: 'unmeasurable', threshold, ...place, say: `APCA contrast unmeasurable for ${input.textHex} on ${input.backgroundHex}${where} (${APCA_VERSION})` }
  }
  const measured = Math.round(lc * 100) / 100, absLc = Math.abs(lc)
  const status: A11yStatus = absLc >= threshold ? 'pass' : 'fail'
  const say = status === 'pass'
    ? `APCA Lc ${measured} meets min |Lc| ${threshold} for ${input.textHex} on ${input.backgroundHex}${where} (${APCA_VERSION})`
    : `APCA Lc ${measured} is below min |Lc| ${threshold} for ${input.textHex} on ${input.backgroundHex}${where} (${APCA_VERSION})`
  return { id: 'apca', rule: APCA_VERSION, status, threshold, measured, ...place, say }
}

/** Evaluates WCAG 2.2 1.4.3 luminance contrast ratio (4.5:1 normal, 3.0:1 large). */
export function evaluateWcagContrast(input: ContrastInput): A11yCheck {
  const place = input.at === undefined ? {} : { at: input.at }
  const where = input.at ? ` at ${input.at}` : ''
  if (input.error !== undefined) {
    return { id: 'wcag.contrast', rule: WCAG_CONTRAST_RULE, status: 'error', ...place, say: `WCAG contrast check error${where}: ${input.error} (${WCAG_CONTRAST_RULE})` }
  }
  const weight = input.weight ?? 400
  if (!Number.isFinite(input.sizePx) || input.sizePx <= 0 || !Number.isFinite(weight) || !input.textHex || !input.backgroundHex) {
    return { id: 'wcag.contrast', rule: WCAG_CONTRAST_RULE, status: 'unmeasurable', ...place, say: `WCAG contrast unmeasurable${where} (${WCAG_CONTRAST_RULE})` }
  }
  const threshold = input.threshold ?? (isLargeText(input.sizePx, weight) ? 3.0 : 4.5)
  const fg = fromHex(input.textHex), bg = fromHex(input.backgroundHex)
  if (!fg || !bg || !Number.isFinite(threshold) || threshold <= 0) {
    return { id: 'wcag.contrast', rule: WCAG_CONTRAST_RULE, status: 'unmeasurable', ...place, say: `WCAG contrast unmeasurable for ${input.textHex} on ${input.backgroundHex}${where} (${WCAG_CONTRAST_RULE})` }
  }
  const ratio = contrast(fg, bg)
  if (!Number.isFinite(ratio)) {
    return { id: 'wcag.contrast', rule: WCAG_CONTRAST_RULE, status: 'unmeasurable', threshold, ...place, say: `WCAG contrast unmeasurable${where} (${WCAG_CONTRAST_RULE})` }
  }
  const measured = Math.floor(ratio * 100) / 100
  const status: A11yStatus = ratio >= threshold ? 'pass' : 'fail'
  const say = status === 'pass'
    ? `contrast ${measured}:1 meets ${threshold}:1 for ${input.textHex} on ${input.backgroundHex}${where} (${WCAG_CONTRAST_RULE})`
    : `contrast ${measured}:1 is below ${threshold}:1 for ${input.textHex} on ${input.backgroundHex}${where} (${WCAG_CONTRAST_RULE})`
  return { id: 'wcag.contrast', rule: WCAG_CONTRAST_RULE, status, threshold, measured, ...place, say }
}

/** Whether somebody who hears the page can go straight to its main part. */
export const evaluateMainLandmark = (hasMain: boolean): A11yCheck => (hasMain
  ? { id: 'a11y.landmark-main', rule: A11Y_LANDMARK_RULE, status: 'pass', say: `page has a <main> or role="main" landmark (${A11Y_LANDMARK_RULE})` }
  : { id: 'a11y.landmark-main', rule: A11Y_LANDMARK_RULE, status: 'fail', at: 'body', say: `page has no <main> or role="main" landmark (${A11Y_LANDMARK_RULE})` })

// Structured accessibility checks: APCA-W3 0.0.98G-4g, WCAG 2.2 contrast, and
// deterministic semantic a11y checks (form control labels, heading order, and
// main landmark). Unmeasurable values and check errors are never reported as pass.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { APCA_VERSION, apcaHex, contrast, fromHex } from './colour.ts'
import { bodyOf } from './compose.ts'
import { MARK } from './expand.ts'
import { attributeOf, isElement, isText, pageOf } from './tree.ts'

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
export const A11Y_LABEL_RULE = 'WCAG 2.2 1.3.1/3.3.2/4.1.2'
export const A11Y_HEADING_RULE = 'WCAG 2.2 1.3.1/2.4.6'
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

// -- Deterministic semantic accessibility facts and rules. --

export interface SemanticHeading {
  readonly level: number
  readonly at: string
  readonly text: string
}

export interface UnlabelledControl {
  readonly tag: string
  readonly type?: string
  readonly at: string
}

export interface SemanticA11y {
  readonly unlabelledControls: readonly UnlabelledControl[]
  readonly headings: readonly SemanticHeading[]
  readonly hasMainLandmark: boolean
}

export function evaluateSemanticA11y(facts: SemanticA11y | undefined): readonly A11yCheck[] {
  if (!facts) {
    return [{ id: 'a11y.semantic', rule: 'WCAG 2.2 1.3.1', status: 'unmeasurable', say: 'semantic accessibility facts could not be read (WCAG 2.2 1.3.1)' }]
  }
  const checks: A11yCheck[] = []

  // 1. Form control labels (WCAG 2.2 1.3.1 / 3.3.2 / 4.1.2).
  if (facts.unlabelledControls.length) {
    for (const control of facts.unlabelledControls) {
      const kind = control.type ? `<${control.tag} type="${control.type}">` : `<${control.tag}>`
      checks.push({
        id: 'a11y.label',
        rule: A11Y_LABEL_RULE,
        status: 'fail',
        at: control.at,
        say: `${kind} at ${control.at} has no accessible label; add <label>, aria-label, or aria-labelledby (${A11Y_LABEL_RULE})`,
      })
    }
  } else {
    checks.push({
      id: 'a11y.label',
      rule: A11Y_LABEL_RULE,
      status: 'pass',
      say: `all form controls have accessible labels (${A11Y_LABEL_RULE})`,
    })
  }

  // 2. Heading hierarchy: flag skipped descending levels such as h1 -> h3 (WCAG 2.2 1.3.1 / 2.4.6).
  let skipped = false
  for (let i = 1; i < facts.headings.length; i++) {
    const prev = facts.headings[i - 1]!, curr = facts.headings[i]!
    if (curr.level > prev.level + 1) {
      skipped = true
      checks.push({
        id: 'a11y.heading-order',
        rule: A11Y_HEADING_RULE,
        status: 'fail',
        threshold: prev.level + 1,
        measured: curr.level,
        at: curr.at,
        say: `heading level skipped from h${prev.level} to h${curr.level} at ${curr.at} (expected at most h${prev.level + 1}) (${A11Y_HEADING_RULE})`,
      })
    }
  }
  if (!skipped) {
    checks.push({
      id: 'a11y.heading-order',
      rule: A11Y_HEADING_RULE,
      status: 'pass',
      say: `heading levels do not skip (${A11Y_HEADING_RULE})`,
    })
  }

  // 3. Main landmark presence (WCAG 2.2 1.3.1 / 2.4.1).
  if (facts.hasMainLandmark) {
    checks.push({
      id: 'a11y.landmark-main',
      rule: A11Y_LANDMARK_RULE,
      status: 'pass',
      say: `page has a <main> or role="main" landmark (${A11Y_LANDMARK_RULE})`,
    })
  } else {
    checks.push({
      id: 'a11y.landmark-main',
      rule: A11Y_LANDMARK_RULE,
      status: 'fail',
      at: 'body',
      say: `page has no <main> or role="main" landmark (${A11Y_LANDMARK_RULE})`,
    })
  }

  return checks
}

// -- Pure HTML extractor for deterministic unit tests and offline checks. --

const SKIP_TAGS = new Set(['script', 'style', 'noscript', 'template', 'title', 'svg'])
const NON_LABELLED_INPUT = new Set(['hidden', 'submit', 'reset', 'button', 'image'])
const HEADING_TAG = /^h([1-6])$/

function textContentOf(node: Tree.Node): string {
  if (isText(node)) return node.value
  if (!('childNodes' in node)) return ''
  let out = ''
  for (const child of node.childNodes) {
    if (isElement(child) && (SKIP_TAGS.has(child.tagName) || attributeOf(child, 'hidden') !== undefined)) continue
    out += textContentOf(child)
  }
  return out
}

/** Extracts semantic a11y facts directly from HTML without a browser (mirrors browser `readSemanticA11y`). */
export function extractSemanticHtml(html: string): SemanticA11y {
  const root = bodyOf(pageOf(html))
  const textById = new Map<string, string>()
  const labelFor = new Map<string, boolean>()

  // Pass 1: index element text by id and explicit <label for="..."> associations.
  const indexStack: Tree.Node[] = [root]
  for (let node = indexStack.pop(); node; node = indexStack.pop()) {
    if (isElement(node)) {
      if (SKIP_TAGS.has(node.tagName)) continue
      const id = attributeOf(node, 'id')?.trim()
      if (id) textById.set(id, textContentOf(node).trim())
      if (node.tagName === 'label') {
        const target = attributeOf(node, 'for')?.trim()
        const hasLabelText = textContentOf(node).trim().length > 0 || (attributeOf(node, 'aria-label')?.trim().length ?? 0) > 0
        if (target && hasLabelText) labelFor.set(target, true)
      }
    }
    if ('childNodes' in node) for (let i = node.childNodes.length - 1; i >= 0; i--) indexStack.push(node.childNodes[i]!)
  }

  const unlabelledControls: UnlabelledControl[] = []
  const headings: SemanticHeading[] = []
  let hasMainLandmark = false
  let order = 0

  interface Frame { readonly node: Tree.Node; readonly inLabelWithText: boolean }
  const stack: Frame[] = [{ node: root, inLabelWithText: false }]
  for (let frame = stack.pop(); frame; frame = stack.pop()) {
    const { node, inLabelWithText } = frame
    if (!isElement(node)) continue
    if (SKIP_TAGS.has(node.tagName)) continue
    if (attributeOf(node, 'hidden') !== undefined || attributeOf(node, 'aria-hidden') === 'true') continue
    const styleAttr = attributeOf(node, 'style') ?? ''
    if (/display\s*:\s*none/i.test(styleAttr) || /visibility\s*:\s*hidden/i.test(styleAttr)) continue

    order++
    const tag = node.tagName
    const id = attributeOf(node, 'id')?.trim()
    const at = attributeOf(node, MARK) ?? (id ? `${tag}#${id}` : `${tag}:${order}`)
    const role = attributeOf(node, 'role')?.trim().toLowerCase()

    if (tag === 'main' || role === 'main') hasMainLandmark = true

    const headingMatch = HEADING_TAG.exec(tag)
    if (headingMatch) {
      headings.push({ level: Number(headingMatch[1]), at, text: textContentOf(node).replace(/\s+/g, ' ').trim() })
    } else if (role === 'heading') {
      const level = Number(attributeOf(node, 'aria-level') ?? '2')
      if (Number.isInteger(level) && level >= 1 && level <= 6) {
        headings.push({ level, at, text: textContentOf(node).replace(/\s+/g, ' ').trim() })
      }
    }

    const inputType = tag === 'input' ? (attributeOf(node, 'type')?.trim().toLowerCase() || 'text') : undefined
    const isFormControl = tag === 'select' || tag === 'textarea' || (tag === 'input' && !NON_LABELLED_INPUT.has(inputType!))
    if (isFormControl) {
      const ariaLabel = attributeOf(node, 'aria-label')?.trim() ?? ''
      const labelledBy = (attributeOf(node, 'aria-labelledby') ?? '').trim().split(/\s+/).filter(Boolean)
      const hasLabelledBy = labelledBy.some(ref => (textById.get(ref) ?? '').length > 0)
      const titleAttr = attributeOf(node, 'title')?.trim() ?? ''
      const hasExplicitFor = id !== undefined && labelFor.get(id) === true
      if (!ariaLabel && !hasLabelledBy && !titleAttr && !hasExplicitFor && !inLabelWithText) {
        unlabelledControls.push({ tag, ...(inputType === undefined ? {} : { type: inputType }), at })
      }
    }

    const nextInLabel = inLabelWithText || (tag === 'label' && (textContentOf(node).trim().length > 0 || (attributeOf(node, 'aria-label')?.trim().length ?? 0) > 0))
    for (let i = node.childNodes.length - 1; i >= 0; i--) {
      stack.push({ node: node.childNodes[i]!, inLabelWithText: nextInLabel })
    }
  }

  return { unlabelledControls, headings, hasMainLandmark }
}

/** Deterministic offline semantic a11y audit of an HTML document. */
export const auditSemanticHtml = (html: string): readonly A11yCheck[] => evaluateSemanticA11y(extractSemanticHtml(html))

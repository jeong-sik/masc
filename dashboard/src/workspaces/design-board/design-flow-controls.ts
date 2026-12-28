/** Project controls from the sealed document. Buttons in the parent get the
 * events even in browsers that never call listeners in a scriptless frame.
 * Never dispatch a click to a form, URL, file picker or other author action. */
import { type FlowStep, type FlowTarget, sameTarget } from './design-flow'
import { err, ok, type Result } from '../../lib/result'

const controls = 'summary, input[type="checkbox"], input[type="radio"], button, a[href]'

type Choice = { readonly kind: 'open' | 'close' | 'check' | 'uncheck'; readonly apply: () => boolean }
export interface FlowControl {
  readonly target: FlowTarget
  readonly label: string
  readonly box: DOMRect
  readonly action: Choice | { readonly kind: 'go' }
}

function action(node: HTMLElement): FlowControl['action'] | null {
  if (node.closest('[inert], [aria-disabled="true"]') || node.matches(':disabled')) return null
  switch (node.localName) {
    case 'summary': {
      const details = node.parentElement
      if (details?.localName !== 'details' || details.querySelector(':scope > summary') !== node) return null
      const disclosure = details as HTMLDetailsElement
      const open = !disclosure.open
      return { kind: open ? 'open' : 'close', apply: () => {
        disclosure.open = open
        return disclosure.open === open
      } }
    }
    case 'input': {
      const input = node as HTMLInputElement
      if (input.type === 'radio' && input.checked) return null
      const checked = !input.checked
      return { kind: checked ? 'check' : 'uncheck', apply: () => {
        input.checked = checked
        return input.checked === checked
      } }
    }
    case 'button': case 'a': return { kind: 'go' }
    default: return null
  }
}

function visible(node: HTMLElement): DOMRect | null {
  const doc = node.ownerDocument
  const style = doc.defaultView?.getComputedStyle(node)
  if (!style || style.visibility !== 'visible' || style.pointerEvents === 'none') return null
  const box = node.getBoundingClientRect()
  if (box.width <= 0 || box.height <= 0) return null
  const x = box.left + box.width / 2, y = box.top + box.height / 2
  const hit = doc.elementFromPoint(x, y)
  return hit && node.contains(hit) ? box : null
}

function displayed(node: HTMLElement): { element: HTMLElement; box: DOMRect } | null {
  // A CSS tab often leaves just its label on the screen.
  if (node.localName === 'input') {
    for (const label of (node as HTMLInputElement).labels ?? []) {
      const box = visible(label)
      if (box) return { element: label, box }
    }
  }
  const box = visible(node)
  return box ? { element: node, box } : null
}

export function onPage(doc: Document, page: string): FlowControl[] {
  const ids = new Map<string, number>()
  for (const node of doc.querySelectorAll('[id]')) ids.set(node.id, (ids.get(node.id) ?? 0) + 1)
  return [...doc.querySelectorAll<HTMLElement>(controls)].flatMap((node, index): FlowControl[] => {
    const choice = action(node)
    if (!choice) return []
    const shown = displayed(node)
    if (!shown) return []
    const { element, box } = shown
    const label = node.getAttribute('aria-label')?.trim() || element.innerText?.trim() || node.id || `요소 ${index + 1}`
    const target: FlowTarget = node.id.trim() && ids.get(node.id) === 1
      ? { kind: 'id', id: node.id } : { kind: 'control', index, page }
    return [{ target, label, box, action: choice }]
  })
}

/** Replay only a visible control with the expected effect. Opening an
 * already open disclosure would close it, so it must not advance the cursor. */
export function press(doc: Document, page: string, step: FlowStep): Result<void, string> {
  const button = onPage(doc, page).find(one => sameTarget(one.target, step.target))
  if (!button) return err(`‘${step.label}’을 이 화면에서 누를 수 없습니다.`)
  const { action: effect } = button
  if (effect.kind !== step.kind) return err(`‘${step.label}’의 현재 상태가 다릅니다.`)
  if (effect.kind !== 'go' && !effect.apply()) return err(`‘${step.label}’의 결과를 확인하지 못했습니다.`)
  return ok(undefined)
}

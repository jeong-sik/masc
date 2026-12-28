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
  readonly also: readonly DOMRect[]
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
  if (!style || style.pointerEvents === 'none' || node.closest('[inert]')) return null
  if (!node.checkVisibility({ visibilityProperty: true, opacityProperty: true })) return null
  const box = node.getBoundingClientRect()
  if (box.width <= 0 || box.height <= 0) return null
  const x = box.left + box.width / 2, y = box.top + box.height / 2
  const hit = doc.elementFromPoint(x, y)
  return hit && node.contains(hit) ? box : null
}

function displayed(node: HTMLElement) {
  // A label may wrap the input, stand beside it, or be the only visible
  // part of a CSS tab. They are different ways to press one control.
  const labels = node.localName === 'input' ? (node as HTMLInputElement).labels : null
  const pieces = [...(labels ?? []), node].flatMap(element => {
    const box = visible(element)
    return box ? [{ element, box }] : []
  })
  const [first, ...rest] = pieces
  if (!first) return null
  const { box } = first
  const also = rest.map(part => part.box).filter(other =>
    other.left < box.left || other.top < box.top || other.right > box.right || other.bottom > box.bottom)
  return { ...first, also }
}

export function onPage(doc: Document, page: string, wanted?: FlowTarget): FlowControl[] {
  const ids = new Map<string, number>()
  for (const node of doc.querySelectorAll('[id]')) ids.set(node.id, (ids.get(node.id) ?? 0) + 1)
  const result: FlowControl[] = []
  for (const [index, node] of doc.querySelectorAll<HTMLElement>(controls).entries()) {
    // Count ids and index all controls, including hidden and disabled ones.
    // A replay only needs to measure and hit-test its recorded target.
    const target: FlowTarget = node.id.trim() && ids.get(node.id) === 1
      ? { kind: 'id', id: node.id } : { kind: 'control', index, page }
    if (wanted && !sameTarget(target, wanted)) continue
    const choice = action(node)
    if (!choice) continue
    const shown = displayed(node)
    if (!shown) continue
    const { element, box, also } = shown
    const label = node.getAttribute('aria-label')?.trim() || element.innerText?.trim() || node.id.trim() || `요소 ${index + 1}`
    result.push({ target, label, box, also, action: choice })
    if (wanted) break
  }
  return result
}

/** Replay only a visible control with the expected effect. Opening an
 * already open disclosure would close it, so it must not advance the cursor. */
export function press(doc: Document, page: string, step: FlowStep): Result<void, string> {
  const [button] = onPage(doc, page, step.target)
  if (!button) return err(`‘${step.label}’을 이 화면에서 누를 수 없습니다.`)
  const { action: effect } = button
  if (effect.kind !== step.kind) return err(`‘${step.label}’의 현재 상태가 다릅니다.`)
  if (effect.kind !== 'go' && !effect.apply()) return err(`‘${step.label}’의 결과를 확인하지 못했습니다.`)
  return ok(undefined)
}

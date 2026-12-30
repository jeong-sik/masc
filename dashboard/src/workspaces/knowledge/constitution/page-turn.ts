import { Component, createRef } from 'react'
import { html } from '../../../lib/html'

type Position = { index: number; past: boolean }
type Turn = { direction: 'back' | 'next'; left: HTMLElement; right: HTMLElement }

// Copy only the two printed faces. No React handlers, Board subscriptions
// or seats travel with them. The live reverse side can still receive a reply.
function printedFace(page: HTMLElement) {
  const copy = page.cloneNode(true) as HTMLElement
  for (const node of copy.querySelectorAll('[id]')) node.removeAttribute('id')
  const selected = page.querySelector('select')
  const printed = copy.querySelector('select')
  if (selected && printed) printed.selectedIndex = selected.selectedIndex
  return copy
}

// The angle changes after the router commits, but the ink has to be
// captured *before* React replaces the outgoing article and discussion.
export class PageTurn extends Component<Position, unknown, Turn | null> {
  private readonly outgoing = createRef<HTMLDivElement>()

  getSnapshotBeforeUpdate(from: Position): Turn | null {
    const { past, index } = this.props
    if (from.past === past && from.index === index) return null
    const holder = this.outgoing.current
    if (!holder || getComputedStyle(holder).display !== 'contents') return null
    const spread = holder.parentElement
    const left = spread?.querySelector<HTMLElement>(':scope > .cb-left')
    const right = spread?.querySelector<HTMLElement>(':scope > .cb-right')
    if (!left || !right) return null
    const earlier = from.past !== past ? past : index < from.index
    return { direction: earlier ? 'back' : 'next', left: printedFace(left), right: printedFace(right) }
  }

  componentDidUpdate(_from: Position, _state: unknown, turn?: Turn | null) {
    const holder = this.outgoing.current
    const spread = holder?.parentElement
    if (!holder || !spread || !turn) return
    if (holder.hasChildNodes()) {
      // Two quick clicks can turn the same live face twice. End its old
      // animation before reusing it, even if the direction didn't change.
      delete spread.dataset.turn
      holder.replaceChildren()
      if (getComputedStyle(holder).display !== 'contents') return
    }
    holder.append(turn.left, turn.right)
    spread.dataset.turn = turn.direction
    const front = turn.direction === 'next' ? turn.right : turn.left
    const rotation = front.getAnimations().find(a => a instanceof CSSAnimation && a.animationName === 'cb-turn')
    const clear = () => {
      if (front.parentElement !== holder) return
      holder.replaceChildren()
      delete spread.dataset.turn
    }
    if (rotation) void rotation.finished.then(clear, clear)
    else clear()
  }

  render() {
    return html`<div ref=${this.outgoing} className="cb-outgoing" inert aria-hidden="true" />`
  }
}

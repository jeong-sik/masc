/** Keeps the focus near where it was when what had it is gone, as the button of an order that was removed. */

import { useCallback, useRef, type FocusEvent } from 'react'

const FOCUSABLE = 'button:not(:disabled), input:not(:disabled), [tabindex="0"]'

/** What takes the focus in a part of the screen: what is marked for it, or else the first thing that can. */
const homeOf = (part: Element): HTMLElement | null =>
  part.querySelector<HTMLElement>('[data-focus-home]') ?? part.querySelector<HTMLElement>(FOCUSABLE)

/** An element and everything it lies in, up to `root`. Empty for one that is outside, such as an entry of an open menu. */
function pathTo(element: Element, root: Element): readonly Element[] {
  const path: Element[] = []
  for (let at: Element | null = element; at; at = at.parentElement) {
    path.push(at)
    if (at === root) return path
  }
  return []
}

/** The same account where it is drawn now. It is another element there. */
function movedTo(root: Element, part: Element): Element | null {
  const account = part.getAttribute('data-account')
  return account === null ? null : root.querySelector(`[data-account="${CSS.escape(account)}"]`)
}

/** Puts the focus by the element that had it last, once that is gone and nothing else took it. `path` is what it lay in. */
function giveOn([last, ...around]: readonly Element[]): void {
  const root = around.at(-1)
  if (!last || !root || last.isConnected || document.activeElement !== document.body) return
  for (const part of around) {
    const next = part.isConnected ? part : movedTo(root, part)
    const home = next && homeOf(next)
    if (home) return home.focus({ preventScroll: true })
  }
}

/** The props of the element whose parts can go away, whichever component inside it takes them away. */
export function useFocusKept() {
  /** What had the focus last, with what it lay in. Empty once the person has put the focus nowhere. */
  const had = useRef<readonly Element[]>([])
  const ref = useCallback((root: HTMLElement) => {
    const watch = new MutationObserver(() => giveOn(had.current))
    watch.observe(root, { childList: true, subtree: true })
    return () => watch.disconnect()
  }, [])
  return {
    ref,
    onFocusCapture: ({ target, currentTarget }: FocusEvent<HTMLElement>) => {
      const path = pathTo(target, currentTarget)
      if (path.length > 0) had.current = path
    },
    // React hears no blur of what it takes away itself.
    onBlurCapture: ({ relatedTarget }: FocusEvent<HTMLElement>) => { if (relatedTarget === null) had.current = [] },
  }
}

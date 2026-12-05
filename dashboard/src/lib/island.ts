// A React tree of its own inside DOM that React did not render: a slot in
// rendered markdown, or a host element appended to document.body.

import type { ReactNode } from 'react'
import { flushSync } from 'react-dom'
import { createRoot } from 'react-dom/client'

export interface Island {
  /**
   * Shows `node` in place of whatever the island showed before. The island is
   * drawn when the code that called `render` has returned, before the browser
   * paints again.
   */
  render(node: ReactNode): void
  /** Takes the island out of the document and stops its effects. */
  remove(): void
}

/**
 * Starts an island as the last child of `parent`.
 *
 * The island renders into an element of its own, not into `parent`. Islands
 * are removed from effect cleanups, which run while React is committing
 * another tree, and React finishes unmounting a root only after that commit.
 * Until then it still expects to find the nodes it rendered. Because those
 * nodes sit in the island's own element, the caller may empty or refill
 * `parent` right after `remove()` returns.
 *
 * `render` is called from effects too. `root.render` alone would leave the
 * drawing to React's scheduler, which may let the browser paint first: a code
 * block whose source was just hidden would show as an empty gap for a frame.
 * React cannot draw synchronously while it runs an effect, so the island is
 * drawn in a microtask, which runs before the next paint.
 */
export function createIsland(parent: Element): Island {
  const container = document.createElement('div')
  // Layout treats the island's children as children of `parent`.
  container.style.display = 'contents'
  parent.append(container)
  const root = createRoot(container)
  let removed = false
  return {
    render: (node) => {
      queueMicrotask(() => {
        if (!removed) flushSync(() => root.render(node))
      })
    },
    remove: () => {
      removed = true
      container.remove()
      queueMicrotask(() => root.unmount())
    },
  }
}

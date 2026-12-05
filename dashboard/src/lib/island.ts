// A React tree of its own inside DOM that React did not render: a slot in
// rendered markdown, or a host element appended to document.body.

import type { ReactNode } from 'react'
import { createRoot } from 'react-dom/client'

export interface Island {
  /** Shows `node` in place of whatever the island showed before. */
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
 */
export function createIsland(parent: Element): Island {
  const container = document.createElement('div')
  // Layout treats the island's children as children of `parent`.
  container.style.display = 'contents'
  parent.append(container)
  const root = createRoot(container)
  return {
    render: (node) => root.render(node),
    remove: () => {
      container.remove()
      queueMicrotask(() => root.unmount())
    },
  }
}

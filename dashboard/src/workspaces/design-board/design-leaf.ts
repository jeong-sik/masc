/** A draft where it is small: one leaf of a bundle, or a sheet of its own. */

import { computed, type ReadonlySignal } from '@preact/signals-react'
import { useEffect, useLayoutEffect, useRef, type ReactNode, type RefObject } from 'react'
import { html } from '../../lib/html'
import type { Shot } from './design-answers'
import type { Picture, Shelf } from './design-pictures'

// A picture can occur on many cards. Only the full-size page has a
// progress bar. Its copies need a notification on completion or failure.
type Settled = Exclude<Picture, { kind: 'coming' }> | null
const results = new WeakMap<ReadonlySignal<Picture>, ReadonlySignal<Settled>>()

export function received(file: ReadonlySignal<Picture>): Settled {
  let result = results.get(file)
  if (!result) {
    result = computed(() => {
      const picture = file.value
      return picture.kind === 'coming' ? null : picture
    })
    results.set(file, result)
  }
  return result.value
}

/** The words around it name the draft, so the picture has no name of its own. */
export function Leaf({ shelf, shot, children }: { shelf: Shelf; shot: Shot | undefined; children?: ReactNode }) {
  const picture = shot === undefined ? undefined : received(shelf.picture(shot.picture))
  return html`
    <span
      className="db-leaf" data-coming=${picture === null || undefined} data-sha=${shot?.picture}
      style=${{ background: (window as any).__mode==='bg'&&picture?.kind==='here'?'url('+picture.url+') center top/100% auto no-repeat':undefined, aspectRatio: shot === undefined ? undefined : `${shot.width} / ${shot.height}` }}
    >
      ${picture?.kind === 'here' && html`<img decoding=${(window as any).__mode==='late'?'async':undefined} loading=${(window as any).__mode==='lazy'?'lazy':undefined} src=${picture.url} alt="" style=${(window as any).__mode==='bg'?{display:'none'}:undefined} draggable=${false} />`}
      ${picture?.kind === 'failed' && html`<span>${picture.say}</span>`}
      ${children}
    </span>`
}

const places = new Map<string, number>()

/** What the person scrolls. Whoever comes back from something that lies on it finds it at the same place. */
export function useTable(name: string) {
  const table = useRef<HTMLDivElement>(null)
  useLayoutEffect(() => { table.current?.scrollTo({ top: places.get(name) ?? 0, behavior: 'instant' }) }, [name])
  return { table, onScroll() { if (table.current !== null) places.set(name, table.current.scrollTop) } }
}

/** Scrolling changes the worker's queue, not the list of cards. The leaves
 *  subscribe to their own picture, so a finished download paints just its copies. */
export function useNear(table: RefObject<HTMLElement | null>, shelf: Pick<Shelf, 'want'>): void {
  useEffect(() => {
    const root = table.current
    if (!root) return
    const visible = new Set<Element>()
    let wanted: readonly string[] = []
    let drop: (() => void) | undefined
    let active = true
    const update = () => {
      // An earlier leaf can come back above a later one. Only order the
      // nearby elements, without measuring them or walking the whole table.
      const ordered = [...visible].sort((a, b) =>
        a.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING ? -1 : 1)
      const next = [...new Set(ordered.flatMap(leaf => leaf.getAttribute('data-sha') ?? []))]
      if (next.length === wanted.length && next.every((sha, i) => sha === wanted[i])) return
      drop?.()
      wanted = next
      drop = next.length ? shelf.want(next) : undefined
    }
    const watcher = new IntersectionObserver(entries => {
      if (!active || ((window as any).__mode==='noWatch'&&wanted.length)) return
      for (const { target, isIntersecting } of entries) {
        if (isIntersecting && root.contains(target) && target.hasAttribute('data-sha')) visible.add(target)
        else visible.delete(target)
      }
      update()
    }, { root, rootMargin: '100% 0px' })
    const leaves = (node: Node, visit: (leaf: Element) => void) => {
      if (!(node instanceof Element)) return
      if (node.hasAttribute('data-sha')) visit(node)
      for (const child of node.querySelectorAll('[data-sha]')) visit(child)
    }
    const watch = (leaf: Element) => watcher.observe(leaf)
    // Filtering can replace a card with one showing the same picture.
    // Conversely a new draft can replace the picture on the very same card.
    const changes = new MutationObserver(records => {
      if (!active) return
      let changed = false
      const forget = (leaf: Element) => {
        watcher.unobserve(leaf)
        if (visible.delete(leaf)) changed = true
      }
      for (const record of records) {
        if (record.type === 'attributes' && record.target instanceof Element) {
          const leaf = record.target
          if (!root.contains(leaf) || !leaf.hasAttribute('data-sha')) forget(leaf)
          else if (visible.has(leaf)) changed = true
          else watch(leaf)
        }
        for (const node of record.removedNodes) leaves(node, leaf => {
          if (!root.contains(leaf)) forget(leaf)
          else if (visible.has(leaf)) changed = true
        })
        for (const node of record.addedNodes) if (root.contains(node)) leaves(node, watch)
      }
      if (changed) update()
    })
    changes.observe(root, { childList: true, subtree: true, attributes: true, attributeFilter: ['data-sha'] })
    leaves(root, watch)
    return () => {
      active = false
      changes.disconnect()
      watcher.disconnect()
      drop?.()
    }
  }, [table, shelf])
}

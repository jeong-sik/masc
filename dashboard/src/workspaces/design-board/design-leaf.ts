/** A draft where it is small: one leaf of a bundle, or a sheet of its own. */

import { useEffect, useLayoutEffect, useRef, useState, type ReactNode, type RefObject } from 'react'
import { html } from '../../lib/html'
import type { Shot } from './design-answers'
import type { Shelf } from './design-pictures'

/** The words around it name the draft, so the picture has no name of its own. */
export function Leaf({ shelf, shot, children }: { shelf: Shelf; shot: Shot | undefined; children?: ReactNode }) {
  const picture = shot === undefined ? undefined : shelf.picture(shot.picture).value
  return html`
    <span
      className="db-leaf" data-coming=${picture?.kind === 'coming' || undefined} data-sha=${shot?.picture}
      style=${{ aspectRatio: shot === undefined ? undefined : `${shot.width} / ${shot.height}` }}
    >
      ${picture?.kind === 'here' && html`<img src=${picture.url} alt="" draggable=${false} />`}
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

/** Which of these pictures the person has come near to, by less than a screen. */
export function useNear(table: RefObject<HTMLElement | null>, shas: readonly string[]): readonly string[] {
  const [near, setNear] = useState<ReadonlySet<string>>(new Set())
  const all = shas.join()
  useEffect(() => {
    // A round and a design card can show the same picture. Stop asking for
    // its remaining pieces only when the last visible copy has left.
    const visible = new Map<Element, string>()
    let active = true
    const watcher = new IntersectionObserver((entries) => {
      if (!active) return
      for (const { target, isIntersecting } of entries) {
        const sha = target.getAttribute('data-sha')
        if (isIntersecting && sha) visible.set(target, sha)
        else visible.delete(target)
      }
      setNear(new Set(visible.values()))
    }, { root: table.current, rootMargin: '100% 0px' })
    for (const leaf of table.current?.querySelectorAll('[data-sha]') ?? []) watcher.observe(leaf)
    return () => { active = false; watcher.disconnect() }
  }, [table, all])
  return [...new Set(shas.filter(sha => near.has(sha)))]
}

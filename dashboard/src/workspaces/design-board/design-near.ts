/**
 * The page of a draft, over its picture. A picture has so many points and no more, and whoever comes nearer sees it soft.
 * Then the page itself lies there, and this browser draws it at the size that it is looked at. The picture stays below: it
 * is there at once, and it stays alone where the page comes out in another way than the engine drew it.
 *
 * Three locks see to it that a page does nothing here. Its sandbox lets no script run, no form go out, no window open, and
 * no `<meta http-equiv="refresh">` lead away. Its own policy lets no script run either, and nothing in that is not inside it
 * (SEALED in tools/design/src/compose.ts). And the engine has taken every script and every refresh out of it. A page that led
 * away all the same would be one that the board cannot read, and so its picture would stay alone.
 *
 * The sandbox allows the same origin and nothing else, because the board reads the page and scrolls it from outside. A page
 * that was allowed scripts besides could take its sandbox away, and follow a refresh: never add that.
 */

import { useEffect, useLayoutEffect, useMemo, useRef, useState, useSyncExternalStore } from 'react'
import './design-near.css'
import { readDashboardStyleNonce, withStyleNonce } from '../../lib/artifact-html-foundation'
import { html } from '../../lib/html'
import { err } from '../../lib/result'
import type { Shot } from './design-answers'
import { received } from './design-leaf'
import { partsOf, shared, type Part } from './design-lie'
import type { DraftPage, Shelf } from './design-pictures'
import { bringToRest, screenOf, showFrom, type Still } from './design-still'

/** What is just out of sight is there, too, for whoever scrolls on. */
const BEYOND = '50% 0px'

/** A window that is moved to a sharper screen keeps its size, so that nothing else tells of it. */
function followRatio(changed: () => void): () => void {
  const end = new AbortController()
  const follow = () => {
    window.matchMedia(`(resolution: ${window.devicePixelRatio}dppx)`)
      .addEventListener('change', () => { follow(); changed() }, { once: true, signal: end.signal })
  }
  follow()
  return () => end.abort()
}

/** Fingers on a touch screen make all of the dashboard larger. */
function followFingers(changed: () => void): () => void {
  const { visualViewport } = window
  visualViewport?.addEventListener('resize', changed)
  return () => visualViewport?.removeEventListener('resize', changed)
}

/** One window of the page. It is as high as the window of its frame: the page is laid out by that height. */
function PageWindow({ text, shot, part: { from, to, scroll }, scale, zoom, onDiffer }: {
  text: string; shot: Shot; part: Part; scale: number; zoom: number; onDiffer: (why: string) => void
}) {
  const frame = useRef<HTMLIFrameElement>(null)
  const [still, setStill] = useState<Still | null>(null)
  const { width, height, dark } = screenOf(shot)
  const load = async () => {
    const view = frame.current?.contentWindow
    if (!view) return
    const came = await bringToRest(view, shot).catch((error: unknown) => err(String(error)))
    // It was taken away meanwhile, and a window that is nowhere has no size.
    if (frame.current === null) return
    if (came.ok) setStill(came.value)
    else onDiffer(came.error)
  }
  useLayoutEffect(() => {
    if (still === null) return
    const preview = frame.current?.contentDocument
    if (!preview) return
    // WebKit decides whether to dispatch a wheel turn from the layer under
    // the pointer. The preview has a separate document even when inert.
    // Reserve modified turns for the stage and keep the preview at its scale.
    const preventPreviewZoom = (event: WheelEvent) => {
      if (event.ctrlKey || event.metaKey) event.preventDefault()
    }
    preview.addEventListener('wheel', preventPreviewZoom, { passive: false })
    return () => preview.removeEventListener('wheel', preventPreviewZoom)
  }, [still])
  useLayoutEffect(() => {
    if (still !== null && !showFrom(still, scroll)) onDiffer(`it does not scroll to ${scroll}px`)
  }, [still, scroll])
  return html`
    <div
      className="db-near-window"
      style=${{ top: from * scale, width: width * scale, height: (to - from) * scale, visibility: still === null ? 'hidden' : undefined }}
    >
      <iframe
        ref=${frame} sandbox="allow-same-origin" srcDoc=${text} inert=${true} tabIndex=${-1} onLoad=${load}
        style=${{
          width, height, zoom, colorScheme: dark ? 'dark' : 'light',
          transform: `scale(${scale / zoom}) translateY(${(100 * (scroll - from)) / height}%)`,
        }}
      />
    </div>`
}

function PageWindows({ text, shot, scale, zoom, onDiffer }: {
  text: string; shot: Shot; scale: number; zoom: number; onDiffer: (why: string) => void
}) {
  const layer = useRef<HTMLDivElement>(null)
  const [windows, setWindows] = useState<readonly number[]>([])
  const parts = partsOf(shot.height, screenOf(shot).height)
  // A page in an iframe is under the policy of the dashboard, too, which knows the styles that it lets in by a mark. The
  // page is read whole for that, and so not for a draft that is out of sight.
  const isSeen = windows.length > 0
  const marked = useMemo(() => (isSeen ? withStyleNonce(text, readDashboardStyleNonce()) : ''), [text, isSeen])
  useEffect(() => {
    const node = layer.current
    if (node === null) return
    const near = new Set<number>()
    const watcher = new IntersectionObserver((entries) => {
      for (const { isIntersecting, target } of entries) {
        const part = Number((target as HTMLElement).dataset.part)
        if (isIntersecting) near.add(part)
        else near.delete(part)
      }
      setWindows(had => shared(had, [...near]))
    }, { root: node.closest('.db-stage'), rootMargin: BEYOND })
    for (const part of node.querySelectorAll('[data-part]')) watcher.observe(part)
    return () => watcher.disconnect()
  }, [])
  const share = (rows: number) => `${(100 * rows) / shot.height}%`
  return html`
    <div className="db-near" ref=${layer} aria-hidden="true">
      ${parts.map(({ from, to }, part) => html`
        <i key=${from} data-part=${part} style=${{ top: share(from), height: share(to - from) }} />`)}
      ${windows.map((part, index) => html`
        <${PageWindow}
          key=${index} text=${marked} shot=${shot} part=${parts[part]} scale=${scale} zoom=${zoom} onDiffer=${onDiffer}
        />`)}
    </div>`
}

/** The pictures whose page came out in another way in this browser. It would do so again. */
const alone = new Set<string>()

export function Near({ shelf, page, shot, scale }: { shelf: Shelf; page: DraftPage; shot: Shot; scale: number }) {
  const picture = received(shelf.picture(shot.picture))
  const file = received(shelf.picture(page.sha))
  const [isAlone, setAlone] = useState(() => alone.has(shot.picture))
  const ratio = useSyncExternalStore(followRatio, () => window.devicePixelRatio)
  // The engine lays a page out at one point for a pixel. Chrome lays out in the points of the screen, and where a pixel has
  // two, lines can break elsewhere. So the page is laid out as if it had one (`zoom`), and drawn at its size after that
  // (`transform`). Another browser can lay out in pixels on every screen: what comes out wrong with the zoom is tried without it.
  const [isZoomed, setZoomed] = useState(true)
  const zoom = isZoomed ? 1 / ratio : 1
  const points = picture?.kind === 'here' ? picture.points : undefined
  const isNear = useSyncExternalStore(followFingers, () => points !== undefined
    && shot.width * scale * ratio * (window.visualViewport?.scale ?? 1) > points)

  const tell = (why: string) => {
    console.warn(`[design-board] ${page.design}/${page.draft} at ${shot.frame} is shown as its picture alone: ${why}`)
  }
  const lost = isNear && file?.kind === 'failed' ? file.say : null
  useEffect(() => { if (lost !== null) tell(lost) }, [lost])
  const differ = (why: string) => {
    if (alone.has(shot.picture)) return
    if (zoom !== 1) {
      setZoomed(false)
      return
    }
    alone.add(shot.picture)
    tell(why)
    setAlone(true)
  }

  if (!isNear || isAlone || file?.kind !== 'here' || file.text === undefined) return null
  return html`<${PageWindows} key=${`${ratio} ${zoom}`} text=${file.text} shot=${shot} scale=${scale} zoom=${zoom} onDiffer=${differ} />`
}

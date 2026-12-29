import type { model, rendering } from '@coderline/alphatab'
import {
  layoutScore, measureScoreRenderWidth, resolveAlphaTabThemePalette,
  type AlphaTabModule, type ScoreProfileChoice, type ScoreView,
} from '../../components/common/alphatab-score'
import { sanitizeFragment } from '../../lib/dompurify'

const svgNamespace = 'http://www.w3.org/2000/svg'
type Part = rendering.RenderFinishedEventArgs
type Sheet = ReturnType<typeof layoutScore>

// The studio positions these roots once, using fractional page coordinates.
// Keep them stable when a jump, playback or a resize reveals another system.
function frame(part: Part) {
  const node = document.createElementNS(svgNamespace, 'svg')
  // AlphaTab rounds its SVG dimensions down, including at fractional zoom.
  node.setAttribute('width', Math.trunc(part.width) + 'px')
  node.setAttribute('height', Math.trunc(part.height) + 'px')
  return node
}

function readSvg(raw: string) {
  const clean = sanitizeFragment(raw)
  const svg = clean?.firstElementChild
  if (!svg || svg.namespaceURI !== svgNamespace || svg.localName !== 'svg' || svg.nextElementSibling)
    throw new Error('악보의 SVG를 읽지 못했습니다.')
  return svg
}

type System = { node: SVGSVGElement; part: Part; distance: number; prepared?: Element }

function pendingScore(target: HTMLElement, sheet: Sheet) {
  const systems: System[] = sheet.parts.map(part => ({ node: frame(part), part, distance: 0 }))
  const pending = new Set(systems)
  const nearby: System[] = []
  function page(onFragment?: (x: number, y: number) => void) {
    const fragment = document.createDocumentFragment()
    for (const { node, part } of systems) {
      fragment.append(node)
      onFragment?.(part.x, part.y)
    }
    return fragment
  }

  function fill(system: System) {
    const { node, part } = system
    const svg = system.prepared ?? readSvg(sheet.svg(part))
    for (const attr of svg.attributes) node.setAttribute(attr.name, attr.value)
    node.replaceChildren(...svg.childNodes)
    pending.delete(system)
  }

  // A jump or resize needs the visible notation immediately. Rebuild the
  // one-viewport margin from the current position, including horizontal TAB.
  function reveal(all = false) {
    const { scrollLeft: x, scrollTop: y, clientWidth: w, clientHeight: h } = target
    nearby.length = 0
    for (const system of pending) {
      const { part } = system
      const dx = Math.max(0, x - (part.x + part.width), part.x - (x + w))
      const dy = Math.max(0, y - (part.y + part.height), part.y - (y + h))
      if (all || (dx === 0 && dy === 0)) fill(system)
      else if (w && h && dx <= w && dy <= h) {
        system.distance = dx + dy
        nearby.push(system)
      }
    }
    nearby.sort((a, b) => b.distance - a.distance)
  }

  function prepare() {
    const next = nearby.at(-1)
    if (next) next.prepared ??= readSvg(sheet.svg(next.part))
  }

  function present() {
    const next = nearby.pop()
    if (next) fill(next)
  }

  return {
    page, reveal, prepare, present,
    get remaining() { return pending.size },
    get nearest() { return nearby.at(-1) },
  }
}

interface Original {
  target: HTMLElement
  score: model.Score
  track: number
  style: string
}

function sameLayout(a: Original, b: Original) {
  return a.target === b.target && a.score === b.score && a.style === b.style
}

interface PreviousTrack {
  original: Original
  sheet: Sheet
  notation: ReturnType<typeof pendingScore>
  bars: Map<number, rendering.Bounds>
}

export function studioScoreRenderer(engine: AlphaTabModule, signal: AbortSignal) {
  // One suspended layout, owned by the open original. It has no live
  // callbacks. A third track, a redraw or closing the viewer releases it.
  let previous: PreviousTrack | undefined
  function forget() {
    previous?.sheet.destroy()
    previous = undefined
  }
  const active = new Map<HTMLElement, {
    ownsPage: () => boolean
    reveal: () => void
    close: (incoming?: Original) => void
  }>()
  const resize = typeof ResizeObserver === 'undefined' ? null : new ResizeObserver(entries => {
    for (const { target } of entries) {
      if (!(target instanceof HTMLElement)) continue
      active.get(target)?.reveal()
    }
  })
  signal.addEventListener('abort', () => {
    for (const score of active.values()) score.close()
    forget()
    resize?.disconnect()
  }, { once: true })

  return function drawScore(
    target: HTMLElement,
    score: model.Score,
    track: number,
    profile: ScoreProfileChoice,
    onBeat?: (bounds: rendering.BeatBounds) => void,
    onFragment?: (x: number, y: number) => void,
    view?: ScoreView,
  ) {
    signal.throwIfAborted()
    // A synchronous clear and reopen can precede mutation delivery.
    const current = active.get(target)
    if (current && !current.ownsPage()) current.close()
    const width = measureScoreRenderWidth(target), palette = resolveAlphaTabThemePalette(target)
    // Edited previews can change the score in place or require a new beat
    // traversal. Only the read-only original switches parts of the same score.
    const original = target.dataset.el === 'score' && !onBeat && !view
      ? { target, score, track, style: JSON.stringify([width, profile, palette]) } : undefined
    const saved = previous && original && sameLayout(previous.original, original)
      && previous.original.track === track ? previous : undefined
    if (saved) previous = undefined
    const bars = saved?.bars ?? new Map<number, rendering.Bounds>()
    const sheet = saved?.sheet ?? layoutScore(engine, score, width, profile,
      palette, track, (index, box) => bars.set(index, box), onBeat, view)

    try {
      const next = saved?.notation ?? pendingScore(target, sheet)
      const page = next.page(onFragment)
      next.reveal(!resize)
      const first = page.firstElementChild
      active.get(target)?.close(next.remaining ? original : undefined)
      target.replaceChildren(page)
      if (next.remaining && resize) {
        const ownsPage = () => target.isConnected && first?.parentElement === target
        // Clearing a fixed-size preview need not resize or scroll it. Watch
        // only the host, so painting a system never triggers this callback.
        const children = new MutationObserver(() => {
          if (!ownsPage()) close()
        })
        let frameId: number | undefined
        let timer: number | undefined
        const close = (incoming?: Original) => {
          if (frameId !== undefined) cancelAnimationFrame(frameId)
          if (timer !== undefined) window.clearTimeout(timer)
          children.disconnect()
          resize.unobserve(target)
          target.removeEventListener('scroll', reveal)
          active.delete(target)
          if (original && incoming && incoming.track !== original.track && sameLayout(original, incoming) && ownsPage()) {
            forget()
            previous = { original, sheet, notation: next, bars }
          } else {
            if (previous?.original.target === target) forget()
            sheet.destroy()
          }
        }
        // A scroll or frame can arrive before the mutation observer.
        const update = (draw: () => void) => {
          if (!ownsPage()) {
            close()
            return
          }
          try {
            draw()
            if (!next.remaining) close()
            else schedule()
          } catch (error) {
            close()
            const alert = document.createElement('p')
            alert.setAttribute('role', 'alert')
            alert.textContent = error instanceof Error ? error.message : '악보를 그리지 못했습니다.'
            target.replaceChildren(alert)
          }
        }
        const reveal = () => update(next.reveal)
        // Give the current frame to the viewport. Engrave and sanitize one
        // neighbour in a later task, then attach it at a frame boundary.
        // Both steps use the latest queue without another layout read.
        const schedule = () => {
          if (!next.nearest || frameId !== undefined || timer !== undefined) return
          frameId = requestAnimationFrame(() => {
            frameId = undefined
            if (!ownsPage()) {
              close()
              return
            }
            if (!next.nearest) return
            if (next.nearest.prepared) update(next.present)
            else timer = window.setTimeout(() => {
              timer = undefined
              update(next.prepare)
            }, 0)
          })
        }
        active.set(target, { ownsPage, reveal, close })
        children.observe(target, { childList: true })
        target.addEventListener('scroll', reveal, { passive: true })
        resize.observe(target)
        schedule()
      } else sheet.destroy()
      // The viewer may expand a multi-measure rest into individual boxes.
      return original ? new Map(bars) : bars
    } catch (error) {
      sheet.destroy()
      throw error
    }
  }
}

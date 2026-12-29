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
const drawn=new WeakMap<Part,SVGSVGElement>()
function frame(part: Part) {
  const hit=drawn.get(part)
  if(hit)return hit
  const node = document.createElementNS(svgNamespace, 'svg')
  // AlphaTab rounds its SVG dimensions down, including at fractional zoom.
  node.setAttribute('width', Math.trunc(part.width) + 'px')
  node.setAttribute('height', Math.trunc(part.height) + 'px')
  if((window as any).__mode==='systems')drawn.set(part,node)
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

function pendingScore(target: HTMLElement, sheet: Sheet, onFragment?: (x: number, y: number) => void) {
  const pending = new Set<System>()
  const nearby: System[] = []
  const page = document.createDocumentFragment()
  for (const part of sheet.parts) {
    const node = frame(part)
    if(!node.hasChildNodes())pending.add({ node, part, distance: 0 })
    page.append(node)
    onFragment?.(part.x, part.y)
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

export function studioScoreRenderer(engine: AlphaTabModule, signal: AbortSignal) {
  const ledger=new Map<string,any>()
  const active = new Map<HTMLElement, { reveal: () => void; close: () => void }>()
  const resize = typeof ResizeObserver === 'undefined' ? null : new ResizeObserver(entries => {
    for (const { target } of entries) {
      if (!(target instanceof HTMLElement)) continue
      active.get(target)?.reveal()
    }
  })
  signal.addEventListener('abort', () => {
    for (const score of active.values()) score.close()
    resize?.disconnect()
    for(const r of ledger.values())r.sheet.destroy()
    ledger.clear()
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
    const mode=(window as any).__mode
    const phase=performance.now()
    const width=measureScoreRenderWidth(target),palette=resolveAlphaTabThemePalette(target)
    const key = JSON.stringify([track,profile,width,palette])
    const t0=performance.now()
    let entry=ledger.get(key)
    if(entry?.score!==score||mode==='control')entry=undefined
    if(!entry){
      const bars = new Map<number, rendering.Bounds>()
      const part=layoutScore(engine, score, width, profile, palette, track,
        (index, box) => bars.set(index, box), onBeat, view)
      const svgCache=new Map<Part,string>()
      const sheet=mode==='strings'?{...part,svg(p:Part){let raw=svgCache.get(p);if(!raw){raw=part.svg(p);svgCache.set(p,raw)}return raw}}:part
      entry={score,bars,sheet}
      if(mode!=='control'){
        if(ledger.size>=2){
          const old=ledger.keys().next().value
          ledger.get(old).sheet.destroy()
          ledger.delete(old)
        }
        ledger.set(key,entry)
      }
    }else{
      ledger.delete(key)
      ledger.set(key,entry)
    }
    const t1=performance.now()
    const bars=entry.bars
    const sheet=mode==='control'?entry.sheet:{...entry.sheet,destroy:()=>{}}
    const stat=[+(t0-phase).toFixed(1),+(t1-t0).toFixed(1)]
    ;(window as any).__timed?.push(stat)
    try {
      const next = pendingScore(target, sheet, onFragment)
      next.reveal(!resize)
      stat.push(+(performance.now()-t1).toFixed(1))
      const first = next.page.firstElementChild
      active.get(target)?.close()
      target.replaceChildren(next.page)
      if (next.remaining && resize) {
        const ownsPage = () => target.isConnected && first?.parentElement === target
        // Clearing a fixed-size preview need not resize or scroll it. Watch
        // only the host, so painting a system never triggers this callback.
        const children = new MutationObserver(() => {
          if (!ownsPage()) close()
        })
        let frameId: number | undefined
        let timer: number | undefined
        const close = () => {
          if (frameId !== undefined) cancelAnimationFrame(frameId)
          if (timer !== undefined) window.clearTimeout(timer)
          children.disconnect()
          resize.unobserve(target)
          target.removeEventListener('scroll', reveal)
          active.delete(target)
          sheet.destroy()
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
            if (!next.nearest) return
            if (next.nearest.prepared) update(next.present)
            else timer = window.setTimeout(() => {
              timer = undefined
              update(next.prepare)
            }, 0)
          })
        }
        active.set(target, { reveal, close })
        children.observe(target, { childList: true })
        target.addEventListener('scroll', reveal, { passive: true })
        resize.observe(target)
        schedule()
      } else sheet.destroy()
      return bars
    } catch (error) {
      sheet.destroy()
      throw error
    }
  }
}

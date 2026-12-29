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

function paint(node: SVGSVGElement, raw: string) {
  const clean = sanitizeFragment(raw)
  const svg = clean?.firstElementChild
  if (!svg || svg.namespaceURI !== svgNamespace || svg.localName !== 'svg' || svg.nextElementSibling)
    throw new Error('악보의 SVG를 읽지 못했습니다.')
  for (const attr of svg.attributes) node.setAttribute(attr.name, attr.value)
  node.replaceChildren(...svg.childNodes)
}

function pendingScore(target: HTMLElement, sheet: Sheet, onFragment?: (x: number, y: number) => void) {
  const pending = new Map<SVGSVGElement, Part>()
  const page = document.createDocumentFragment()
  for (const part of sheet.parts) {
    const node = frame(part)
    pending.set(node, part)
    page.append(node)
    onFragment?.(part.x, part.y)
  }

  const mode:string=(window as any).__mode??'base'
  const prepped=new Map<SVGSVGElement, SVGSVGElement>()
  let spare: [SVGSVGElement, Part] | undefined
  function reveal(all=false,background=false){
    const {scrollLeft:x,scrollTop:y,clientWidth:w,clientHeight:h}=target
    const ready=mode==='base'||mode==='buffer'?1:0
    const ahead=mode==='buffer'?2:1
    let nearest=Infinity
    spare=undefined
    for(const [node,part] of pending){
      const xgap=Math.max(0,x-part.x-part.width,part.x-(x+w))
      const ygap=Math.max(0,y-part.y-part.height,part.y-(y+h))
      if(all||xgap<=w*ready&&ygap<=h*ready){
        const cached=prepped.get(node)
        if(cached){
          for(const attr of cached.attributes)node.setAttribute(attr.name,attr.value)
          node.replaceChildren(...cached.childNodes)
          prepped.delete(node)
        }else paint(node,sheet.svg(part))
        pending.delete(node)
      }else if(w&&h&&mode!=='base'&&xgap<=w*ahead&&ygap<=h*ahead&&!prepped.has(node)&&xgap+ygap<nearest){
        spare=[node,part]
        nearest=xgap+ygap
      }
    }
    if(background&&spare){
      const [node,part]=spare
      if(mode==='buffer'){
        const cached=frame(part)
        paint(cached,sheet.svg(part))
        prepped.set(node,cached)
      }else{
        paint(node,sheet.svg(part))
        pending.delete(node)
      }
    }
    return pending.size
  }
  let cancel:(()=>void)|undefined
  function queue(work:()=>void){
    if(!spare||cancel)return
    const done=()=>{cancel=undefined; work()}
    if(mode==='idle'&&typeof window.requestIdleCallback==='function'){
      const id=window.requestIdleCallback(done)
      cancel=()=>window.cancelIdleCallback(id)
    }else if(mode==='frame'){
      const id=requestAnimationFrame(done)
      cancel=()=>cancelAnimationFrame(id)
    }else {
      const id=requestAnimationFrame(()=>{
        const timer=window.setTimeout(done,0)
        cancel=()=>window.clearTimeout(timer)
      })
      cancel=()=>cancelAnimationFrame(id)
    }
  }
  return {page,reveal,queue,cancel:()=>cancel?.()}
}

export function studioScoreRenderer(engine: AlphaTabModule, signal: AbortSignal) {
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
    const bars = new Map<number, rendering.Bounds>()
    const sheet = layoutScore(engine, score, measureScoreRenderWidth(target), profile,
      resolveAlphaTabThemePalette(target), track, (index, box) => bars.set(index, box), onBeat, view)

    try {
      const next = pendingScore(target, sheet, onFragment)
      const remaining = next.reveal(!resize)
      const first = next.page.firstElementChild
      active.get(target)?.close()
      target.replaceChildren(next.page)
      if (remaining && resize) {
        const ownsPage = () => target.isConnected && first?.parentElement === target
        // Clearing a fixed-size preview need not resize or scroll it. Watch
        // only the host, so painting a system never triggers this callback.
        const children = new MutationObserver(() => {
          if (!ownsPage()) close()
        })
        const close = () => {
          next.cancel()
          children.disconnect()
          resize.unobserve(target)
          target.removeEventListener('scroll', reveal)
          active.delete(target)
          sheet.destroy()
        }
        const reveal = () => dispatch(false)
        const prepare = () => dispatch(true)
        const dispatch = (background:boolean) => {
          // A scroll can arrive before the mutation observer runs.
          if (!ownsPage()) {
            close()
            return
          }
          try {
            if (!next.reveal(false,background)) close()
            else next.queue(prepare)
          } catch (error) {
            close()
            const alert = document.createElement('p')
            alert.setAttribute('role', 'alert')
            alert.textContent = error instanceof Error ? error.message : '악보를 그리지 못했습니다.'
            target.replaceChildren(alert)
          }
        }
        active.set(target, { reveal, close })
        children.observe(target, { childList: true })
        target.addEventListener('scroll', reveal, { passive: true })
        resize.observe(target)
        next.queue(prepare)
      } else sheet.destroy()
      return bars
    } catch (error) {
      sheet.destroy()
      throw error
    }
  }
}

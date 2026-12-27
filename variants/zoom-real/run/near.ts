// What the board does in the browser of a person: the page in windows over its picture. It stands in for the React
// component; what brings a page to rest is the board's own file.
import { partsOf } from './board/src/workspaces/design-board/design-lie.ts'
import { bringToRest, screenOf, showFrom } from './board/src/workspaces/design-board/design-still.ts'

interface Job { html?: string; id?: string; picture?: string; shot: { frame: string; width: number; height: number }; scale: number; zoomed: boolean }
const nonce = document.querySelector<HTMLMetaElement>('meta[property="csp-nonce"]')?.nonce

function withNonce(text: string): string {
  if (!nonce) return text
  const page = new DOMParser().parseFromString(text, 'text/html')
  for (const style of page.querySelectorAll('style')) style.setAttribute('nonce', nonce)
  return `<!DOCTYPE html>\n${page.documentElement.outerHTML}`
}
const styled = <E extends HTMLElement>(element: E, styles: Record<string, string>): E => { for (const [name, value] of Object.entries(styles)) element.style.setProperty(name, value); return element }

async function lay({ html, id, picture, shot, scale, zoomed }: Job) {
  const stage = document.getElementById('stage')!, text = withNonce(html ?? await (await fetch(`/p/${id}`)).text())
  stage.replaceChildren()
  styled(stage, { width: `${shot.width * scale}px`, height: `${shot.height * scale}px` })
  let points = 0
  if (picture) {
    const image = new Image()
    image.id = 'picture'; image.src = `/i/${picture}`
    await image.decode()
    points = image.naturalWidth
    stage.append(styled(image, { width: '100%', height: '100%', display: 'block' }))
  }
  const layer = styled(document.createElement('div'), { position: 'absolute', inset: '0', 'pointer-events': 'none' }), screen = screenOf(shot), dots = zoomed ? devicePixelRatio : 1
  layer.id = 'page'
  stage.append(layer)
  const began = performance.now()
  const windows = await Promise.all(partsOf(shot.height, screen.height).map(async ({ from, to, scroll }, index) => {
    const holder = styled(document.createElement('div'), { position: 'absolute', left: '0', top: `${from * scale}px`, width: `${shot.width * scale}px`, height: `${(to - from) * scale}px`, overflow: 'hidden', visibility: 'hidden' })
    const frame = styled(document.createElement('iframe'), {
      position: 'absolute', left: '0', top: '0', border: '0', background: 'Canvas', 'color-scheme': screen.dark ? 'dark' : 'light', width: `${screen.width}px`, height: `${screen.height}px`, zoom: String(1 / dots),
      'transform-origin': '0 0', transform: `scale(${scale * dots}) translateY(${(100 * (scroll - from)) / screen.height}%)`,
    })
    frame.setAttribute('sandbox', 'allow-same-origin'); frame.inert = true; frame.tabIndex = -1
    const loaded = new Promise(resolve => { frame.addEventListener('load', resolve, { once: true }) })
    frame.srcdoc = text
    holder.append(frame); layer.append(holder)
    await loaded
    const load = performance.now() - began, view = frame.contentWindow!, came = await bringToRest(view, shot).catch((problem: unknown) => ({ ok: false as const, error: String(problem) })), stands = came.ok && showFrom(came.value, scroll)
    if (stands) holder.style.visibility = 'visible'
    const root = view.document.documentElement
    return {
      index, styles: [view.document.querySelectorAll('style').length, view.document.styleSheets.length], why: came.ok ? (stands ? null : 'it does not go there') : came.error, load, ready: performance.now() - began, tied: came.ok ? came.value.tied.length : 0,
      inside: { width: view.innerWidth, height: view.innerHeight, dots: view.devicePixelRatio, tall: root.scrollHeight, wide: root.scrollWidth, dark: view.matchMedia('(prefers-color-scheme: dark)').matches, scheme: view.getComputedStyle(root).colorScheme, y: view.scrollY },
    }
  }))
  await new Promise(resolve => { requestAnimationFrame(() => requestAnimationFrame(resolve)) })
  return { points, took: performance.now() - began, windows }
}
const only = async (what: 'picture' | 'page' | 'both') => {
  for (const id of ['picture', 'page']) document.getElementById(id)?.style.setProperty('visibility', what === 'both' || what === id ? 'visible' : 'hidden')
  // The windows say themselves whether they are seen.
  for (const holder of document.querySelectorAll<HTMLElement>('#page > div')) holder.style.setProperty('opacity', what === 'picture' ? '0' : '1')
  await new Promise(resolve => { requestAnimationFrame(() => requestAnimationFrame(resolve)) })
}
const frames = () => [...document.querySelectorAll('iframe')]
Object.assign(window, { lay, only, frames })

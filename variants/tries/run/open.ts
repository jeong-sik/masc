// Stands in for PageToTry in design-try.ts: an iframe with the page in it. What makes the page ready is the board's own file.
import { bringToLife } from './board/src/workspaces/design-board/design-live.ts'
import { screenOf } from './board/src/workspaces/design-board/design-still.ts'

interface Job { html: string; frame: string; width: number; scale: number; from: number; sandbox: string; isRaw: boolean }

const nonce = document.querySelector<HTMLMetaElement>('meta[property="csp-nonce"]')?.nonce
function withNonce(text: string): string {
  if (!nonce) return text
  const page = new DOMParser().parseFromString(text, 'text/html')
  for (const style of page.querySelectorAll('style')) style.setAttribute('nonce', nonce)
  return `<!DOCTYPE html>\n${page.documentElement.outerHTML}`
}

let frame: HTMLIFrameElement | undefined, kept: Document | null = null, loads = 0

async function open({ html, frame: name, width, scale, from, sandbox, isRaw }: Job) {
  const stage = document.getElementById('stage')!, screen = screenOf({ frame: name, width })
  stage.replaceChildren()
  frame = document.createElement('iframe'); loads = 0
  Object.assign(frame.style, {
    position: 'absolute', top: '0', left: '0', border: '0', background: 'Canvas', width: `${screen.width}px`, height: `${screen.height}px`,
    colorScheme: screen.dark ? 'dark' : 'light', transformOrigin: '0 0', transform: `scale(${scale})`,
  })
  frame.setAttribute('sandbox', sandbox)
  const loaded = new Promise(resolve => { frame!.addEventListener('load', () => { loads += 1; resolve(undefined) }) })
  frame.srcdoc = withNonce(html)
  stage.append(frame)
  await loaded
  // Without this the page is as an iframe alone has it.
  if (!isRaw) await bringToLife(frame.contentWindow!, screen, from)
  kept = frame.contentDocument
  return { width: frame.contentWindow!.innerWidth, height: frame.contentWindow!.innerHeight, row: Math.round(frame.contentWindow!.scrollY) }
}

/** How the page is now, as far as the board can read it. */
function there() {
  const outer = { address: location.href, title: document.title, focus: document.activeElement?.tagName, loads, history: history.length }
  try {
    const view = frame!.contentWindow!, page = frame!.contentDocument!
    const is = (element: Element | null | undefined, selector: string) => { try { return element?.matches(selector) ?? false } catch { return 'not known here' } }
    const by = (id: string) => page.getElementById(id)!, value = (id: string) => (by(id) as HTMLInputElement).value
    const colour = (id: string) => view.getComputedStyle(by(id)).backgroundColor, lacks = is(page.activeElement, ':user-invalid') === true ? page.activeElement!.id : null
    return {
      ...outer, isSame: page === kept, inside: view.location.href, row: Math.round(view.scrollY), name: value('name'), guests: value('guests'), lacks,
      isLeft: is(by('phone'), ':user-invalid'), order: colour('order'), more: colour('more'), place: colour('place'), ground: view.getComputedStyle(page.body).backgroundColor,
      menu: is(by('menu'), ':popover-open'), asks: is(by('ask'), ':modal'), folds: (by('fold') as HTMLDetailsElement).open, isTarget: is(by('hours'), ':target'),
      time: page.getAnimations().find(({ playState }) => playState === 'running')?.currentTime ?? null, inFocus: page.activeElement?.id ?? null,
    }
  } catch (problem) { return { ...outer, lost: String(problem).slice(0, 200) } }
}

/** Brings a thing into the upper part of its page, and tells where on the screen it is. */
function reach(id: string) {
  const view = frame!.contentWindow!, element = frame!.contentDocument!.getElementById(id)!
  view.scrollBy({ top: element.getBoundingClientRect().top - view.innerHeight / 4, behavior: 'instant' })
  const outer = frame!.getBoundingClientRect(), box = element.getBoundingClientRect(), scale = outer.width / view.innerWidth
  return { x: outer.left + (box.left + Math.min(box.width, 60) / 2) * scale, y: outer.top + (box.top + box.height / 2) * scale }
}
Object.assign(window, { open_: open, there, reach })

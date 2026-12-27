// Two drafts that lie beside each other as on a phone: the elements of design-stage.ts under the rules of the board's own files.
import { UNDER_THE_END } from './board/src/workspaces/design-board/design-lie.ts'
import { bringToLife } from './board/src/workspaces/design-board/design-live.ts'
import { screenOf } from './board/src/workspaces/design-board/design-still.ts'

interface Job { html: string; rules: string; width: number; height: number; sandbox: string | null; isPicture: boolean; isLate: boolean }

let track: number[] = []
const stage = () => document.querySelector<HTMLElement>('.db-stage')!

async function lay({ html, rules, width, height, sandbox, isPicture, isLate }: Job) {
  const both = [0, 1], size = `width:${width}px`
  document.body.innerHTML = `<style>${rules}</style><div class="db-view" style="height:${height + UNDER_THE_END}px">
    <div class="db-stage" data-one="true" tabindex="0"><div class="db-ground" style="width:${width * 2}px">
      <header class="db-asked" style="${size}"><h1>두 시안</h1></header>
      <div class="db-lying" style="height:${height + UNDER_THE_END}px">
        ${both.map(i => `<i class="db-stop" style="${size};left:${i * width}px"></i>`).join('')}
        ${both.map(i => `<figure class="db-pane" style="margin:0;${size};left:${i * width}px"><div class="db-sheet" style="${size};height:${height}px;top:0"><div class="db-tried">${isPicture ? '그림' : ''}</div></div><div class="db-foot"><span class="db-clip">시안 ${i + 1}</span></div></figure>`).join('')}
      </div></div></div></div>`
  const open = async (place: Element) => {
    const frame = document.createElement('iframe')
    if (sandbox !== null) frame.setAttribute('sandbox', sandbox)
    Object.assign(frame.style, { width: `${width}px`, height: `${height}px`, transform: 'scale(1)' })
    const loaded = new Promise(resolve => { frame.addEventListener('load', resolve, { once: true }) })
    frame.srcdoc = html
    place.append(frame)
    await loaded
    await bringToLife(frame.contentWindow!, { ...screenOf({ frame: '390', width }), height }, 0)
    frame.dataset.open = ''
  }
  const node = stage(), places = [...document.querySelectorAll('.db-tried')]
  if (!isPicture) for (const place of isLate ? places.slice(1) : places) await open(place)
  // The board opens the page of a draft when that comes to the front, which is in the middle of a push.
  if (isLate) node.addEventListener('scroll', () => { if (node.scrollLeft < width / 2 && places[0]!.childElementCount === 0) void open(places[0]!) })
  node.scrollTo({ left: width, top: document.querySelector<HTMLElement>('.db-lying')!.offsetTop, behavior: 'instant' })
  await new Promise(resolve => { setTimeout(resolve, 200) })
  track = []
  node.addEventListener('scroll', () => { track.push(Math.round(node.scrollLeft)) })
  return now()
}

/** Where the stage and the page of the second draft are, and every place across that the stage was at. */
function now() {
  const node = stage(), view = document.querySelector<HTMLIFrameElement>('.db-pane:nth-of-type(2) iframe')?.contentWindow
  return { left: Math.round(node.scrollLeft), top: Math.round(node.scrollTop), row: view ? Math.round(view.scrollY) : null, wide: view ? view.document.documentElement.scrollWidth : null, track: track.filter((at, i) => at !== track[i - 1]) }
}
Object.assign(window, { lay, now })

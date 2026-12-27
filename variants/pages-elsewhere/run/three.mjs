// Three small pages whose things lie at known places and in strong colours of their own, so that a picture alone tells what is seen,
// in whichever browser and however deep in frames.
import { SEALED } from './proto.mjs'

export const KEYS = {
  a: [220, 40, 40], b: [40, 160, 60], c: [40, 70, 220], top: [140, 255, 60], pay: [230, 0, 230], fold: [0, 200, 200], popover: [255, 140, 0], dialog: [110, 40, 160], wrong: [255, 230, 0], host: [120, 80, 40], away: [150, 200, 255],
}
const rgb = key => `rgb(${KEYS[key].join(', ')})`
export const SIZE = { width: 800, height: 600 }
/** Where to press for each thing, in px of the screen. */
export const AT = { next: [140, 170], back: [380, 170], pay: [620, 170], field: [190, 270], go: [420, 270], fold: [140, 360], pop: [380, 360], ask: [620, 360], shut: [400, 300], plain: [650, 470], away: [140, 550], blank: [380, 550], low: [480, 30] }

/** No letter is drawn: Chrome draws their edges in colours, and some of those are near to the keys. */
const STYLE = `* { box-sizing: border-box; margin: 0; color: transparent !important; }
body { position: relative; height: 2600px; background: rgb(255, 255, 255); font: 16px/1.2 sans-serif; }
.top { position: absolute; left: 0; top: 0; width: 700px; height: 40px; background: ${rgb('top')}; }
.strip { position: absolute; left: 740px; top: 0; width: 60px; height: 100%; }
.k { position: absolute; width: 200px; height: 60px; padding: 0; border: 0; border-radius: 0; background: rgb(225, 225, 225); color: rgb(40, 40, 40); font: inherit; text-align: left; text-decoration: none; }
.field { position: absolute; left: 40px; top: 240px; width: 300px; height: 60px; border: 0; border-radius: 0; background: rgb(240, 240, 240); font: inherit; }
.field:user-invalid { background: ${rgb('wrong')}; }
details { position: absolute; left: 40px; top: 330px; } summary { width: 200px; height: 60px; background: rgb(225, 225, 225); } .inside { width: 200px; height: 50px; background: ${rgb('fold')}; }
[popover] { position: fixed; inset: auto; left: 300px; top: 420px; width: 200px; height: 80px; border: 0; background: ${rgb('popover')}; }
dialog { position: fixed; inset: auto; left: 300px; top: 200px; width: 200px; height: 200px; padding: 0; border: 0; background: ${rgb('dialog')}; }
.shut { position: absolute; left: 50px; top: 80px; width: 100px; height: 40px; border: 0; }
#pay { position: absolute; left: 40px; top: 1200px; width: 300px; height: 60px; background: rgb(225, 225, 225); } #pay:target { background: ${rgb('pay')}; }`

const page = (id, next, back, away) => `<!doctype html>
<html lang="ko"><head><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="${SEALED}"><meta name="viewport" content="width=device-width, initial-scale=1"><title>${id}</title>
<style>${STYLE}</style></head><body><style>.strip { background: ${rgb(id)}; } ${id === 'c' ? 'body { display: grid; }' : ''}</style>
<div class="top"></div><div class="strip"></div>
<a class="k" style="left: 40px; top: 140px" href="${next}.html">next</a><a class="k" style="left: 280px; top: 140px" href="${back}.html">back</a><a class="k" style="left: 520px; top: 140px" href="#pay">pay</a>
<form action="${next}.html"><input class="field" name="x" required aria-label="x"><button class="k" style="left: 360px; top: 240px; width: 120px">go</button></form>
<details><summary>fold</summary><div class="inside"></div></details>
<button class="k" style="left: 280px; top: 330px" popovertarget="pop">popover</button><div id="pop" popover></div>
<button class="k" style="left: 520px; top: 330px" commandfor="ask" command="show-modal">dialog</button><dialog id="ask"><button class="shut" commandfor="ask" command="close">shut</button></dialog>
<a class="k" style="left: 40px; top: 520px" href="${away}">away</a><a class="k" style="left: 280px; top: 520px" href="${next}.html" target="_blank">another window</a>
<div id="pay"></div><a class="k" style="left: 380px; top: 1200px" href="${next}.html">low</a>
</body></html>`
export const three = away => [page('a', 'b', 'c', away), page('b', 'c', 'a', away), page('c', 'a', 'b', away)].map((html, i) => ({ id: 'abc'[i], html }))

/** What holds the frame, as the dashboard would. It is told in its address what to put there. Its own strip shows when a frame has the holder itself in it. */
export const HOST = `<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=800"><title>host</title><style>body { margin: 0 } .host { position: absolute; left: 0; top: 0; width: 60px; height: 3000px; background: ${rgb('host')} } iframe { position: absolute; left: 0; top: 0; width: 800px; height: 600px; border: 0; background: rgb(255, 255, 255) }</style></head>
<body><div class="host"></div><script type="module" src="/host.js"></script></body></html>`
export const AWAY = `<!doctype html><html><head><meta charset="utf-8"><title>away</title><style>body { margin: 0; height: 3000px; background: ${rgb('away')} }</style></head><body></body></html>`

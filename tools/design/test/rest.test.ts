// How a page stands when it is drawn. All that moves has come to rest where a
// reader sees it, and the page is drawn the same each time.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { setTimeout as pause } from 'node:timers/promises'
import { compose } from '../src/compose.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { draw, type Drawing } from '../src/eyes/look.ts'
import { idsIn } from './ids.ts'
import { browser, drawing } from './program.ts'

const FRAME = { width: 600, height: 500, fixed: false, dark: false }

/** A picture of one point that is black and white by turns, for 20 ms each and for ever. */
const turn = (letters: number) => [0x21, 0xf9, 4, 0, 2, 0, 0, 0, 0x2c, 0, 0, 0, 0, 1, 0, 1, 0, 0, 2, 2, letters, 1, 0]
const FILM = Buffer.from([...Buffer.from('GIF89a'), 1, 0, 1, 0, 0x80, 0, 0, 0, 0, 0, 255, 255, 255, 0x21, 0xff, 11, ...Buffer.from('NETSCAPE2.0'), 3, 1, 0, 0, 0, ...turn(0x44), ...turn(0x4c), 0x3b])

const PAGE = `<style>
  @keyframes rise { from { opacity: 0 } } @keyframes leave { to { opacity: 0 } } @keyframes redden { to { color: #a33 } } @keyframes fill { from { scale: 0 1 } } @keyframes spin { to { rotate: 360deg } }
  body { margin: 0; background: #fff } div { height: 100px }
  #head { position: sticky; top: 0; container-type: scroll-state } @container scroll-state(stuck: top) { #menu { opacity: 0 } }
  #seen { timeline-trigger: --seen view(); animation: rise 9s both; animation-trigger: --seen play-once }
  #bar { position: fixed; top: 0; width: 100%; height: 4px; background: #a33; animation: fill linear both; animation-timeline: scroll(root) }
  #leaves { animation: leave linear both; animation-timeline: view(); animation-range: exit }
  #comes { margin-top: 1500px; animation: rise linear both, redden linear both; animation-timeline: view(); animation-range: entry }
  #link { color: inherit; transition: color 9s }
  #share { height: 4px; background: #a33; animation: fill 10s linear -4s paused both } #spins { width: 40px; height: 40px; background: #a33; animation: spin 1s linear infinite }
  #last { margin-top: 900px; animation: rise linear both; animation-timeline: view(); animation-range: entry 0% cover 50% }</style>
  <div id="bar"></div><header id="head"><b id="menu">Orders</b></header><div id="leaves">Rye</div>
  <div id="share"></div><div id="spins"></div><b id="seen">Spelt</b>
  <svg width="0" height="0"><symbol id="wheel"><rect width="20" height="40"><animate attributeName="x" to="20" dur="700ms" repeatCount="indefinite"/></rect></symbol></svg><svg width="40" height="40"><use href="#wheel"/></svg>
  <svg id="drawn" width="200" height="40"><svg width="20" height="20"><rect id="inner" height="4"><animate attributeName="width" from="0" to="8" dur="1s" repeatDur="2500ms" fill="freeze"/></rect></svg><circle id="grows" cx="20" cy="20" r="0"><animate attributeName="r" to="8" begin="1s" dur="2s" fill="freeze"/></circle>
    <circle id="beats" cy="20" r="8"><animate attributeName="opacity" values="0;1;0" dur="900ms" repeatCount="indefinite"/><animate attributeName="cx" from="60" to="180" dur="900ms" repeatCount="indefinite"/></circle></svg>
  <img src="asset:film.gif" width="40" height="40" alt="">
  <div id="comes">Baked <a id="link" href="#leaves">in the night</a></div><div id="last">By the gate</div>`

const stands = (sheet: Drawing) => sheet.run(() => {
  const styles = (id: string) => getComputedStyle(document.getElementById(id)!), shows = (id: string) => Math.round(Number(styles(id).opacity) * 100) / 100
  return { leaves: shows('leaves'), comes: shows('comes'), last: shows('last') < 0.5, seen: shows('seen'), beats: shows('beats') > 0.5, link: styles('link').color, grows: styles('grows').r, inner: Math.round(parseFloat(styles('inner').width) * 100) / 100, bar: styles('bar').scale, share: styles('share').scale, film: document.querySelector('img')!.naturalWidth }
})

test('a page is drawn as it comes to rest, and the same each time', { ...drawing, timeout: 300_000 }, async t => {
  const eyes = await startBrowser(browser!)
  t.after(() => eyes.close())
  const open = () => draw(eyes, compose({ html: PAGE, lang: 'en', css: '', parts: [], assets: new Map([['film.gif', { name: 'film.gif', type: 'image/gif', data: FILM }]]) }).drawn)
  const [sheet, again] = [await open(), await open()], points = async (one: Drawing) => Buffer.from((await one.pixels()).data)
  // The last thing on the page never comes further than its lower edge, and half of the way over the screen would show it in full.
  // What goes on for two rounds and a half ends in the middle of one, and what its author stopped stays there.
  const rests = { leaves: 1, comes: 1, last: true, seen: 1, beats: true, link: 'rgb(170, 51, 51)', grows: '8px', inner: 4, bar: '0 1', share: '0.4 1', film: 1 }, { idOf } = idsIn(PAGE)
  // What goes with the scroll depends on how much a screen shows.
  for (const frame of [FRAME, { ...FRAME, width: 500, height: 700 }, FRAME]) {
    const { unread } = await sheet.see(frame)
    assert.deepEqual(await stands(sheet), rests, `at ${frame.width}`)
    const told = (['endless', 'passes', 'follows'] as const).map(why => unread.filter(u => u.why === why).map(u => idOf(u.at.split(' ')[0])).toSorted())
    assert.deepEqual(told, [['drawn', 'spins'], ['comes', 'last', 'leaves', 'seen'], ['bar', 'menu']], 'of what never comes to rest, and of what goes with the scroll, it is told that one state of it was drawn')
  }
  const first = await points(sheet)
  for (let i = 0; i < 5; i++) { await pause(70); assert.ok(first.equals(await points(sheet)), 'nothing goes on while nobody looks') }
  await again.see(FRAME)
  assert.ok(first.equals(await points(again)), 'another drawing of it is the same')
})

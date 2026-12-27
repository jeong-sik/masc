// Pages that hold what a browser could leave out of a picture that does not wait for all of its parts: many boxes that
// scroll, layers of their own, large photographs, glass, and a page as long as a picture can be.
import { crc32, deflateSync } from 'node:zlib'

/** The least that is a photograph: large, and each of another colour. */
export function photograph(hue: number, width = 1800, height = 1200): string {
  const rows = Buffer.alloc((width * 3 + 1) * height)
  for (let y = 0; y < height; y++) for (let x = 0, at = y * (width * 3 + 1) + 1; x < width; x++, at += 3) {
    const light = 8 * Math.round(16 + 11 * Math.sin((x + hue * 40) / 170) * Math.cos(y / (90 + hue * 9)))
    rows[at] = light; rows[at + 1] = (light * (3 + (hue % 4))) / 7; rows[at + 2] = 255 - light
  }
  const part = (kind: string, data: Buffer) => { const body = Buffer.concat([Buffer.from(kind, 'latin1'), data]), all = Buffer.alloc(body.length + 8); all.writeUInt32BE(data.length, 0); body.copy(all, 4); all.writeUInt32BE(crc32(body), body.length + 4); return all }
  const about = Buffer.alloc(13); about.writeUInt32BE(width, 0); about.writeUInt32BE(height, 4); about[8] = 8; about[9] = 2
  return `data:image/png;base64,${Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), part('IHDR', about), part('IDAT', deflateSync(rows, { level: 3 })), part('IEND', Buffer.alloc(0))]).toString('base64')}`
}

const WORDS = 'flour water salt oven crust crumb starter rye spelt bran proof fold steam stone basket linen score loaf slice butter'.split(' ')
const line = (n: number, words = 7) => Array.from({ length: words }, (_, i) => WORDS[(n * 5 + i * 3) % WORDS.length]).join(' ')
const rows = (from: number, count: number) => Array.from({ length: count }, (_, i) => `<p>${from + i}. ${line(from + i)}</p>`).join('')
const times = (count: number, one: (i: number) => string) => Array.from({ length: count }, (_, i) => one(i)).join('')

const boxes = () => `<style>
  body { margin: 0; padding: 24px; background: #fdf6e7; color: #2b1d0e; font: 16px/1.6 sans-serif } h1 { font-size: 44px; line-height: 1.1 }
  .list { height: 220px; overflow: auto; background: #fff; border: 1px solid #cbb994; padding: 12px } .list p { margin: 0 0 8px }
  .wide { overflow-x: auto; white-space: pre; background: #1f1a14; color: #f3e6cf; padding: 16px; font: 13px/1.5 monospace }
  .deck { display: flex; gap: 12px; overflow-x: scroll; scroll-snap-type: x mandatory } .deck div { flex: 0 0 240px; scroll-snap-align: start; background: #a83f2a; color: #fff; padding: 20px; border-radius: 16px }
  .in { height: 100px; background: #f2e3c4 } .bar { position: sticky; top: 0; background: #2b1d0e; color: #fff; padding: 4px 8px }
  .up { will-change: transform; background: #2f4858; color: #fff; padding: 20px } .veil { overflow: auto; height: 120px; opacity: .96; background: #fff; border-radius: 20px; padding: 12px }
</style><h1>Slow bread</h1>${times(9, i => `<section><h2>Batch ${i + 1}</h2>
  <div class="list"><div class="bar">All that ${WORDS[i]} needs</div>${rows(i * 40 + 1, 30)}</div><div class="wide">${line(i, 60)}\n${line(i + 9, 60)}</div>
  <div class="deck">${times(9, k => `<div>${line(i * 9 + k)}</div>`)}</div>
  <div class="list"><p>${line(i + 3)}</p><div class="list in">${rows(i * 7 + 1, 12)}</div><p>${line(i + 5)}</p></div><div class="up">${line(i + 11)}</div><div class="veil">${rows(i * 5 + 2, 9)}</div></section>`)}`

/** Among them one of 17 million points, which takes the browser longest to read. */
const photos = () => { const large = photograph(7, 5000, 3500); return `<style>
  body { margin: 0; background: #14110d; color: #fff; font: 20px/1.5 sans-serif } img { display: block; width: 100% } .cover { height: 520px; display: grid; place-content: center; font-size: 52px; background: center / cover }
  .strip { display: flex; overflow-x: auto; height: 260px } .strip img { width: 420px; height: 260px; object-fit: cover; flex: none } p { padding: 0 24px }
</style><div class="cover" style="background-image:url(${large})">Slow bread</div><p>${line(1, 20)}</p><img src="${photograph(2)}" alt=""><p>${line(2, 20)}</p>
  <div class="strip"><img src="${photograph(3)}" alt=""><img src="${photograph(4)}" alt=""><img src="${photograph(5)}" alt=""></div><p>${line(3, 20)}</p><div class="cover" style="background-image:url(${photograph(6)})">Four o'clock</div>
  <img src="${large}" alt=""><p>${line(4, 20)}</p>` }

/** Forty sections of 400 px, so 16,000 at each width, which is as long as a picture can be. Each one is another colour, so that none can be gone unseen. */
const tall = () => `<style>
  body { margin: 0; background: #f4efe4; color: #1b1a17; font: 17px/1.55 "IBM Plex Sans KR", sans-serif } h2 { margin: 0; font: 400 46px/1.05 "Black Han Sans", sans-serif }
  section { position: relative; box-sizing: border-box; height: 400px; overflow: hidden; padding: 24px; background: hsl(calc(var(--i) * 37) 45% 82%) }
  ${times(5, i => `.p${i} { background: url(${photograph(i + 1)}) center / cover }`)}
  .glass { position: absolute; inset: 60px 24px; padding: 20px; border-radius: 24px; background: #ffffff59; backdrop-filter: blur(14px) saturate(1.4) }
  .list { height: 270px; overflow: auto; background: #fff; border-radius: 12px; padding: 0 12px } .bar { position: sticky; top: 0; background: #1b1a17; color: #fff; padding: 6px 10px }
  .cards { display: grid; grid-template-columns: repeat(4, 1fr); gap: 14px; margin-top: 18px } .cards div { will-change: transform; transform: rotate(-1.5deg); background: #fff; padding: 14px; box-shadow: 0 10px 24px #0004; mix-blend-mode: multiply }
  .strip { display: flex; gap: 12px; overflow-x: scroll; margin-top: 18px } .strip > * { flex: 0 0 300px; height: 240px; border-radius: 16px }
  .words { columns: 2; font: 19px/1.6 "Gowun Batang", serif; margin-top: 16px } .words::first-letter { font-size: 64px; line-height: 1 }
</style>${times(40, i => `<section class="${i % 5 === 0 ? `p${(i / 5) % 5}` : ''}" style="--i:${i}">${[
  () => `<div class="glass"><h2>오전 ${i + 1}시의 빵</h2><p>${line(i, 24)}</p></div>`,
  () => `<h2>${i + 1}. ${line(i, 2)}</h2><div class="list"><div class="bar">All that ${WORDS[i % WORDS.length]} needs</div>${rows(i * 40 + 1, 40)}</div>`,
  () => `<h2>${i + 1}. ${line(i, 2)}</h2><div class="cards">${times(8, k => `<div>${line(i * 8 + k, 5)}</div>`)}</div>`,
  () => `<h2>${i + 1}. ${line(i, 2)}</h2><div class="strip">${times(7, k => `<div class="p${(i + k) % 5}"></div>`)}</div>`,
  () => `<h2>느린 ${i + 1}번째 반죽</h2><div class="words">밀가루와 물, 소금만으로 ${i + 1}시간을 기다립니다. ${line(i, 70)}</div>`,
][i % 5]!()}</section>`)}`

/** Glass over glass, and layers that are mixed, masked, cut and turned, some with a page of their own inside. */
const glass = () => `<style>
  body { margin: 0; min-height: 1500px; background: url(${photograph(2)}) center / cover; color: #fff; font: 18px/1.5 "Gowun Batang", serif }
  header { position: fixed; inset: 0 0 auto; padding: 14px 24px; background: #0006; backdrop-filter: blur(20px); z-index: 9 } main { padding: 90px 24px; display: grid; gap: 18px; grid-template-columns: repeat(auto-fit, minmax(260px, 1fr)) }
  main > * { min-height: 170px; border-radius: 22px; padding: 18px; box-sizing: border-box; margin-right: -60px } .a { background: #fff3; backdrop-filter: blur(9px) } .b { background: #f60; mix-blend-mode: multiply } .c { background: #06f; mask-image: linear-gradient(90deg, #000, #0000) }
  .d { background: #0a5; clip-path: polygon(0 0, 100% 12%, 94% 100%, 6% 90%) } .e { background: #a05; transform: perspective(700px) rotateY(24deg); will-change: transform } .f { background: #222; filter: drop-shadow(0 14px 18px #000a) hue-rotate(40deg) }
  .g { background: #fffc; color: #111; overflow: auto; height: 170px } .h { padding: 0; border: 0; width: 100%; background: #fff } .i { background: #fff2; backdrop-filter: invert(1) blur(3px); isolation: isolate } .i b { mix-blend-mode: difference }
</style><header>Slow bread, glass over glass</header><main>${times(4, i => `<div class="a">${line(i, 12)}</div><div class="b">${line(i + 1, 12)}</div><div class="c">${line(i + 2, 12)}</div><div class="d">${line(i + 3, 12)}</div><div class="e">${line(i + 4, 12)}</div>
  <div class="f">${line(i + 5, 12)}</div><div class="g">${rows(i * 9, 16)}</div><iframe class="h" title="a page inside" srcdoc="<style>body{background:hsl(${i * 80} 60% 40%);color:#fff;font:20px/1.4 sans-serif}</style><p>${line(i + 6, 14)}</p>"></iframe><div class="i"><b>${line(i + 7, 12)}</b></div>`)}</main>`

/** Photographs that a page lets come later. Only these does Chromium 158 read beside its frames, and shows the page without them until then (ShouldCheckerImage in cc/tiles/checker_image_tracker.cc). */
const later = () => `<style>
  body { margin: 0; background: #fff8ec; color: #2b1d0e; font: 18px/1.5 sans-serif } main { max-width: 1200px; margin: auto; padding: 24px } .grid { display: grid; gap: 18px; grid-template-columns: repeat(auto-fit, minmax(300px, 1fr)) }
  figure { margin: 0; background: #e8d7b5; border-radius: 18px; overflow: hidden } figure img { display: block; width: 100%; aspect-ratio: 3 / 2; object-fit: cover } figcaption { padding: 12px 16px } .wide { width: 100%; height: 420px; object-fit: cover; border-radius: 24px }
</style><main><h1>Slow bread</h1><img class="wide" decoding="async" src="${photograph(8)}" alt="the oven"><p>${line(3, 30)}</p><div class="grid">${times(9, i => `<figure><img ${i % 3 === 1 ? '' : 'loading="lazy" '}decoding="async" src="${photograph(i % 6)}" alt="loaf ${i + 1}"><figcaption>${line(i, 5)}</figcaption></figure>`)}</div>
  <p>${line(9, 40)}</p><img class="wide" loading="lazy" decoding="async" src="${photograph(9)}" alt="the baker"></main>`

/** The same photographs, read in time. */
const inTime = () => later().replaceAll('decoding="async"', 'decoding="sync"')
/** Nothing is said of when they are read, which is how most pages are written. */
const unsaid = () => later().replaceAll('decoding="async" ', '')
/** One photograph of 17 million points across the top, which takes longest to read. */
const hero = () => `<style>body { margin: 0; background: #fff8ec; font: 20px/1.5 sans-serif } img { display: block; width: 100%; height: 640px; object-fit: cover } p { padding: 0 24px }</style><img decoding="async" src="${photograph(7, 5000, 3500)}" alt="the oven at four"><p>${line(4, 60)}</p>`

export const PAGES: Readonly<Record<string, () => string>> = { later, inTime, unsaid, hero }

// What is told of small pages: of damage that was missed once, and of what
// was once taken for damage. scripts/planted.ts finds such cases.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { compose } from '../../src/compose.ts'
import type { Part } from '../../src/expand.ts'
import { type Browser, startBrowser } from '../../src/eyes/browser.ts'
import { CHECKS } from '../../src/eyes/checks.ts'
import { draw, type Seen } from '../../src/eyes/look.ts'
import { verdictOf } from '../../src/verdict.ts'
import { browser as program } from '../program.ts'
import { HEARD } from './hearing.ts'

/** These are pieces of pages, without a title or a label. What is told of that is in heard.test.ts. */
const SEEN = CHECKS.filter(({ kind }) => !HEARD.has(kind))

const TEXT = 'The lines of this text are long enough to run over the width of the box that holds them, more than once.'
const DARK = '#26150d', PALE = '#fffaf0'

/** Words that a box lies over, all of them or some. */
const under = (box: string) => `<p style="position:relative;width:20em">${TEXT}${box}</p>`
/** Things of one kind beside each other, each so far from the one before it. */
const row = (...gaps: readonly number[]) => `<div style="display:flex">${[0, ...gaps].map(gap => `<b style="width:50px;height:50px;margin-left:${gap}px;background:${DARK}"></b>`).join('')}</div>`
const dots = [4, 12, 40, 47, 90].map(at => `<i style="position:absolute;left:${at}%;width:8px;height:8px;background:${DARK}"></i>`).join('')
const menu = ['Bread', 'Shop', 'News', 'Way', 'Sign in'].map((word, i) => `<a style="${i === 4 ? 'margin-left:auto' : ''}">${word}</a>`).join('')
const codes = 'First set <code>oven</code> and mix <code>flour</code> with water, then <code>rest</code>, <code>bake</code> and, in the end, <code>cool</code>.'
/** Something that stays on the screen while the page moves below it. */
const bar = (style: string) => `<nav style="position:fixed;left:0;right:0;padding:18px;background:${PALE};border:solid ${DARK};${style}">Menu</nav>`
/** Rows of two cells, with the first column as wide as its longest word. */
const cells = (gap: number, ...rows: readonly (readonly [string, string])[]) =>
  `<div style="display:grid;grid-template-columns:max-content 1fr;column-gap:${gap}px">${rows.flat().map(word => `<p style="margin:0">${word}</p>`).join('')}</div>`
const lined = (word: string) => `<p style="margin:0;border-top:1px solid ${DARK}">${word}</p>`
/** A line over what holds it, as far as its sides are told to go. */
const across = (style: string) => `<i style="position:absolute;border-top:1px solid ${DARK};${style}"></i>`
/** A text whose first line is full with these words, in any font. */
const full = (line: string, rest: string) => `<div style="width:max-content;word-break:keep-all"><p>${line}</p><p style="width:0;min-width:100%">${line}${rest}</p></div>`
const surface = (style: string) => `<div style="width:200px;height:30px;${style}"></div>`
const heading = (style: string, words: string) => `<h1 style="font-size:26px;${style}">${words}</h1>`
/** Cut to the height of its capitals, so that the letters are as far apart as their boxes in any font. */
const capitals = (tag: string, style: string, words: string) => `<${tag} style="display:block;text-box:trim-both cap alphabetic;${style}">${words}</${tag}>`
const letterStack = capitals('header', `position:relative;z-index:1;margin:0 -20px;padding:12px 20px 4px;background:${DARK};color:${PALE};font:700 40px/1 sans-serif`, 'Slow Bread') +
  [-9, -3, -3].map(top => capitals('b', `margin-top:${top}px;font:700 140px/1 sans-serif`, 'H')).join('')
/** Words close to the upper and lower side of a box, and such at the left and right side of one, on a band that does not hold them. */
const onBand = (band: string, fill: string) => `<div style="position:relative;padding:20px"><i style="position:absolute;inset:0;background:${band}"></i>
  ${['1px 12px', '12px 0'].map(room => capitals('b', `position:relative;width:max-content;margin-bottom:20px;padding:${room};background:${fill}`, 'FRESH BREAD')).join('')}</div>`
const strip = (style: string) => `<i style="display:block;height:14px;background:${DARK};${style}"></i>`
type Row = readonly [bar: string, says: string]
/** Rows of a bar and what is written after it. */
const chart = (rows: readonly Row[]) =>
  `<section>${rows.map(([bar, says]) => `<p style="display:flex;align-items:center;gap:10px;margin:6px 0">${bar}${says}</p>`).join('')}</section>`
const onTrack = (part: number): Row => [`<span style="width:200px;background:#d9cdb8">${strip(part ? `width:${part}%` : 'background:none')}</span>`, `${part}%`]
const stacked = (first: number, next: number, whole: number): Row =>
  [`<span style="display:flex">${strip(`width:${first}px`)}${strip(`width:${next}px;background:#b5532a`)}</span>`, `${whole}`]
const pillar = (high: number, year: number) => `<b style="width:50px">${year}${strip(`height:${high}px`)}</b>`
const drawnPillar = (at: number, high: number, part: number) =>
  `<rect x="${at}" y="${230 - high}" width="40" height="${high}"/><text x="${at}" y="${220 - high}">${part}%</text>`
// The same line at eight places between two pixels.
const sparks = [0, 0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75].map(y => `<svg style="position:absolute;left:20px;top:${20 + y * 41}px" width="200" height="40">
  <path d="M0 9L200 31" fill="none" stroke="#777" stroke-width="1.5"/></svg>`).join('')
const envelope = (size: number, stroke: number) => `<svg xmlns="http://www.w3.org/2000/svg" width="${size}" height="${size}" viewBox="0 0 24 24"
  fill="none" stroke="#6b7280" stroke-width="${stroke}"><path d="M4 6l8 7 8-7M4 6h16v12H4z"/></svg>`
const icons = [14, 16, 20, 24].flatMap(size => [envelope(size, 1), `<img alt="mail" src="data:image/svg+xml,${encodeURIComponent(envelope(size, 1.5))}">`]).join(' ')
const photo = `<div style="background:#f1b92b;padding:20px"><svg width="200" height="90"><path fill="#b5532a" d="M0 0h200v90H0z"/><path fill="#fff" d="M20 80L90 20l70 60z"/></svg></div>`
/** Its head tells a size of 200 by 90, and nothing can be made of what should be its points. */
const TORN = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAMgAAABaCAYAAAD99hnWAAAABElEQVRub25ltPc41AAAAABJRU5ErkJggg=='
/** All of it is right, and some of it looks like damage to whoever only measures. */
const odd = `<style>.drop::first-letter { float: left; padding-right: 8px; font-size: 60px; line-height: 1 }</style>
  <p><ruby style="font-size:28px">Bread<rt>bred</rt></ruby></p><p class="drop">${TEXT}</p><details><summary>What is asked often</summary><p>Not opened yet</p></details>
  <div style="position:relative;margin:30px 0"><label style="position:absolute;left:10px;top:-9px;padding:0 4px;background:${PALE};font-size:12px;line-height:18px">Name</label>
    <input style="border:1px solid #6b7280;padding:14px;background:none"></div>
  <p style="padding:60px 20px;background:${DARK};color:${PALE};clip-path:polygon(0 0, 100% 12%, 100% 100%, 0 88%)">On a slanted band</p>
  <div style="position:relative;overflow:hidden;width:200px;height:120px;border:1px solid ${DARK}">
    <b style="position:absolute;right:-30px;top:18px;width:120px;rotate:45deg;background:#b3261e;color:#fff;font-size:12px;text-align:center">New</b></div>
  <p style="padding:90px 14px 14px;background:linear-gradient(transparent, rgb(0 0 0 / .85)) #c9b48a;color:#fff">A loaf on the table</p>`

const PAGES: readonly (readonly [what: string, told: readonly string[], html: string])[] = [
  ['a page whose words fell into a style', ['blank'], `<style>p { margin: 0 <p>${TEXT}</p>`],
  ['lines of one text that are set too tight', ['tight'], `<p style="width:20em;line-height:.5">${TEXT}</p>`],
  ['a heading in small capitals', [], heading('font-variant:small-caps', 'Slow Bread Bakery')],
  ['two lines that are broken by hand and set too tight', ['tight'], heading('line-height:.4', 'Half often<br>flour and salt')],
  ['headings whose words can be shared out between two lines in two ways that are equally good', [], Array.from({ length: 12 }, (_, i) =>
    heading(`font-size:${27 + i * 0.37}px;word-break:keep-all;text-wrap:balance`, '불 켜진 안쪽을 등지고 선 글자라 검다')).join('')],
  ['two parts of a word that touch in one line', [], heading('font-style:italic', 'Half <b>f</b><span style="margin-left:-.12em">lour</span>')],
  ['a box in the colour of the letters, with words of its own, over a text', ['covered'],
    under(`<i style="position:absolute;left:4em;top:0;width:9em;padding-left:1em;background:${DARK};color:${PALE}">words of its own</i>`)],
  ['words that run out of their box and into their own colour', ['outside'],
    `<p style="width:6em;padding:1em;background:${DARK};color:${PALE};white-space:nowrap">Words that run out of it</p>`],
  ['a line whose last word lies on its own colour', ['contrast'],
    `<p style="width:max-content;background:linear-gradient(90deg, ${PALE} 85%, ${DARK} 85%)">This line can be read as far as its last word goes</p>`],
  ['pale words so far down that a browser draws them only when somebody comes there', ['contrast'],
    `<div style="height:3000px"></div><p style="content-visibility:auto;color:#d8d0c4">${TEXT}</p>`],
  ['a word that stands with a third to a half of its strokes on a bar of its own colour', ['contrast.large'],
    `<div style="height:30px;background:${DARK}"></div><b style="display:block;margin-top:-11px;font-size:24px;line-height:1">Bean</b>`],
  ['a veil in the colour of the page over a text', ['contrast'], under(`<i style="position:absolute;inset:0;background:${PALE};opacity:.8"></i>`)],
  ['a line under tall letters of another colour that run down', ['covered'], `<div style="position:relative;padding:20px;height:120px;background:#b5532a;font:700 24px/1 sans-serif">
    Bread for sale<b style="position:absolute;left:40px;top:4px;writing-mode:vertical-rl;color:#fff;font:60px/1 sans-serif">██</b></div>`],
  ['a word that runs down close to the side of the screen, and over a line', ['covered'], `<div style="position:relative;overflow:hidden;margin:0 -20px;height:640px;background:#b5532a">
    <p style="position:absolute;left:150px;top:90px;margin:0;font:700 30px/1 sans-serif">Sixty loaves</p>
    <b style="position:absolute;right:-20px;top:0;writing-mode:vertical-rl;text-orientation:upright;color:#fff;font:700 280px/1 sans-serif">OO</b></div>`],
  ['large letters that are stacked until they touch, the first of them partly behind a bar with words', [], letterStack],
  ['a bar over one word of a long line', ['covered.word'], `<p style="position:relative;white-space:nowrap;margin:0">Bread baked in this street for many years
    <i style="position:absolute;left:8em;top:0;bottom:0;width:2em;background:${DARK}"></i></p>`],
  ['a bar over one word of a line with figures that are all as wide', ['covered.word'], `<p style="position:relative;white-space:nowrap;margin:0;font-family:system-ui;font-variant-numeric:tabular-nums">
    11:17 21:11 1,111 loaves of bread a day<i style="position:absolute;left:9em;top:0;bottom:0;width:2em;background:${DARK}"></i></p>`],
  ['the lower side of a box, in the colour of the words, through a text that has grown past it', ['struck', 'outside'],
    `<p style="box-sizing:border-box;width:240px;height:64px;margin:0 0 80px;padding:0 12px;border:4px solid ${DARK}">${TEXT}</p>`],
  // A picture of half the size shows such a line with a contrast below 2. One of the full size does so too with this line of a drawing, which lies between two rows of points.
  ['a grey line of a chart through its number', ['struck'],
    `<svg style="display:block" width="300" height="60"><path d="M0 30H300" stroke="#6b7280"/><text x="60" y="35" fill="${DARK}">5.9</text></svg>`],
  ['a dashed grey line that ends with the words, and is crossed by an upright one before they begin', ['struck'], `<p style="position:relative;width:max-content">Twelve loaves of bread
    ${across('left:-12px;right:0;top:50%;border-top:1px dashed #6b7280')}${across('left:-6px;top:0;height:100%;border:0;border-left:1px solid')}</p>`],
  ['words that are crossed out: by a style, by what they stand in, by a line as long as they are, and together with their unit', [],
    `<p><b style="text-decoration:line-through">12,000</b> <s>11,000</s> <del style="position:relative;text-decoration:none">10,000${across('left:-12px;right:-12px;top:50%')}</del></p>
    <p><b style="position:relative">9,000${across('left:-3px;right:-3px;top:50%')}</b></p>
    <p style="position:relative;display:flex;gap:10px;width:max-content"><b>8,000</b><small>won</small>${across('left:-3px;right:-3px;top:50%')}</p>`],
  ['a pale line of a chart behind its number', [],
    `<div style="position:relative;height:60px;background:linear-gradient(${PALE} 19px, #eadfce 19px 20px, transparent 20px)"><b style="position:absolute;left:40px;top:8px">4.4</b></div>`],
  ['words on the upper and the lower line of their box', ['touch.line'], capitals('p', `width:max-content;padding:1px 12px;border:1px solid ${DARK}`, 'FRESH BREAD')],
  ['words at the sides of boxes that nobody sees, on a band in the same colour', [], onBand('#f1b92b', '#f1b92b')],
  ['words at the sides of boxes in the colour of the page, on a band of another one', ['touch', 'touch.line'], onBand('#f1b92b', PALE)],
  ['words at the side of a box whose colour goes on beside them as its shadow', [],
    '<p style="width:max-content;padding:12px 12px 12px 0;background:#f1b92b;box-shadow:-8px 0 0 #f1b92b">FRESH BREAD</p>'],
  ['a line under a word that is as long as the word, and a box that leaves 3px above and below its words', [],
    `<p>${capitals('a', `display:inline-block;padding-bottom:1px;border-bottom:1px solid ${DARK}`, 'FRESH BREAD')}</p>${capitals('p', `width:max-content;padding:3px 12px;border:1px solid ${DARK}`, 'FRESH BREAD')}`],
  ['a line that ends in an ellipsis beside a price', [],
    `<div style="display:flex;width:260px"><p style="flex:1;margin:0;overflow:hidden;white-space:nowrap;text-overflow:ellipsis">${TEXT}</p><b>12,000</b></div>`],
  ['a text that ends in an ellipsis after two lines', [],
    `<p style="width:200px;display:-webkit-box;-webkit-box-orient:vertical;-webkit-line-clamp:2;overflow:hidden">${TEXT}</p>`],
  ['a word whose upper half is cut off, below a line that it would lie on', ['clipped'],
    `<p style="margin:0;line-height:1">A line above</p><div style="overflow:hidden;height:40px"><b style="display:block;margin-top:-24px;font-size:30px">Cut here</b></div>`],
  ['words that wait outside of their box until somebody asks for them, and the name of a picture', [], `<div style="position:relative;overflow:hidden;height:90px">
    <p style="position:absolute;inset:0;transform:translateX(100%)">Words of a drawer</p><p style="position:absolute;top:100%;transition:top .3s">Words of a caption</p></div>
    <a href="#" style="display:block;width:90px;height:40px;overflow:hidden;background:${DARK};text-indent:-9999px">Slow Bread</a>`],
  ['a page that can be scrolled from under a bar at the bottom of the screen', [], TEXT.repeat(14) + bar('bottom:0')],
  ['a page whose first lines stand under a bar', ['covered'], TEXT.repeat(14) + bar('top:0')],
  ['a page that cannot be scrolled and goes on below the screen', ['below'], `<style>html, body { height: 100%; overflow: hidden }</style>${TEXT.repeat(14)}`],
  ['a page behind a dark layer and a question', [], `${TEXT}<div style="position:fixed;inset:0;background:rgba(0,0,0,.6)"></div>${bar('top:30px')}`],
  ['the pale name of a field that lets clicks through, in a question on a dark layer', ['contrast'], `${TEXT}<div style="position:fixed;inset:0;background:rgba(0,0,0,.6)"></div>
    <div style="position:fixed;left:20px;top:30px;padding:20px;background:${PALE}"><label style="color:#d8d0c4;pointer-events:none">Where to bring the bread</label></div>`],
  ['a menu that is folded until somebody opens it', [], `<nav style="transform:scaleY(0)">Bread and coffee</nav><p>${TEXT}</p>`],
  ['pale words that come and go without an end, and are clear when they begin', ['contrast'],
    `<style>@keyframes blink { from, to { opacity: 0 } 50% { opacity: 1 } }</style><p style="color:#d8d0c4;animation:blink 2s infinite">${TEXT}</p>`],
  ['a band of words that never stops, from one edge of the screen to the other', [], `<style>@keyframes run { to { transform: translateX(-50%) } }</style>
    <div style="overflow:hidden;margin:0 -20px"><p style="display:inline-block;margin:0;white-space:nowrap;animation:run 20s linear infinite">${TEXT}</p></div>`],
  ['a count on the last letter of a word', [], `<b style="position:relative;display:inline-block;margin-top:20px">Shopping cart
    <i style="position:absolute;right:-4px;top:-5px;width:18px;border-radius:9px;background:#b3261e;color:#fff;font:11px/18px sans-serif;text-align:center">3</i></b>`],
  ['pale words on a grey card that is half clear on black', ['contrast'],
    `<div style="background:#000;padding:20px"><p style="margin:0;padding:20px;background:#737373;color:#fff;opacity:.7">${TEXT}</p></div>`],
  ['words of a card that is turned to its negative', [], `<p style="background:#fff;color:#111;filter:invert(1);padding:20px">${TEXT}</p>`],
  ['words on a dark card that is half clear, and as clear as the card', [], `<p style="background:#222;color:#ddd;opacity:.7;padding:20px">${TEXT}</p>`],
  ['white letters on a pale ground, in a dark shadow of their own', [],
    '<p style="padding:20px;background:#ddd;color:#fff;font-size:20px;text-shadow:0 0 4px #000,0 0 2px #000,0 0 2px #000">White on a pale ground</p>'],
  ['letters in the colour of the page with a dark outline', [], `<b style="font-size:40px;color:${PALE};-webkit-text-stroke:2px ${DARK}">Outlined</b>`],
  ['fields that a ring or a wrapper bounds', [], `<input style="border:0;box-shadow:inset 0 0 0 1px #6b7280;padding:12px;background:#fff">
    <div style="margin-top:20px;border:1px solid #6b7280;padding:16px"><input style="border:0;background:${PALE}"> <button>Go</button></div>`],
  ['a field on a gradient with a line that is nearly clear', ['field'], `<div style="padding:20px;background:linear-gradient(${DARK}, #3a2a20)">
    <input style="border:1px solid rgb(255 255 255 / .15);background:none"></div>`],
  ['a field on a page that a browser makes dark', ['field'], `<style>:root { color-scheme: dark } body { background: none !important; color: #eee !important }</style>
    <input style="border:1px solid #555;background:none">`],
  ['a pale hint in a field', ['contrast'], '<style>::placeholder { color: #c9c9c9 }</style><input placeholder="Your name" style="padding:12px">'],
  ['a hint that can be read, in a field whose own words would be pale', [], '<style>::placeholder { color: #666 }</style><input placeholder="Your name" style="padding:12px;color:#ddd">'],
  ['words of a button that cannot be pressed', [], '<button disabled style="border:0;padding:8px 16px;background:#e9e9e9;color:#8d8d8d">Order</button>'],
  ['thin lines in a strong colour, wherever they fall between the pixels', [], sparks],
  ['small icons with lines of a pixel or less, in a grey that stands out by 4.6', [], icons],
  ['a picture in the colours of the page that shows something in itself', [], photo],
  ['a picture of which a browser reads the size and draws nothing, although it means nothing to its author', ['picture'], `<p>${TEXT}</p><img alt="" src="${TORN}">`],
  ['a drawing that holds words alone, letters that cut a shape, and words that are set to a length', [], `<svg width="200" height="150">
    <text y="30" font-size="24" fill="${DARK}">Slow Bread</text><clipPath id="c"><text y="80" font-size="40" font-weight="700">BREAD</text></clipPath>
    <rect y="40" width="200" height="50" fill="${DARK}" clip-path="url(#c)"/><text y="130" font-size="24" textLength="190" fill="${DARK}">Slow Bread</text></svg>`],
  ['the second of two pictures in a box that shows one', [], `<div style="display:flex;overflow:hidden;width:200px">
    ${`<svg style="flex:0 0 200px;height:60px"><path fill="${DARK}" d="M0 0h200v60H0z"/></svg>`.repeat(2)}</div>`],
  ['links of 14px beside each other that are boxes in a line', ['control'],
    `<p>${`<a href="#" aria-label="Go" style="display:inline-block;width:14px;height:14px;background:${DARK}"></a> `.repeat(3)}</p>`],
  ['a short stroke on a button', [], `<b style="display:inline-block;padding:4px 8px;background:${DARK};color:${PALE};font-size:14px">-</b>`],
  ['a yellow star among letters, on white', [], `<p style="background:#fff;width:8em">\u2b50</p>`],
  ['emoji beside a price, in a colour that would be too pale for letters', [], '<p style="color:#ccc">\u{1f35e}\u{1f950}</p>'],
  ['things of which hardly two are as far apart', [], row(0, 24, 10)],
  ['one space of a row that is wider than the others', ['uneven'], row(8, 26, 8)],
  ['a row in which each third thing is turned', [],
    `<div style="display:flex;gap:12px">${[0, 1, 2, 3, 4, 5, 6, 7].map(i => `<b style="width:30px;height:30px;background:${DARK};rotate:${i % 3 === 2 ? 8 : 0}deg"></b>`).join('')}</div>`],
  ['things that are no row of equals: dots on a line, a menu with one link at the far side, code among words', [],
    `<div style="position:relative;height:30px">${dots}</div><nav style="display:flex;gap:16px">${menu}</nav><p>${codes}</p>`],
  ['two columns with less between them, beside the longest price and its unit, than between two words', ['columns'],
    cells(2, ['Rye', '9,000'], ['12,000<small>won</small>', '11,000'], ['Spelt', '8,000'])],
  ['prices as close to their unit, and columns that stand apart', [],
    ['$19', '$49', '$99'].map(price => `<p style="display:flex;gap:2px;margin:0"><b>${price}</b><span>a month</span></p>`).join('') + cells(16, ['Monday', 'Rye'], ['Wednesday', 'Wheat'], ['Friday', 'Oats'])],
  ['a row that is wider than what the lines above it leave room for', ['margin'],
    `${lined('Bread')}${lined('Coffee')}<p style="display:flex;justify-content:space-between;width:calc(100% + 12px);margin:0"><b>Open</b><b>from nine to six</b></p>`],
  ['a text that is drawn into the margin on purpose, and one that leaves a room whose end nobody sees', [],
    `${lined('Bread')}${lined('Coffee')}<p style="margin:0 -12px 0 0;text-align:right">Open from nine to six</p><p style="width:60px;white-space:nowrap">Closed on Monday</p>`],
  ['a page that is wider than its screen, and for that a line in its margin and at the end of the screen, and a drawing of which only the pale side shows', ['spill'],
    `${lined('Bread')}${lined('Coffee')}<div style="display:grid;margin-top:20px"><b style="width:440px">Sixty loaves</b><p style="width:367px;text-align:right">Open from nine</p></div>
      <svg style="margin-left:300px" width="120" height="40"><path fill="#eadfce" d="M0 0h80v40H0z"/><path d="M80 0h40v40H80z"/></svg>`],
  ['a line of the page between two surfaces that nearly touch', ['seam'], surface(`background:${DARK}`) + surface('margin-top:1px;background:#b5532a')],
  // From 50.42 to 52.42px, where tenths make it from 50.5 to 52.4.
  ['two surfaces that are set two pixels apart', [], `<div style="padding-top:.0625px">${surface(`height:30.36px;background:${DARK}`)}${surface('margin-top:2px;background:#b5532a')}</div>`],
  // What is around each of them is 10.4px higher than it is.
  ['two surfaces that are turned and stand 11.4px apart', [], surface(`background:${DARK};rotate:3deg`) + surface('margin-top:11.42px;background:#b5532a;rotate:3deg')],
  ['two surfaces that touch half way between two pixels', [], `<div style="padding-top:.24px">${surface(`height:30.24px;background:${DARK}`)}${surface('background:#b5532a')}</div>`],
  ['a line that is drawn between two surfaces, and one between each two of a row', [],
    surface(`background:${DARK}`) + surface('height:1px;background:#6b7280') + surface('margin-bottom:20px;background:#b5532a') + row(1, 1, 1)],
  ['a bar that its style cuts short, beside four that are as long as their prices', ['bars'],
    chart([[245, '$0.0245'], [98, '$0.0098'], [49, '$0.0049'], [24.5, '$0.00245'], [18, '$0.0018']].map(([long, price]): Row => [strip(`width:${long}px;max-width:120px`), `${price}`]))],
  ['pillars of a drawing, of which the higher ones stand for less', ['bars'],
    `<svg width="200" height="240">${drawnPillar(0, 60, 72)}${drawnPillar(60, 120, 48)}${drawnPillar(120, 190, 30)}</svg>`],
  ['tracks of which one holds no bar, parts of bars with the number of the whole, labels as long as their words, and pillars with nothing but their years', [],
    `${chart([72, 48, 30, 0].map(onTrack))}${chart([stacked(30, 60, 120), stacked(50, 15, 95), stacked(20, 40, 80), stacked(44, 7, 61)])}
      ${['Oat milk 3', 'Rye 12', 'Wholemeal 7'].map(label => `<p style="width:max-content;padding:4px 12px;background:#eadfce">${label}</p>`).join('')}
      <div style="display:flex;align-items:flex-end;gap:24px">${pillar(200, 2019)}${pillar(170, 2021)}${pillar(60, 2026)}</div>`],
  ['two cards in a box that shows one of them and nothing of the other', ['sideways'],
    `<div style="display:flex;overflow-x:auto">${['One', 'Two'].map(word => `<p style="flex:0 0 100%;box-sizing:border-box;padding:12px;background:#eadfce">${word}</p>`).join('')}</div>`],
  ['a text that is cut off at the side of a box that can be scrolled, in a page that cannot', [],
    `<div style="overflow-x:clip"><div style="overflow-x:auto"><p style="width:700px;margin:0">${TEXT}</p></div></div>`],
  ['a title on the border of its box, with a ground of its own', [], `<div style="margin-top:30px;padding:0 20px 20px;border:1px solid ${DARK}">
    <h3 style="display:table;margin:-14px 0 12px;padding:0 8px;background:${PALE};font-size:18px;line-height:1.5">On the line</h3>${TEXT}</div>`],
  ['a word that fell off the end of a heading', ['lone'], heading('width:min-content', 'Seven&nbsp;years&nbsp;of&nbsp;burning less')],
  ['a justified line that is widened at the brackets of a title as well as between its words', ['loose'],
    '<p style="width:17em;text-align:justify;word-break:keep-all">잡지 『샘이깊은물』의 제호는 누구에게나익숙하지않은글자였다</p>'],
  ['small Hangul that runs down in two columns', ['tiny.hangul'], '<p style="writing-mode:vertical-rl;height:90px;font-size:7px">세로로 쓴 아주 작은 글입니다. 아무도 읽지 못합니다.</p>'],
  ['words on a card that is turned away and stretched in depth', [], `<p style="rotate:y 20deg;scale:1.1 1.1 1.2;margin:30px">${TEXT}</p>`],
  ['a line of Hangul that is turned a little', [], `<p style="width:16em;margin:30px 0;font-size:20px;white-space:nowrap;transform:rotate(-4deg)">오늘의 빵은 호밀빵입니다 · 내일은 쉽니다</p>`],
  ['a small word over a large one, a large first letter, a name on the line of its field, a ribbon, and words on a dark fade', [], odd],
  ['words of a page that begins at its right side, is wider than the screen and longer', ['spill'],
    `<style>body { direction: rtl }</style><p style="width:600px;padding:20px;background:${DARK};color:${PALE}">${TEXT.repeat(20)}</p>`],
  ['a word that was broken off by hand', [], heading('', 'Festival of the river<br>2027') + heading('white-space:pre-line', 'Festival of the river\n2027')],
]

async function see(browser: Browser, body: string, parts: readonly Part[] = []): Promise<Seen> {
  const html = `<body style="margin:20px;background:${PALE};color:${DARK};font:16px/1.5 sans-serif">${body}</body>`
  const drawing = await draw(browser, compose({ html, lang: 'en', css: '', parts, assets: new Map() }).drawn)
  try { return await drawing.see({ width: 390, height: 500, fixed: false, dark: false }) } finally { await drawing.close() }
}

test('each kind of damage is told by its name, and what only looks like it is not', { skip: !program }, async () => {
  const browser = await startBrowser(program!), amiss: string[] = []
  try {
    // Fonts differ from one system to the next, so a run tells of all pages and with what was said.
    for (const [what, told, body] of PAGES) {
      const { measured } = await see(browser, body)
      const broken = SEEN.filter(limit => verdictOf(limit, measured.filter(m => m.check === limit.check)).kind === 'broken').map(c => c.check)
      if (JSON.stringify(broken) !== JSON.stringify(told)) amiss.push(`${what}: ${JSON.stringify(told)} was to be told, and there is ${JSON.stringify(measured.filter(m => broken.includes(m.check)).map(m => `${m.check} ${m.value.join('/')}: ${m.say}`))}`)
    }
  } finally { await browser.close() }
  assert.deepEqual(amiss, [])
})

test('words that cannot be measured are told as not looked at, and not as free of faults', { skip: !program }, async () => {
  const browser = await startBrowser(program!)
  try {
    const { measured, unread } = await see(browser, '<p style="writing-mode:vertical-rl;height:5em">Words that run down</p><p style="font-variant-caps:all-small-caps">Small Capitals</p>')
    assert.deepEqual([...new Set(unread.map(u => `${u.at} ${u.why}`))], ['e1 unset', 'e2 unset'])
    assert.ok(!measured.some(m => m.check === 'covered' || m.check === 'overlap' || m.check === 'tight'))
    const others = await see(browser, `<p>${TEXT}</p><p style="color:transparent">Clear</p><p aria-hidden="true" style="color:#d8d0c4">12 loaves</p><p aria-hidden="true">→</p>`)
    assert.deepEqual(others.unread.map(u => u.why), ['clear', 'drawn'])
  } finally { await browser.close() }
})

test('a word that stands on several lines is told once, with the room that it has, and a line that may end where it does is not', { skip: !program }, async () => {
  const browser = await startBrowser(program!)
  try {
    // Without room for them a page of ours breaks words anywhere.
    const narrow = `<section style="overflow-wrap:anywhere"><p style="width:13px">14일</p><div role="img" aria-label="Buses"><b style="display:block;width:30px">17:50</b></div>
      <h2 style="width:90px;font-size:40px">Sourdough</h2><div style="width:7em">천천히 구워냈습니다</div><b aria-hidden="true" style="display:block;width:20px">2026</b></section>${full('모두 ‘가’', '의 말')}${full('모두 (나)', '는')}${full('모두 『다』', '의 말')}`
    const { facts, measured } = await see(browser, narrow), broken = measured.filter(m => SEEN.some(limit => limit.check === m.check && verdictOf(limit, [m]).kind === 'broken'))
    // Korean that is not set to keep its words whole breaks though the word would fit. Where it is, it breaks behind a closing mark.
    assert.deepEqual(Object.fromEntries(facts.lines.flatMap(l => (l.cut ? [[l.at, l.cut.has]] : []))), { e2: 13, e4: 30, e5: 90, e6: null, e7: 20, e10: null, e13: null, e16: null })
    assert.deepEqual(broken.map(m => m.check), Array<string>(8).fill('cut'))
    assert.deepEqual(facts.lines.flatMap(l => (l.cut?.joint ? [l.cut.word] : [])), ['‘가’의', '(나)는', '다』의'])
    assert.deepEqual(broken.flatMap(({ say }) => /[’)』]&#8288;\p{L}/u.exec(say) ?? []), ['’&#8288;의', ')&#8288;는', '』&#8288;의'])
    const others = await see(browser, `<p style="width:3.4em">Slow-baked</p><p lang="ja" style="width:3em">東京の朝はパンで始まる</p><p style="width:6em;hyphens:auto">International understanding</p>
      <p style="width:6em;margin:40px 0;rotate:90deg">Bread of the day</p><p>S<br>L<br>O<br>W</p>${full('모두 ‘가’', '&#8288;의 말')}${full('모두 (나)', ' 다라')}`)
    assert.ok(others.facts.lines.length > 12 && others.facts.lines.every(l => !l.cut))
  } finally { await browser.close() }
})

test('what hides a text or runs through it is named, and a text in the colour of what is behind it is not told as hidden', { skip: !program }, async () => {
  const browser = await startBrowser(program!)
  try {
    const { measured } = await see(browser, `<p style="position:relative;width:max-content">Sixty loaves<b style="position:absolute;left:1em;top:0;width:3em;height:100%;background:#b5532a"></b></p>
      <div style="position:relative;padding:20px;height:120px;background:#b5532a;font:700 24px/1 sans-serif">Bread for sale<b style="position:absolute;left:40px;top:4px;writing-mode:vertical-rl;color:#fff;font:60px/1 sans-serif">██</b></div>
      <div style="position:relative;height:30px"><i style="position:absolute;width:2em;height:30px;background:${DARK}"></i><p style="position:absolute;left:10px;margin:0">01:10 oven on</p></div>
      <p style="position:relative;width:max-content">Twelve loaves${across('left:-12px;right:-12px;top:50%')}</p>
      <p style="position:relative;width:max-content;margin-top:1500px">Thirteen loaves${across('left:-12px;right:-12px;top:50%')}</p>`)
    const broken = measured.filter(m => SEEN.some(limit => limit.check === m.check && verdictOf(limit, [m]).kind === 'broken'))
    assert.deepEqual(broken.map(m => [m.check, ...m.say.match(/\be\d+\b/g) ?? []]), [['covered', 'e2', 'e1'], ['covered', 'e4', 'e3'], ['contrast', 'e7', 'e6'], ['struck', 'e8', 'e9'], ['struck', 'e10', 'e11']])
  } finally { await browser.close() }
})

test('a page that is too wide names what makes it so, and neither what is as wide for that nor what can be scrolled', { skip: !program }, async () => {
  const browser = await startBrowser(program!), tooWide = async (html: string) => (await see(browser, html)).facts.tooWide
  try {
    assert.deepEqual(await tooWide(`<pre style="overflow:auto"><code>${TEXT}</code></pre><section><p style="white-space:nowrap">${TEXT}</p></section>`), ['e4'])
    assert.deepEqual(await tooWide('<main style="display:grid"><section style="min-width:460px"><p>Rye</p><p>Spelt</p></section><ul><li>Open from nine</li></ul></main>'), ['e2'])
    // Each of these has room by itself, and their row or table has none for all.
    assert.deepEqual(await tooWide('<div style="display:flex"><b style="flex:0 0 200px">Rye</b><b style="flex:0 0 200px">Spelt</b></div>'), ['e1'])
    assert.deepEqual(await tooWide(`<table>${`<tr>${'<td style="padding:0 50px">Rye</td>'.repeat(4)}</tr>`.repeat(5)}</table>`), ['e1'])
    assert.deepEqual(await tooWide('<h2 style="width:500px">Rye</h2><p style="width:600px">Spelt</p>'), ['e2', 'e1'])
    // What comes in from the side is held against the edge as it ends, and drawn so.
    const { facts, lines } = await see(browser, '<style>@keyframes come { from { translate: 900px; opacity: 0 } }</style><p style="animation:come 9s">Sixty loaves</p><p style="width:500px">Rye</p>')
    assert.deepEqual([facts.tooWide, lines.map(l => l.absent)], [['e2'], [false, false]])
  } finally { await browser.close() }
})

test('what an author means holds for a part of a line too, and beside what a box around it means', { skip: !program }, async () => {
  const browser = await startBrowser(program!)
  try {
    const { measured, unread } = await see(browser, `<section data-meant="tiny: a stamp"><p data-meant="contrast: pale ink" style="font-size:9px;color:#d8d0c4">A stamp in the corner</p></section>
      <p>Words with a <span data-meant="Contrast: as if from far away" style="color:#d8d0c4">pale part</span></p><p data-meant="contrast, just so">More words</p>`)
    const broken = measured.filter(m => SEEN.some(limit => limit.check === m.check && verdictOf(limit, [m]).kind === 'broken'))
    assert.deepEqual(broken.map(m => m.meant).toSorted(), ['a stamp', 'as if from far away', 'pale ink'])
    assert.ok(unread.some(u => u.why === 'meant'))
    // At the place of a part it holds for all that the part draws there, and nowhere else.
    const PALE_INK = '<p style="color:#d8d0c4">Bread</p><p style="color:#d8d0c4"><slot></slot></p>', lines = '<pale-lines data-meant="contrast: pale ink">at ten</pale-lines><pale-lines>at noon</pale-lines><pale-lines data-meant="pale ink">at six</pale-lines>'
    const placed = await see(browser, lines, [{ name: 'pale-lines', html: PALE_INK }]), pale = placed.measured.filter(m => m.check === 'contrast' && m.at)
    // The four lines of the other two places have the same colours, so they are told together.
    assert.deepEqual(pale.map(m => [m.at, m.meant, m.say.match(/and (\d) more/)?.[1]]), [['e1', 'pale ink', '1'], ['e2', undefined, '3']])
    assert.deepEqual(placed.unread.filter(u => u.why === 'meant').map(u => u.at), ['e3'])
  } finally { await browser.close() }
})

test('a text that is cut off is told by how many of its lines are, whatever stands in them', { skip: !program }, async () => {
  const browser = await startBrowser(program!)
  try {
    const { measured } = await see(browser, '<p style="margin:0;height:52px;overflow:hidden">One<br>Two<br>Three <b>and</b> a half<br>Four<br>Five</p>')
    assert.match(measured.find(m => m.check === 'clipped')!.say, /\b3\b.*\b5\b.*\be1\b/)
  } finally { await browser.close() }
})

test('a pale text over a gradient is one fault, however many lines it has', { skip: !program }, async () => {
  const browser = await startBrowser(program!)
  try {
    const { measured } = await see(browser, `<p style="width:12em;color:#cfc6ba;background:linear-gradient(${PALE}, #d9d0c4)">${TEXT}</p>`)
    assert.equal(measured.filter(m => m.check === 'contrast').length, 1)
  } finally { await browser.close() }
})

test('two texts that lie on each other are told with the place of each', { skip: !program }, async () => {
  const browser = await startBrowser(program!)
  try {
    const { measured } = await see(browser, '<p style="margin:0">Slow bread</p><p style="margin:-20px 0 0 30px">Sixty loaves</p>')
    const told = measured.filter(m => m.check === 'overlap').flatMap(m => [...m.say.matchAll(/(e\d+) "([^"]*)"/g)]).map(([, mark, words]) => [mark, words])
    assert.deepEqual(told, [['e2', 'Sixty loaves'], ['e1', 'Slow bread']])
  } finally { await browser.close() }
})

// Every kind of box that a slide has as shapes, drawn by the browser as a page
// and once more from those shapes. Whoever looks at both sees the same.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { painted } from '../../src/carry/slides/order.ts'
import { read } from '../../src/carry/slides/read.ts'
import { type Drawn, groundOf, outlineOf, pageGround } from '../../src/carry/slides/shapes.ts'
import { startBrowser } from '../../src/eyes/browser.ts'
import { draw, type Region } from '../../src/eyes/look.ts'
import { browser as program } from '../program.ts'
import { furthest, redrawn } from '../redrawn.ts'

const box = (style: string, inside = '') => `<div style="${style}">${inside}</div>`
const CELLS: readonly string[] = [
  // Borders and grounds.
  box('background:#ffbe5a;border:6px solid #1c2a4a;border-radius:12px'), box('background:#ffbe5a;border:6px solid #1c2a4a66;border-radius:12px'), box('background:#ffbe5a content-box;padding:12px 4px;border:2px solid #1c2a4a'), box('background:#ffbe5a;background-clip:padding-box;border:8px solid #1c2a4a66;border-radius:20px'),
  box('background:#ffbe5a;border:4px solid #1c2a4a;border-radius:50%'), box('background:#ffbe5a;border-radius:40px 0 40px 10px / 20px 0 30px 40px'), box('background:#ffbe5a;border:20px solid #1c2a4a;border-radius:6px'), box('background:#ffbe5a;border:9px double #1c2a4a;border-radius:10px'), box('background:#ffbe5a;border-radius:min(50%, 14px) calc(10% + 4px)'),
  // Sides that are not alike.
  box('background:#dfe6ee;border-left:6px solid #d9573c;border-radius:14px'), box('background:#fff;border:1px solid #1c2a4a;border-left:6px solid #d9573c;border-radius:14px'), box('width:0;height:0;border:30px solid transparent;border-bottom-color:#d9573c'), box('width:80px;height:80px;border:10px solid #dfe6ee;border-top-color:#d9573c;border-radius:50%'),
  box('width:80px;height:80px;border:10px solid #d9573c;border-right-color:transparent;border-radius:50%'), box('border:16px solid;border-color:#d9573c #ffbe5a #1c2a4a #4a7f6b'), box('border:12px solid #1c2a4a66;border-top:0'), box('border:1px solid #1c2a4a;border-bottom:6px double #d9573c'),
  // Gradients.
  box('background:linear-gradient(90deg,#1c2a4a,#ffbe5a)'), box('background:linear-gradient(to bottom right,#1c2a4a,#ffbe5a);border-radius:14px'), box('background:linear-gradient(30deg,#1c2a4a 10%,#d9573c,#ffbe5a 80%)'), box('font-size:10px;background:linear-gradient(90deg,#1c2a4a 2em,#ffbe5a 2em 5vmin,#d9573c calc(100% - 1rem))'),
  box('background:linear-gradient(#1c2a4a,transparent)'), box('background:linear-gradient(200deg,#1c2a4a80,transparent 70%) #ffbe5a'), box('background:linear-gradient(#d9573c,#d9573c) 10px 100% / 40% 8px no-repeat #dfe6ee'), box('background:linear-gradient(90deg,#1c2a4a,#ffbe5a);border:10px solid #d9573c;border-radius:20px'),
  box('background:linear-gradient(90deg in oklch longer hue,#d9573c,#4a7f6b)'), box('color:#4a7f6b;background:linear-gradient(90deg,currentcolor,color-mix(in oklab,currentcolor,#fff))'), box('background:linear-gradient(90deg,#d9573c80,transparent),linear-gradient(#ffbe5a,#1c2a4a)'), box('background:linear-gradient(#ffbe5a,#1c2a4a) fixed'),
  // Shadows.
  box('background:#fff;box-shadow:0 6px 16px #1c2a4a80'), box('background:#ffbe5a;border:3px solid #1c2a4a;box-shadow:6px 6px 0 #1c2a4a'), box('background:#fff;border-radius:10px;box-shadow:0 0 0 4px #4a7f6b,0 6px 16px #1c2a4a80'), box('background:#ffffff80;box-shadow:8px 8px 0 #1c2a4a'), box('border-radius:4px;box-shadow:0 0 0 14px #4a7f6b'),
  box('background:#1c2a4a;border-radius:12px;box-shadow:inset 0 3px 0 #ffffff80'), box('background:#dfe6ee;border:4px solid #1c2a4a;border-radius:12px;box-shadow:inset 0 0 0 5px #ffbe5a'), box('background:#fff;box-shadow:0 14px 24px -8px #1c2a4a'), box('background:#fff;border:2px solid #1c2a4a;border-radius:8px;box-shadow:5px 5px 0 #ffbe5a,10px 10px 0 #4a7f6b'),
  box('background:#dfe6ee;border-radius:8px;outline:3px solid #4a7f6b;outline-offset:4px'),
  // What a box around it hides, turns or makes half clear.
  box('overflow:hidden;border-radius:24px;background:#dfe6ee', box('height:20px;background:#ffbe5a') + box('width:60px;height:60px;margin:10px 0 0 60px;border:6px solid #1c2a4a;border-radius:50%;background:#d9573c')),
  box('overflow:hidden;rotate:15deg;background:#dfe6ee', box('margin:24px 0 0 40px;width:90px;height:90px;border-radius:20px;background:linear-gradient(90deg,#d9573c,#ffbe5a)')), box('overflow:hidden;position:static;margin:20px 24px;background:#dfe6ee', box('position:absolute;left:90px;top:50px;width:50px;height:50px;background:#d9573c')),
  box('contain:paint;border:5px solid #1c2a4a', box('position:fixed;left:50px;top:20px;width:90px;height:20px;background:#d9573c')), box('rotate:20deg;scale:1.2 .8;background:#ffbe5a;border:4px solid #1c2a4a;border-radius:10px;box-shadow:6px 6px 0 #4a7f6b'), box('scale:-1 1;background:linear-gradient(90deg,#1c2a4a,#ffbe5a);border-left:8px solid #d9573c;border-radius:16px'),
  box('zoom:1.5;left:10px;top:10px;width:60px;height:40px;background:linear-gradient(90deg,#1c2a4a 10px,#ffbe5a);border:3px solid #d9573c;border-radius:10px 50%'), box('opacity:.5;background:#ffbe5a;border:10px solid #1c2a4a;border-radius:16px'),
  '<p style="margin:0;font:16px/26px sans-serif;color:#0000"><span style="background:#ffbe5a;border:3px solid #1c2a4a;border-radius:8px;padding:0 6px">Slow bread is baked twice</span></p>', '<p style="margin:0;font:16px/26px sans-serif;color:#0000"><span style="background:#ffbe5a;border:3px solid #1c2a4a66;border-radius:8px;padding:0 6px;box-decoration-break:clone">Slow bread is baked twice</span></p>',
]
const COLUMNS = 8, WIDE = 150, HIGH = 110, SHEET: Region = { x: 0, y: 0, width: COLUMNS * WIDE, height: Math.ceil(CELLS.length / COLUMNS) * HIGH }
const placeOf = (i: number): Region => ({ x: (i % COLUMNS) * WIDE, y: Math.floor(i / COLUMNS) * HIGH, width: WIDE, height: HIGH })
const PAGE = `<!doctype html><title>.</title><style>html{height:100%} body{margin:0;background:linear-gradient(#fff,#cfd9e4)} i{position:absolute;width:${WIDE}px;height:${HIGH}px} i>*{position:absolute;left:24px;top:20px;width:100px;height:60px;box-sizing:border-box}</style>${CELLS.map((cell, i) => `<i style="left:${placeOf(i).x}px;top:${placeOf(i).y}px">${cell}</i>`).join('')}`

test('boxes look the same as shapes, whatever their borders, grounds and shadows are', { skip: !program }, async () => {
  const browser = await startBrowser(program!)
  try {
    const sheet = await draw(browser, PAGE), told: string[] = []
    await sheet.wants({ ...SHEET, fixed: true, dark: false })
    const seen = await sheet.pixels(SHEET, 1), page = await read(sheet), tell = (odd: string, what: string) => { if (odd !== 'softened') told.push(`${odd}: ${what}`) }
    const drawn = painted(page).flatMap(({ what, of }): readonly Drawn[] => (what === 'ground' ? groundOf(of, page, SHEET, tell) : what === 'outline' ? outlineOf(of, page, SHEET, tell) : [])), ground = pageGround(page, SHEET)
    assert.deepEqual(told, [])
    const again = await draw(browser, redrawn(ground!, drawn.flatMap(one => (one.kind === 'shape' ? [one] : [])), SHEET))
    await again.wants({ ...SHEET, fixed: true, dark: false })
    // A blur is made another way for a filter than for a shadow, and a colour is rounded twice.
    const SAME = 6, shown = await again.pixels(SHEET, 1), amiss = CELLS.flatMap((cell, i) => { const { by, x, y } = furthest(seen, shown, placeOf(i)); return by > SAME ? [`${cell} is ${by} off at ${x - placeOf(i).x},${y - placeOf(i).y}`] : [] })
    assert.deepEqual(amiss, [])
  } finally { await browser.close() }
})

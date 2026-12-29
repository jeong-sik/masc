// Foundations that have no page, for tests: one that decides a little of
// everything under names that nobody else uses, one with the usual names, and
// some that hold little.
import { decided } from './decided.ts'

const swatches = Array.from({ length: 30 }, (_, i) => `  clay-${i + 1} = oklch(${(0.3 + i / 50).toFixed(2)} 0.1 ${i * 12})`).join('\n')

export const kiln = decided(`foundation kiln "what the potter wrote on the wall"
colour
  slip = #f2e6d0 | dark: #2a1a10      because it is poured over every pot
  soot = #2b1d14 | dark: #f2e6d0
  ember = #c2410c | dark: #fb923c     because the fire is seen from the road
  glaze = #1f7a6d                     because the river runs green in March
  haze = alpha(soot, 12%)
type
  sign.face = "Georgia", serif
  sign.weight = 800
  sign.lead = 1.1
scale
  sign.size = 40px..96px              because it is read from a cart
  tag.size = 14px
space
  shelf = 18px..30px
shape
  lip = 3px
  cast = shadow(0, 2px, 8px, haze)
motion
  settle = 240ms                      because a lid that falls faster breaks
  drop = curve(0.2, 0, 0, 1)
keep contrast(soot, slip) >= 7        because orders are read in the smoke
keep area(ember) <= 3%
keep sizes <= 2`)

export const quay = decided(`foundation quay "the first ferry, before six"
colour
  paper = #0f3d3e
  ink = #f6efe2
  accent = #ffb000                    because a lamp stands at the pier
  accent.ink = #1d1300
scale
  title.size = 36px..80px
  text.size = 16px
keep contrast(ink, paper) >= 7
keep area(accent) <= 4%               because there is one lamp`)

export const palette = decided(`foundation thirty\ncolour\n${swatches}`)
export const lines = decided('foundation lines\nspace\n  hair = 2px\n  hand = 60px..96px   because a new thought begins a hand lower')
export const door = decided('foundation door\nmotion\n  swing = 260ms\n  latch = curve(0.3, 1.6, 0.5, 1)   because it goes too far and comes back')

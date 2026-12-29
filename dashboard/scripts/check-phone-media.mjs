// Fails when a stylesheet decides on its own, by width alone, whether it is on a phone,
// or looks for the shell to learn it.
//
// The shell picks the phone layout once (isMobileViewport in
// src/shell/shell-state.ts): a window narrower than 768px, or a phone's screen held
// either way, which is 926px wide on its side. It marks that choice on the root
// and the shell as data-mobile="true", and the shell's own markup changes with it. A rule written
// as @media (max-width: 767px), or its other side (min-width: 768px), misses the
// phone on its side, so the page shows half a phone layout. Phone rules read the
// mark instead:
//   :where(:root[data-mobile="true"]) { .rule { ... } }
// A rule that asks the root or the body for a shell inside, as :root:has(.ap-shell[...])
// does, gives the same answer, but the browser styles the whole page again after any
// change below them, on every click and key.
// A query that adds a height, such as (max-width: 767px), (max-height: 480px),
// fits a panel to a small screen of any kind and is left alone.

import { readdirSync, readFileSync } from 'node:fs'
import { dirname, join, resolve, sep } from 'node:path'
import { fileURLToPath } from 'node:url'

const src = resolve(dirname(fileURLToPath(import.meta.url)), '..', 'src')
const REM_PX = 16
// One media condition on the width, at the phone's edge: below 768px or from 768px up.
const WIDTH_CONDITION = /^\(\s*(?:(max|min)-width\s*:\s*([\d.]+)(px|rem|em)|width\s*(<=?|>=?)\s*([\d.]+)(px|rem|em))\s*\)$/
const MEDIA_TYPE = /^(?:only\s+)?(?:screen|all)\s+and\s+/

const pixels = (value, unit) => Number(value) * (unit === 'px' ? 1 : REM_PX)

function isPhoneWidth(part) {
  const match = WIDTH_CONDITION.exec(part.replace(MEDIA_TYPE, ''))
  if (!match) return false
  const px = match[1] ? pixels(match[2], match[3]) : pixels(match[5], match[6])
  return px >= 767 && px <= 768
}

function phoneQueries(path) {
  const text = readFileSync(join(src, path), 'utf8')
    .replace(/\/\*[\s\S]*?\*\//g, comment => comment.replace(/[^\n]/g, ' '))
  const lineOf = index => text.slice(0, index).split('\n').length
  const searches = [...text.matchAll(/:has\(\s*\.ap-shell\[data-mobile[^)]*\)/g)]
    .map(match => `src/${path}:${lineOf(match.index)}: ${match[0]}`)
  return [...text.matchAll(/@media\b([^{;]*)\{/g)].flatMap((match) => {
    const parts = (match[1] ?? '').replace(/\s+/g, ' ').trim().split(',').map(part => part.trim())
      .filter(part => !/^(?:only\s+)?print$/.test(part))
    if (parts.length === 0 || !parts.every(isPhoneWidth)) return []
    return [`src/${path}:${lineOf(match.index)}: @media ${parts.join(', ')}`]
  }).concat(searches)
}

const files = readdirSync(src, { recursive: true, encoding: 'utf8' })
  .map(path => path.split(sep).join('/'))
  .filter(path => path.endsWith('.css'))

const violations = files.flatMap(phoneQueries)

if (violations.length > 0) {
  console.error('Phone rules read the root\'s mark, :where(:root[data-mobile="true"]), not a width or the shell:')
  for (const violation of violations) console.error(`  ${violation}`)
  process.exit(1)
}
console.log(`check-phone-media: ${files.length} stylesheets, every phone rule reads data-mobile`)

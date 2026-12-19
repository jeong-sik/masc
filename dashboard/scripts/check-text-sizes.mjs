// Fails when dashboard text sets a literal size under 11px.
//
// Small text takes an --fs token (--fs-10, --fs-11, --fs-12). The UI scale
// preference multiplies those tokens, and on a phone they never drop under
// 11px, the smallest size Apple's HIG gives for iOS text
// (src/styles/user-prefs.css). A literal 10px or 0.63rem gets neither. The
// check reads font-size and font declarations in stylesheets, Tailwind
// text-[Npx] classes, and inline fontSize strings.

import { readdirSync, readFileSync } from 'node:fs'
import { dirname, join, resolve, sep } from 'node:path'
import { fileURLToPath } from 'node:url'

const src = resolve(dirname(fileURLToPath(import.meta.url)), '..', 'src')
const FLOOR_PX = 11
const REM_PX = 16

// Left out, each with why the rule does not apply there.
const EXEMPT = new Map([
  // An SVG drawing the reader pans and zooms; its labels grow with it.
  ['workspaces/knowledge/memory-graph-view.css', 'pan-and-zoom SVG drawing'],
])
// Artifact pages run in an iframe that has no dashboard tokens.
const EXEMPT_DIRECTORIES = ['lib/artifact-foundation/']

const CSS_DECLARATION = /(?<![\w-])font(?:-size)?\s*:([^;}]*)/g
const CSS_LENGTH = /(?<![\w.-])(\d*\.?\d+)(px|rem)\b/g
const TS_SIZE = /text-\[(\d*\.?\d+)px\]|fontSize:\s*['"`](\d*\.?\d+)px/g

const pixels = (value, unit) => Number(value) * (unit === 'rem' ? REM_PX : 1)

function sizesOnLine(path, line) {
  if (path.endsWith('.css')) {
    return [...line.matchAll(CSS_DECLARATION)]
      .flatMap(declaration => [...(declaration[1] ?? '').matchAll(CSS_LENGTH)])
      .map(match => pixels(match[1], match[2]))
  }
  return [...line.matchAll(TS_SIZE)].map(match => Number(match[1] ?? match[2]))
}

const files = readdirSync(src, { recursive: true, encoding: 'utf8' })
  .map(path => path.split(sep).join('/'))
  .filter(path => /\.(css|ts)$/.test(path) && !path.endsWith('.test.ts') && !path.endsWith('.d.ts'))
  .filter(path => !EXEMPT.has(path) && !EXEMPT_DIRECTORIES.some(directory => path.startsWith(directory)))

const violations = files.flatMap(path =>
  readFileSync(join(src, path), 'utf8')
    .split('\n')
    .flatMap((line, index) =>
      sizesOnLine(path, line).some(px => px < FLOOR_PX) ? [`src/${path}:${index + 1}: ${line.trim()}`] : []))

if (violations.length > 0) {
  console.error(`Text set under ${FLOOR_PX}px without an --fs token (use var(--fs-10), var(--fs-11) or var(--fs-12)):`)
  for (const violation of violations) console.error(`  ${violation}`)
  process.exit(1)
}
console.log(`check-text-sizes: ${files.length} files, no literal text size under ${FLOOR_PX}px`)

// Files that the engine reads beside its code. The bundle that travels inside
// masc has them in its own folder, or in itself, and replaces this module.
import { readFileSync } from 'node:fs'

export const subsetter = new URL(import.meta.resolve('harfbuzzjs/dist/harfbuzz-subset.wasm'))
/** What the words of screen.json mean, as it is written for the engine itself. */
export const screenTypes = readFileSync(new URL('./native/screen-types.ts', import.meta.url), 'utf8')

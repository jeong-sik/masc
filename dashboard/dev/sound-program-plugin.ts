import { execFileSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import type { Plugin } from 'vite'

/** `import program from 'virtual:masc-sound'` gives a SoundProgram. */
const MODULE = 'virtual:masc-sound'
const RESOLVED = `\0${MODULE}`
const SOURCE = fileURLToPath(new URL('../../tools/sound', import.meta.url))
const TARGET = 'wasm32-unknown-unknown'
const BUILT = `${SOURCE}/target/${TARGET}/release/masc_sound.wasm`

/** Where the page finds the program, or why this dashboard was built without it. */
export type SoundProgram = { readonly url: string } | { readonly missing: string }

function build(): { readonly bytes: Buffer } | { readonly missing: string } {
  try {
    execFileSync('cargo', ['build', '--release', '--locked', '--lib', '--target', TARGET, '--target-dir', 'target'], {
      cwd: SOURCE,
      encoding: 'utf8',
      stdio: ['ignore', 'ignore', 'pipe'],
    })
    return { bytes: readFileSync(BUILT) }
  } catch (error) {
    const { code, stderr } = error as NodeJS.ErrnoException & { readonly stderr?: string }
    if (code === 'ENOENT') return { missing: 'cargo is not installed' }
    return { missing: stderr?.trim().split('\n').at(-1) ?? String(error) }
  }
}

/**
 * Builds the arithmetic of the music player (tools/sound) with cargo and adds
 * it to the bundle. The repository holds no binaries. Where it cannot be built
 * the dashboard is built without it, and the player says why when it is asked
 * to play. The release workflow does not accept that.
 */
export function soundProgramPlugin(): Plugin {
  let serving = false
  return {
    name: 'masc-dashboard-sound-program',
    configResolved(config) {
      serving = config.command === 'serve'
    },
    resolveId: id => (id === MODULE ? RESOLVED : undefined),
    load(id) {
      if (id !== RESOLVED) return undefined
      const built = build()
      if ('missing' in built) {
        this.warn(`the music player is left out: tools/sound was not built: ${built.missing}`)
        return `export default ${JSON.stringify(built)}`
      }
      if (serving) {
        return `export default { url: 'data:application/wasm;base64,${built.bytes.toString('base64')}' }`
      }
      const reference = this.emitFile({ type: 'asset', name: 'masc-sound.wasm', source: built.bytes })
      return `export default { url: import.meta.ROLLUP_FILE_URL_${reference} }`
    },
  }
}

/** For tests, which have no sound: the program is said to be missing. */
export function withoutSoundProgramPlugin(): Plugin {
  return {
    name: 'masc-dashboard-without-sound-program',
    resolveId: id => (id === MODULE ? RESOLVED : undefined),
    load: id => (id === RESOLVED ? `export default { missing: 'tests have no sound' }` : undefined),
  }
}

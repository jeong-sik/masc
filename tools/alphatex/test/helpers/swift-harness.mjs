import { spawnSync } from 'node:child_process'
import { fileURLToPath } from 'node:url'
import { midiDriver, sourceGroups, sourcePaths } from '../../native-programs.mjs'

// The MIDI sources with the scripted driver in place of the system's, so a
// harness decides the same way on macOS and Linux and opens no device.
const scripted = fileURLToPath(new URL('../../native/test-midi-driver.swift', import.meta.url))
export const deviceFree = (group, { without = [] } = {}) =>
  [...sourcePaths(sourceGroups[group], { without: [midiDriver, ...without] }), scripted]

function run(command, args) {
  const result = spawnSync(command, args, { encoding: 'utf8' })
  if (result.error) throw result.error
  if (result.status !== 0) throw new Error(`${command} ended with ${result.signal ?? result.status}\n${result.stdout}${result.stderr}`)
  return result.stdout.trim()
}
// Compile `sources` for this system, run the result and return what it printed.
export function runSwift(sources, output, args = [], defines = []) {
  const [command, ...first] = process.platform === 'darwin' ? ['xcrun', 'swiftc'] : ['swiftc']
  run(command, [...first, ...['MIDI_LIBRARY', ...defines].flatMap(value => ['-D', value]), ...sources, '-module-cache-path', `${output}.modules`, '-o', output])
  return run(output, args)
}

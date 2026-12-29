#!/usr/bin/env node
// The Swift programs of the music runtime and the sources each one is made of.
// The installer, CI and the native harnesses all compile from this table, so a
// source added to a program reaches every one of them.
import { spawn } from 'node:child_process'
import { access, chmod, mkdtemp, rename, rm } from 'node:fs/promises'
import { constants, realpathSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = fileURLToPath(new URL('.', import.meta.url))

const linux = process.platform === 'linux'

// The device calls of each system are in their own sources. Linux also has its
// edition of the AVFoundation types that the audio programs are written with.
export const midiDriver = linux ? 'AlsaMidi' : 'CoreMidi'
const audioDevice = linux ? ['Digest', 'UsbIdentity', ...['AudioFormat', 'AudioFile', 'Resampler', 'SoundCard', 'AlsaPlayback', 'AudioEngine'].map(name => `linux/${name}`)]
  : ['CoreAudioDevice']
const capture = linux ? ['linux/AlsaCapture', 'linux/MonitorNode'] : ['CoreAudioCapture']
const audition = linux ? 'linux/Audition' : 'Audition'
const midi = ['Program', 'HostClock', 'MidiEndpoints', 'MidiWire', midiDriver, ...(linux ? ['Digest', 'UsbIdentity'] : [])]
const ump = [...midi, 'MidiTransport', 'UmpTransport', 'UmpOutput', 'UmpState']
const sourceMidi = [...ump, 'UmpRegions', 'HybridMidiTransport', 'UmpLoopTransport']
const audio = ['Program', 'HostClock', 'AudioFailure', ...audioDevice]
const clocks = ['AudioFailure', 'WaveLoopClock', 'SourceAudioClock', 'CaptureAudioClock', 'PulseAudioClock', 'PulseLoopClock']

export const sourceGroups = { audio, midi, ump, sourceMidi, clocks }

// `script` marks a program whose first source holds top-level code instead of
// an `@main` type. The ones with a `macOnly` mark are not on Linux: there is no
// Cubase for it, and the others need MIDI 2.0, which AlsaMidi does not speak.
export const programs = {
  'music-native': { sources: [...audio, ...capture, ...midi, 'MusicSession'],
    frameworks: ['AVFoundation', 'CoreAudio', 'CoreMIDI', 'AudioToolbox'], infoPlist: true },
  'music-cubase': { sources: ['CubaseProject'], frameworks: ['AppKit'], script: true, macOnly: true },
  'music-transport': { sources: [...audio, audition, 'MusicTransport'], frameworks: ['AVFoundation', 'CoreAudio'] },
  'music-pcm-output': { sources: [...audio, 'PcmRing', 'PcmOutput'], frameworks: ['AVFoundation', 'CoreAudio'] },
  'music-midi': { sources: [...midi, 'MidiTransport', 'Digest', 'MidiRenderProjection'], frameworks: ['CoreMIDI'] },
  'music-midi-clip': { sources: [...ump, 'MidiClipTransport'], defines: ['MIDI_LIBRARY'], frameworks: ['CoreMIDI'], macOnly: true },
  'music-arrangement': { sources: [...audio, 'Digest', 'WaveArrangement', ...clocks, ...sourceMidi], defines: ['MIDI_LIBRARY'],
    frameworks: ['AVFoundation', 'CoreAudio', 'CoreMIDI'] },
  'music-midi-input': { sources: [...midi, 'MidiInput'], frameworks: ['CoreMIDI'] },
  'music-midi-live': { sources: [...sourceMidi, 'UmpLiveInput', ...clocks, 'LiveMidiReservations', 'LiveMidiMain'],
    defines: ['MIDI_LIBRARY'], frameworks: ['CoreMIDI'], macOnly: true },
}

function program(name) {
  if (!Object.hasOwn(programs, name)) throw new Error(`unknown music program: ${name}`)
  return programs[name]
}

// `without` names the sources a harness replaces with its own edition. A name
// the list does not hold is an error: the harness would compile both.
export function sourcePaths(names, { without = [] } = {}) {
  for (const name of without) if (!names.includes(name)) throw new Error(`${name} is not one of these sources`)
  return [...new Set(names)].filter(name => !without.includes(name)).map(name => join(here, 'native', `${name}.swift`))
}
export const programSources = (name, options) => sourcePaths(program(name).sources, options)

export function compileArguments(name, output) {
  const { frameworks, defines = [], script = false, infoPlist = false } = program(name)
  return [...(script ? [] : ['-parse-as-library']), ...defines.flatMap(value => ['-D', value]), '-O',
    ...programSources(name), '-o', output,
    ...(linux ? ['-I', join(here, 'native', 'alsa')] : [...frameworks.flatMap(value => ['-framework', value]),
      ...(infoPlist ? ['-sectcreate', '__TEXT', '__info_plist', join(here, 'native', 'Info.plist')]
        .flatMap(value => ['-Xlinker', value]) : [])])]
}

export function compileProgram(name, output, { signal } = {}) {
  return new Promise((resolve, reject) => {
    if (linux && program(name).macOnly) throw new Error(`${name} has no Linux edition`)
    const [command, ...first] = linux ? ['swiftc'] : ['xcrun', 'swiftc']
    const compiler = spawn(command, [...first, ...compileArguments(name, output)],
      { stdio: ['ignore', 'inherit', 'inherit'], signal })
    compiler.once('error', reject)
    compiler.once('close', (code, killed) => code === 0 ? resolve()
      : reject(new Error(`${name} did not compile (${killed ?? `exit ${code}`})`)))
  })
}

// A running program is never overwritten: each one is compiled beside its
// place and renamed into it, and a program already there is left alone.
export async function installPrograms(directory, { signal } = {}) {
  for (const [name, { macOnly }] of Object.entries(programs)) {
    if (linux && macOnly) continue
    const place = join(directory, name)
    if (await access(place, constants.X_OK).then(() => true, () => false)) continue
    const scratch = await mkdtemp(join(directory, `.${name}.`))
    try {
      const built = join(scratch, name)
      await compileProgram(name, built, { signal })
      await chmod(built, 0o755)
      await rename(built, place)
    } finally { await rm(scratch, { recursive: true, force: true }) }
  }
}

// Node resolves links in the module's own path but not in the one it was
// started with, so an install under a linked folder compares the real paths.
if (process.argv[1] && fileURLToPath(import.meta.url) === realpathSync(process.argv[1])) {
  const stop = new AbortController()
  for (const name of ['SIGINT', 'SIGTERM', 'SIGHUP']) process.once(name, () => stop.abort())
  const [command, name, output, ...rest] = process.argv.slice(2)
  try {
    if (command === 'install' && name && output === undefined) await installPrograms(name, stop)
    else if (command === 'compile' && name && output && !rest.length) await compileProgram(name, output, stop)
    else throw new Error('usage: native-programs.mjs install DIRECTORY | compile PROGRAM OUTPUT')
  } catch (error) { console.error(error.message); process.exitCode = 1 }
}

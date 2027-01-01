#!/usr/bin/env node
// The Swift programs of the music runtime and the sources each one is made of.
// The installer, CI and the native harnesses all compile from this table, so a
// source added to a program reaches every one of them.
import { spawn, spawnSync } from 'node:child_process'
import { access, chmod, copyFile, mkdtemp, readFile, rename, rm } from 'node:fs/promises'
import { constants, realpathSync } from 'node:fs'
import { join, relative } from 'node:path'
import { fileURLToPath } from 'node:url'
import { isDeepStrictEqual } from 'node:util'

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

// Cubase needs AppKit and is only part of the macOS install.
export const programs = {
  'music-native': { sources: [...audio, ...capture, ...midi, 'MusicSession'],
    frameworks: ['AVFoundation', 'CoreAudio', 'CoreMIDI', 'AudioToolbox'], infoPlist: true },
  'music-cubase': { sources: ['Program', 'CubaseProject'], frameworks: ['AppKit'], macOnly: true },
  'music-transport': { sources: [...audio, audition, 'MusicTransport'], frameworks: ['AVFoundation', 'CoreAudio'] },
  'music-pcm-output': { sources: [...audio, 'PcmRing', 'PcmOutput'], frameworks: ['AVFoundation', 'CoreAudio'] },
  'music-midi': { sources: [...midi, 'MidiTransport', 'Digest', 'MidiRenderProjection'], frameworks: ['CoreMIDI'] },
  'music-midi-clip': { sources: [...ump, 'MidiClipTransport'], defines: ['MIDI_LIBRARY'], frameworks: ['CoreMIDI'] },
  'music-arrangement': { sources: [...audio, 'Digest', 'WaveArrangement', ...clocks, ...sourceMidi], defines: ['MIDI_LIBRARY'],
    frameworks: ['AVFoundation', 'CoreAudio', 'CoreMIDI'] },
  'music-midi-input': { sources: [...midi, 'MidiInput'], frameworks: ['CoreMIDI'] },
  'music-midi-live': { sources: [...sourceMidi, 'UmpLiveInput', ...clocks, 'LiveMidiReservations', 'LiveMidiMain'],
    defines: ['MIDI_LIBRARY'], frameworks: ['CoreMIDI'] },
}

export const installedPrograms = () => Object.keys(programs).filter(name => !linux || !programs[name].macOnly)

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

// `libraries` names the folder beside a program that holds the Swift libraries
// it loads. Without it they are those of the toolchain that compiled it.
export function compileArguments(name, output, { libraries } = {}) {
  const { frameworks, defines = [], infoPlist = false } = program(name)
  return ['-parse-as-library', ...defines.flatMap(value => ['-D', value]), '-O',
    ...programSources(name), '-o', output,
    ...(libraries ? ['-no-toolchain-stdlib-rpath', '-Xlinker', '-rpath', '-Xlinker', `$ORIGIN/${libraries}`] : []),
    ...(linux ? ['-I', join(here, 'native', 'alsa')] : [...frameworks.flatMap(value => ['-framework', value]),
      ...(infoPlist ? ['-sectcreate', '__TEXT', '__info_plist', join(here, 'native', 'Info.plist')]
        .flatMap(value => ['-Xlinker', value]) : [])])]
}

export function compileProgram(name, output, { signal, libraries } = {}) {
  return new Promise((resolve, reject) => {
    if (linux && program(name).macOnly) throw new Error(`${name} has no Linux edition`)
    const [command, ...first] = linux ? ['swiftc'] : ['xcrun', 'swiftc']
    const compiler = spawn(command, [...first, ...compileArguments(name, output, { libraries })],
      { stdio: ['ignore', 'inherit', 'inherit'], signal })
    compiler.once('error', reject)
    compiler.once('close', (code, killed) => code === 0 ? resolve()
      : reject(new Error(`${name} did not compile (${killed ?? `exit ${code}`})`)))
  })
}

// Everything a program is made from, relative to the bundle: its sources, the
// files the compiler reads beside them, and this file, which holds the command.
const madeFrom = name => [fileURLToPath(import.meta.url), ...programSources(name),
  ...['Info.plist', 'alsa/alsa.h', 'alsa/module.modulemap'].map(file => join(here, 'native', file))]
  .map(path => relative(here, path))

// Exercise the executable that is about to be installed. A loader error
// can have a numeric exit status too. A hung process must not stall setup.
export function checkProgram(file, name) {
  const child = spawnSync(file, ['--runtime-info'], {
    stdio: ['ignore', 'pipe', 'pipe'], encoding: 'utf8', timeout: 10_000, killSignal: 'SIGKILL',
  })
  if (child.error) throw child.error
  if (child.status !== 0) throw new Error(`${name} ended with ${child.signal ?? child.status}: ${child.stderr.trim()}`)
  let info
  try { info = JSON.parse(child.stdout) }
  catch { throw new Error(`${name} did not return a runtime description`) }
  const expected = { kind: 'runtime-info', schemaVersion: 1, program: name, pid: child.pid }
  if (!(child.pid > 0) || !isDeepStrictEqual(info, expected)) throw new Error(`${name} returned a different runtime identity`)
}

// Most updates change no Swift source, and compiling every program takes
// minutes. `previous` is the bundle installed before this one: a program that
// it made from the same files is copied. Any other is left to the compiler, and
// so is a copy that does not start: an empty or cut file, or one for another
// processor, or another program stored under this name.
async function copyPrevious(previous, name, built) {
  for (const file of madeFrom(name)) {
    const before = await readFile(join(previous, file)).catch(() => null)
    if (!before?.equals(await readFile(join(here, file)))) return false
  }
  try { await copyFile(join(previous, name), built) } catch { return false }
  await chmod(built, 0o755)
  try { checkProgram(built, name); return true } catch { return false }
}

// A running program is never overwritten: each one is made beside its place
// and renamed into it, and a program already there is left alone.
export async function installPrograms(directory, { signal, libraries, previous } = {}) {
  for (const name of installedPrograms()) {
    const place = join(directory, name)
    if (await access(place, constants.X_OK).then(() => true, () => false)) continue
    const scratch = await mkdtemp(join(directory, `.${name}.`))
    try {
      const built = join(scratch, name)
      if (!previous || !await copyPrevious(previous, name, built)) {
        await compileProgram(name, built, { signal, libraries })
        await chmod(built, 0o755)
        // A release build supplies its own libraries after the compile step.
        if (!libraries) checkProgram(built, name)
      }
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
    if (command === 'install' && name && !rest.length) await installPrograms(name, { signal: stop.signal, previous: output })
    else if (command === 'compile' && name && output && !rest.length) await compileProgram(name, output, stop)
    else throw new Error('usage: native-programs.mjs install DIRECTORY [PREVIOUS] | compile PROGRAM OUTPUT')
  } catch (error) { console.error(error.message); process.exitCode = 1 }
}

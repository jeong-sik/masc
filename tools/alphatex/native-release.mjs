#!/usr/bin/env node
// The Linux programs of a release, so that an install needs no Swift
// toolchain. The release build packs them with the Swift libraries that they
// load; an install takes the archive of its own release, and only when that
// was built from the same sources.
import { spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { constants, realpathSync } from 'node:fs'
import { access, copyFile, mkdir, mkdtemp, readFile, rename, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { basename, dirname, join, relative } from 'node:path'
import { fileURLToPath } from 'node:url'
import { compileArguments, installPrograms, installedPrograms, programSources } from './native-programs.mjs'

const here = fileURLToPath(new URL('.', import.meta.url))
const defaultBase = 'https://github.com/jeong-sik/masc/releases/download'
const assetName = arch => `masc-alphatex-programs-linux-${arch}.tar.gz`
const sourcesFile = 'sources.sha256', libraries = 'lib'
const executable = path => access(path, constants.X_OK).then(() => true, () => false)

function run(command, args, options = {}) {
  const result = spawnSync(command, args, { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'], ...options })
  if (result.error) throw result.error
  if (result.status !== 0) throw new Error(`${command} ended with ${result.signal ?? result.status}: ${result.stderr.trim()}`)
  return result.stdout
}

// What the programs are compiled from: their commands and every source.
export async function sourcesDigest() {
  const digest = createHash('sha256'), files = new Set(['alsa.h', 'module.modulemap'].map(name => join(here, 'native', 'alsa', name)))
  for (const name of installedPrograms()) {
    digest.update(`${JSON.stringify([name, compileArguments(name, name).map(value => value.replaceAll(here, ''))])}\n`)
    for (const path of programSources(name)) files.add(path)
  }
  for (const path of files) {
    digest.update(`${relative(here, path)}\0`); digest.update(await readFile(path)); digest.update('\0')
  }
  return digest.digest('hex')
}

export async function pack(archive) {
  const folder = await mkdtemp(join(tmpdir(), 'masc-alphatex-programs-'))
  try {
    await installPrograms(folder, { libraries })
    const { paths } = JSON.parse(run('swiftc', ['-print-target-info']))
    const swift = paths.runtimeLibraryPaths, used = new Set()
    for (const name of installedPrograms()) {
      const loaded = run('ldd', [join(folder, name)], { env: { ...process.env, LD_LIBRARY_PATH: swift.join(':') } })
      for (const [, path] of loaded.matchAll(/=> (\S+) \(/g)) if (swift.includes(dirname(path))) used.add(path)
    }
    if (!used.size) throw new Error('the programs load no Swift library')
    await mkdir(join(folder, libraries))
    for (const path of used) await copyFile(path, join(folder, libraries, basename(path)))
    await copyFile(join(dirname(realpathSync(run('which', ['swiftc']).trim())), '../share/swift/LICENSE.txt'), join(folder, libraries, 'SWIFT-LICENSE.txt'))
    await copyFile(join(here, 'native', 'ICU-LICENSE.txt'), join(folder, libraries, 'ICU-LICENSE.txt'))
    await writeFile(join(folder, sourcesFile), `${await sourcesDigest()}\n`)
    run('tar', ['--sort=name', '--mtime=@0', '--owner=0', '--group=0', '--numeric-owner', '-czf', archive, '-C', folder, '.'])
  } finally { await rm(folder, { recursive: true, force: true }) }
}

const download = (url, path) => run('curl', ['-fsSL', '--retry', '3', '--connect-timeout', '20', '-o', path, url])

// Programs that are already there stay, as with a compiled install.
export async function installReleased(directory, version, { arch = process.arch, base = process.env.MASC_RELEASE_BASE_URL || defaultBase } = {}) {
  const names = installedPrograms()
  const missing = []
  for (const name of names) if (!await executable(join(directory, name))) missing.push(name)
  if (!missing.length) return
  const scratch = await mkdtemp(join(directory, '.programs.'))
  try {
    const asset = assetName(arch), folder = `${base}/v${version}`, archive = join(scratch, asset), sums = join(scratch, 'SHA256SUMS')
    download(`${folder}/SHA256SUMS`, sums)
    const expected = (await readFile(sums, 'utf8')).split('\n').map(line => line.split(/ [ *]/)).find(([, name]) => name === asset)?.[0]
    if (!expected) throw new Error(`release ${version} has no ${asset}`)
    download(`${folder}/${asset}`, archive)
    if (createHash('sha256').update(await readFile(archive)).digest('hex') !== expected) throw new Error(`${asset} differs from its checksum`)
    const unpacked = join(scratch, 'unpacked')
    await mkdir(unpacked)
    run('tar', ['-xzf', archive, '-C', unpacked])
    if ((await readFile(join(unpacked, sourcesFile), 'utf8')).trim() !== await sourcesDigest()) {
      throw new Error(`the programs of release ${version} were built from other sources than this checkout`)
    }
    // The system's loader ends a program that lacks a library or a version of
    // one. A program that starts answers a missing command with its usage.
    const started = spawnSync(join(unpacked, 'music-native'), { encoding: 'utf8' })
    if (!started.stdout?.includes('usage: masc-music-native')) {
      throw new Error(`the music programs do not start; they need glibc 2.35 and the ALSA library (libasound2): ${(started.error?.message ?? started.stderr).trim()}`)
    }
    await rm(join(directory, libraries), { recursive: true, force: true })
    await rename(join(unpacked, libraries), join(directory, libraries))
    for (const name of missing) await rename(join(unpacked, name), join(directory, name))
  } finally { await rm(scratch, { recursive: true, force: true }) }
}

if (process.argv[1] && fileURLToPath(import.meta.url) === realpathSync(process.argv[1])) {
  const [command, path, version, ...rest] = process.argv.slice(2)
  try {
    if (process.platform !== 'linux') throw new Error('a release carries music programs for Linux only')
    if (command === 'pack' && path && version === undefined) await pack(path)
    else if (command === 'install' && path && version && !rest.length) await installReleased(path, version)
    else throw new Error('usage: native-release.mjs pack ARCHIVE | install DIRECTORY VERSION')
  } catch (error) { console.error(error.message); process.exitCode = 1 }
}

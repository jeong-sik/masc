import test from 'node:test'
import assert from 'node:assert/strict'
import { appendFile, chmod, cp, mkdir, mkdtemp, readFile, readdir, rm, symlink, writeFile } from 'node:fs/promises'
import { spawnSync } from 'node:child_process'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { checkProgram, compileProgram, installedPrograms, sourceGroups, sourcePaths } from '../native-programs.mjs'
import { runtimeProgram } from './helpers/native-program.mjs'

const script = fileURLToPath(new URL('../native-programs.mjs', import.meta.url))

// A stand-in compiler: it writes the output it is asked for, then fails for
// the program named in REFUSE, as a compiler can after a partial write.
async function installation(t) {
  const root = await mkdtemp(join(tmpdir(), 'masc-native-programs-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const bin = join(root, 'bin'), runtime = join(root, 'runtime')
  await mkdir(bin); await mkdir(runtime)
  const compiler = join(bin, process.platform === 'linux' ? 'swiftc' : 'xcrun')
  const log = join(root, 'compiled')
  await writeFile(log, '')
  await writeFile(compiler, `#!/bin/sh
while [ "$#" -gt 0 ]; do [ "$1" = -o ] && output=$2; shift; done
printf '%s\\n' "\${output##*/}" >> "$COMPILED"
cat > "$output" <<'PROGRAM'
#!/bin/sh
${runtimeProgram}
PROGRAM
case $output in */"\${REFUSE:-none}") exit 1 ;; esac
`)
  await chmod(compiler, 0o755)
  const install = (refuse, command = script, ...previous) => spawnSync(process.execPath, [command, 'install', runtime, ...previous],
    { encoding: 'utf8', env: { ...process.env, PATH: `${bin}:${process.env.PATH}`, REFUSE: refuse ?? '', COMPILED: log } })
  const compiled = async () => (await readFile(log, 'utf8')).trim().split('\n').filter(Boolean)
  return { root, runtime, install, compiled }
}

test('an install adds the missing programs and leaves a program already there alone', async t => {
  const { runtime, install } = await installation(t)
  await writeFile(join(runtime, 'music-midi'), 'running'); await chmod(join(runtime, 'music-midi'), 0o755)
  const result = install()
  assert.equal(result.status, 0, result.stderr)
  assert.deepEqual((await readdir(runtime)).sort(), installedPrograms().sort())
  assert.equal(await readFile(join(runtime, 'music-midi'), 'utf8'), 'running')
  checkProgram(join(runtime, 'music-native'), 'music-native')
})

test('a program that does not compile fails the install, leaves nothing partial and is built by the next one', async t => {
  const { runtime, install } = await installation(t)
  const refused = install('music-arrangement')
  assert.equal(refused.status, 1)
  const left = await readdir(runtime)
  assert.ok(!left.some(name => name.includes('music-arrangement')), left.join(' '))
  assert.equal(install().status, 0)
  assert.deepEqual((await readdir(runtime)).sort(), installedPrograms().sort())
})

test('an install started through a linked folder adds the programs', async t => {
  const { root, runtime, install } = await installation(t)
  await symlink(dirname(script), join(root, 'linked'))
  const result = install(undefined, join(root, 'linked', 'native-programs.mjs'))
  assert.equal(result.status, 0, result.stderr)
  assert.deepEqual((await readdir(runtime)).sort(), installedPrograms().sort())
})

const kept = '#!/bin/sh\n' + runtimeProgram + '\n'

test('an update compiles only the programs whose sources changed or that no longer start', async t => {
  const { root, runtime, install, compiled } = await installation(t)
  const previous = join(root, 'previous')
  await mkdir(previous)
  await cp(script, join(previous, 'native-programs.mjs'))
  await cp(join(dirname(script), 'native'), join(previous, 'native'), { recursive: true })
  for (const name of installedPrograms()) await writeFile(join(previous, name), kept, { mode: 0o755 })
  await appendFile(join(previous, 'native/MidiInput.swift'), '\n')
  await rm(join(previous, 'music-cubase'), { force: true })
  await writeFile(join(previous, 'music-midi-clip'), '#!/bin/sh\nexit 127\n')
  await writeFile(join(previous, 'music-pcm-output'), '#!/bin/sh\necho "usage: masc-music-native"\nexit 0\n')
  await writeFile(join(previous, 'music-transport'), '')
  await writeFile(join(previous, 'music-midi'), 'not a program')
  const result = install(undefined, script, previous)
  assert.equal(result.status, 0, result.stderr)
  const rebuild = ['music-midi-input', 'music-cubase', 'music-transport', 'music-midi', 'music-midi-clip', 'music-pcm-output']
  assert.deepEqual(await compiled(), installedPrograms().filter(name => rebuild.includes(name)))
  for (const name of installedPrograms()) checkProgram(join(runtime, name), name)
})

test('an update whose compile commands changed compiles every program', async t => {
  const { root, runtime, install, compiled } = await installation(t)
  const previous = join(root, 'previous')
  await mkdir(previous)
  await cp(join(dirname(script), 'native'), join(previous, 'native'), { recursive: true })
  await writeFile(join(previous, 'native-programs.mjs'), '// other commands\n')
  for (const name of installedPrograms()) await writeFile(join(previous, name), kept, { mode: 0o755 })
  const result = install(undefined, script, previous)
  assert.equal(result.status, 0, result.stderr)
  assert.deepEqual(await compiled(), installedPrograms())
})

test('the macOS project helper reports its running process without opening an application', {
  skip: process.platform !== 'darwin',
}, async t => {
  const root = await mkdtemp(join(tmpdir(), 'masc-project-info-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const name = 'music-cubase', path = join(root, name)
  await compileProgram(name, path)
  checkProgram(path, name)
  assert.throws(() => checkProgram(path, 'music-transport'), /identity/)
  assert.equal(spawnSync(path, ['discover'], { stdio: 'ignore' }).status, 1)
})

test('a harness cannot replace a source its program does not hold', () => {
  assert.throws(() => sourcePaths(sourceGroups.ump, { without: ['UmpRegions'] }), /UmpRegions/)
})

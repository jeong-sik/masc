// One manual comparison in the hosted Linux job. Leave the system and
// the user's audio server untouched. Only the test browser uses this socket.
import { execFileSync } from 'node:child_process'
import { mkdtemp, readdir } from 'node:fs/promises'
import { join } from 'node:path'

export async function openTestOutput() {
  if (process.env.RUNNER_ENVIRONMENT !== 'github-hosted' || process.platform !== 'linux') {
    throw new Error('This experiment only runs on a hosted Linux runner')
  }
  const cwd = await mkdtemp(join(process.env.RUNNER_TEMP, 'audio-'))
  const run = (cmd, args, env = process.env) =>
    execFileSync(cmd, args, { cwd, env, encoding: 'utf8', stdio: ['ignore', 'pipe', 'inherit'] })
  const plan = run('apt-get', ['--simulate', '--no-install-recommends', 'install', 'pulseaudio', 'pulseaudio-utils'])
  const missing = [...plan.matchAll(/^Inst ([^ ]+)/gm)].map(match => match[1])
  console.log('Missing Linux sound packages', missing)
  // Unpack the Ubuntu archive and dependencies privately. Do not install
  // packages, invoke package hooks, start a system service or open a mic.
  run('apt-get', ['download', ...new Set(['pulseaudio', 'pulseaudio-utils', ...missing])])
  for (const file of await readdir(cwd)) {
    if (file.endsWith('.deb')) run('dpkg-deb', ['-x', file, cwd])
  }
  const lib = join(cwd, 'usr/lib/x86_64-linux-gnu')
  const modules = run('find', [cwd, '-name', 'module-null-sink.so', '-printf', '%h']).trim()
  if (!modules.startsWith(cwd + '/')) throw new Error('No null output module')
  const socket = join(cwd, 'native')
  const server = 'unix:' + socket
  const env = {
    ...process.env, PULSE_RUNTIME_PATH: cwd, PULSE_STATE_PATH: cwd,
    LD_LIBRARY_PATH: [lib, join(lib, 'pulseaudio'), modules].join(':'),
  }
  const ctl = (...args) => run(join(cwd, 'usr/bin/pactl'), ['-s', server, ...args], env)
  run(join(cwd, 'usr/bin/pulseaudio'), [
    '-n', '--daemonize=yes', '--log-target=stderr', '--exit-idle-time=-1',
    '--dl-search-path=' + modules,
    '-L', 'module-null-sink sink_name=studio rate=44100 channels=2',
    '-L', 'module-native-protocol-unix socket=' + socket,
  ], env)
  const close = () => ctl('exit')
  try {
    console.log('Test output', ctl('list', 'short', 'sinks'))
    const libraryPath = [lib, join(lib, 'pulseaudio'), process.env.LD_LIBRARY_PATH].filter(Boolean).join(':')
    return {
      server, close, libraryPath,
      streams: () => ctl('list', 'short', 'sink-inputs'),
    }
  } catch (error) {
    close()
    throw error
  }
}

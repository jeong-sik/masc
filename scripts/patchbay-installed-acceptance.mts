#!/usr/bin/env node
// A12 runs the production installer and browser against two disposable homes.
// Only evidence/ may be uploaded. Keep credentials and all child logs private.
import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { createHash } from 'node:crypto'
import { once } from 'node:events'
import {
  closeSync, constants as flags, fstatSync, mkdirSync, openSync, readFileSync, readdirSync, renameSync,
  symlinkSync, unlinkSync, writeFileSync,
} from 'node:fs'
import { createRequire } from 'node:module'
import { createServer } from 'node:net'
import { constants } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { setImmediate, setTimeout as delay } from 'node:timers/promises'
import { pathToFileURL } from 'node:url'
import { parseArgs } from 'node:util'
import type { Controls, Installation, Manifest, Phase } from './patchbay-installed-report.mts'

const repo = resolve(import.meta.dirname, '..')
const driver = 'scripts/patchbay-installed-acceptance.mts'
const viewer = 'scripts/patchbay-installed-report.mts'
const browser = 'dashboard/e2e/patchbay-installed.mjs'
const installer = 'scripts/lib/install-dashboard-beside-binary.sh'
const runtime = 'test/fixtures/item-http/runtime.toml'
const examples = 'test/fixtures/patchbay-installed.toml'
const { values } = parseArgs({ options: {
  binary: { type: 'string' }, dashboard: { type: 'string' }, 'source-sha': { type: 'string' },
  'browser-cache': { type: 'string' }, output: { type: 'string' },
} })
function required(key: keyof typeof values) {
  const value = values[key]
  assert(value && value.trim(), `--${key} required`)
  return value
}
const binary = resolve(required('binary')), dashboard = resolve(required('dashboard'))
const sha = required('source-sha'), cache = resolve(required('browser-cache'))
const output = resolve(required('output')), scratch = join(output, 'private')
const progress = join(output, 'progress'), staged = join(scratch, 'publication')
const inputs = join(scratch, 'inputs')
const helperName = 'deployment_preflight_helper.exe'
const helper = join(inputs, helperName)
assert.match(sha, /^[a-f0-9]{40}$/)
mkdirSync(dirname(output), { recursive: true })
mkdirSync(output)
mkdirSync(scratch, { mode: 0o700 })
mkdirSync(progress)
mkdirSync(staged)

const digest = (data: Buffer) => createHash('sha256').update(data).digest('hex')
const identity = (dir: string) => JSON.parse(readFileSync(join(dir, '.build-identity.json'), 'utf8'))
const manifest: Manifest = {
  source_sha: sha, binary_sha256: '', preflight_sha256: '', dashboard_identity: null,
  inputs: {}, runs: [], passed: false, stage: 'prepare',
}
// If the probe is killed, the workflow can still publish the last incomplete
// receipt. This directory never contains a success or a partially written file.
function checkpoint() {
  assert.equal(manifest.passed, false)
  const pending = join(scratch, 'acceptance.json')
  writeFileSync(pending, JSON.stringify(manifest, null, 2) + '\n')
  renameSync(pending, join(progress, 'acceptance.json'))
}

function entering(stage: Manifest['stage']) {
  manifest.stage = stage
  checkpoint()
}

function executableBytes(path: string) {
  const fd = openSync(path, flags.O_RDONLY | flags.O_NOFOLLOW | flags.O_NONBLOCK)
  try {
    const stat = fstatSync(fd)
    assert(stat.isFile() && (stat.mode & 0o111) !== 0)
    return readFileSync(fd)
  } finally {
    closeSync(fd)
  }
}

function cleanExecutable(path: string) {
  const bytes = executableBytes(path)
  const id = '(?:[0-9a-f]{40}|[0-9a-f]{64})'
  const marker = new RegExp(`MASC_SOURCE_IDENTITY=(${id}/(?:clean|modified:${id}));`, 'g')
  const sources = new Set(Array.from(bytes.toString('latin1').matchAll(marker), match => match[1]))
  assert.deepEqual(sources, new Set([sha + '/clean']))
  return bytes
}

function checkSource() {
  const build = identity(dashboard)
  assert.equal(build.schema, 'masc.dashboard-build.v1')
  assert.equal(build.source_commit, sha)
  if ('source_identity' in build) assert.equal(build.source_identity, sha + '/clean')
  manifest.binary_sha256 = digest(cleanExecutable(binary))
  manifest.dashboard_identity = build
}

const cancelling = new AbortController()
const { signal } = cancelling
const interrupt = () => cancelling.abort(constants.signals.SIGINT)
const terminate = () => cancelling.abort(constants.signals.SIGTERM)
process.on('SIGINT', interrupt)
process.on('SIGTERM', terminate)

type Environment = { cwd: string; env: NodeJS.ProcessEnv }
type Options = { log?: string; input?: string; timeout?: number }
class ChildFailure extends Error {}
class ChildTimeout extends Error {}

// Each child leads a fresh POSIX process group. Abort signals reach both the
// server and the in-flight client. Reap descendants even if the leader left.
function start(run: Environment, command: string, args: string[], options: Options = {}) {
  signal.throwIfAborted()
  const fd = options.log ? openSync(join(run.cwd, options.log), 'w', 0o600) : undefined
  const child = (() => {
    try {
      return spawn(command, args, { ...run, detached: true,
        stdio: [options.input === undefined ? 'ignore' : 'pipe', fd ?? 'pipe', fd ?? 'ignore'] })
    } finally {
      if (fd !== undefined) closeSync(fd)
    }
  })()
  const chunks: Buffer[] = []
  let failure: Error | undefined, force: NodeJS.Timeout | undefined
  const failed = (error: Error) => { failure ??= error }
  child.on('error', failed)
  child.stdout?.on('data', chunk => chunks.push(chunk))
  child.stdout?.on('error', failed)
  child.stdin?.on('error', failed)

  function send(name: NodeJS.Signals) {
    if (!child.pid) return
    try { process.kill(-child.pid, name) }
    catch (error) {
      if ((error as NodeJS.ErrnoException).code !== 'ESRCH') failed(error as Error)
    }
  }
  function stop() {
    if (force || child.exitCode !== null || child.signalCode !== null) return
    send('SIGTERM')
    force = setTimeout(() => send('SIGKILL'), 30_000)
  }
  signal.addEventListener('abort', stop, { once: true })
  const timeout = options.timeout === undefined ? undefined : setTimeout(() => {
    failed(new ChildTimeout(command))
    stop()
  }, options.timeout)
  child.once('exit', () => send('SIGKILL'))
  const closed = new Promise<number | null>(resolve => {
    child.once('close', (code, killedBy) => {
      clearTimeout(timeout)
      clearTimeout(force)
      signal.removeEventListener('abort', stop)
      resolve(killedBy ? -constants.signals[killedBy] : code)
    })
  })
  if (options.input !== undefined) child.stdin!.end(options.input)
  return {
    child, stop, closed,
    async result() {
      const code = await closed
      signal.throwIfAborted()
      if (failure) throw failure
      return { code, stdout: Buffer.concat(chunks) }
    },
  }
}

async function execute(run: Environment, command: string, args: string[], options?: Options) {
  const { code, stdout } = await start(run, command, args, options).result()
  if (code !== 0) throw new ChildFailure(`${command} exited with ${code}`)
  return stdout
}

// Both installations consume the committed bytes we checked, including the
// viewer loaded at the end. A later edit in the checkout cannot change them.
async function prepareInputs() {
  const run = { cwd: scratch, env: { HOME: scratch, PATH: process.env.PATH } }
  for (const path of [driver, viewer, browser, installer, runtime, examples]) {
    const committed = await execute(run, 'git', ['-C', repo, 'show', `${sha}:${path}`])
    assert(committed.equals(readFileSync(join(repo, path))), `edited input: ${path}`)
    const snapshot = join(inputs, path)
    mkdirSync(dirname(snapshot), { recursive: true })
    writeFileSync(snapshot, committed, { flag: 'wx', mode: 0o400 })
    manifest.inputs[path] = digest(committed)
  }
  symlinkSync(join(repo, 'dashboard/node_modules'), join(inputs, 'dashboard/node_modules'), 'dir')
  const executable = cleanExecutable(join(dirname(binary), helperName))
  writeFileSync(helper, executable, { flag: 'wx', mode: 0o500 })
  manifest.preflight_sha256 = digest(executable)
}

const install = `
set -euo pipefail
source "$1/${installer}"
preflight_helper="$5"
workspace() { :; }
lock_local_install_prefix "$3"
install_server_and_dashboard "$2" "$3" "$4" workspace
`

// Use the same TOML implementation as the installed dashboard journey.
function fixtures() {
  const { parse, stringify } = createRequire(join(inputs, browser))('smol-toml')
  const { patch, cable, accepted, refused, runtime: settings } = parse(readFileSync(join(inputs, examples), 'utf8')) as {
    runtime: { transport: { host: string; https_port: number }; reactive: { enabled: boolean } }
    patch: { enabled: boolean; operator_authority: boolean }
    cable: { id: string; to: string; from?: string }
    accepted: Controls; refused: Record<string, string>
  }
  assert.equal(settings.transport.host, '127.0.0.1')
  assert.equal(settings.transport.https_port, 0)
  assert.equal(settings.reactive.enabled, false)
  assert.equal(patch.enabled, false)
  assert.equal(patch.operator_authority, false)
  assert(!('from' in cable))
  assert(cable.id && cable.to && Object.keys(accepted).length && Object.keys(refused).length)
  const controls = Object.fromEntries(Object.entries(accepted).map(([id, example]) => {
    assert.equal(typeof example.label, 'string')
    assert(!Object.hasOwn(refused, id))
    return [id, example.from]
  }))
  const patches = Object.entries({ ...controls, ...refused }).map(([id, from]) => {
    assert.match(id, /^[a-z0-9][a-z0-9_-]*$/)
    assert.equal(typeof from, 'string')
    return { id, content: stringify({ patch, cables: [{ ...cable, from }] }) as string }
  })
  return { accepted, patches, host: settings.transport.host, runtime: stringify(settings) as string,
    request: { controls, invalidSources: refused, cable: { id: cable.id, to: cable.to } } }
}

async function loopbackPort(host: string) {
  const socket = createServer()
  socket.listen(0, host)
  await once(socket, 'listening')
  const address = socket.address()
  await new Promise<void>((resolve, reject) => socket.close(error => error ? reject(error) : resolve()))
  assert(address && typeof address === 'object')
  return address.port
}

// Only the kernel-confirmed owner of this workspace and port may receive
// the browser. Transient absence of an owner never authorizes a request.
async function ready(run: Environment, installed: string, workspace: string, port: number,
                     server: ReturnType<typeof start>) {
  const origin = `http://${run.env.MASC_HOST}:${port}`
  const deadline = performance.now() + 120_000
  while (performance.now() < deadline) {
    signal.throwIfAborted()
    assert(server.child.pid && server.child.exitCode === null && server.child.signalCode === null)
    const { code, stdout } = await start(run, installed,
      ['setup-server', '--base-path', workspace, '--port', String(port)], { timeout: 30_000 }).result()
    const owner = JSON.parse(stdout.toString())
    if (code === 0 && owner.schema === 'masc.setup_server.v1') {
      switch (owner.status) {
        case 'free': break
        case 'owner_unannounced': assert.equal(owner.server_pid, server.child.pid); break
        case 'same_workspace': {
          assert.equal(owner.server_pid, server.child.pid)
          const response = await fetch(origin + '/health/ready', {
            redirect: 'error', signal: AbortSignal.any([signal, AbortSignal.timeout(2000)]),
          }).catch(() => undefined)
          await response?.body?.cancel()
          if (response?.status === 200) return origin
          break
        }
        default: throw new Error('listener belongs to another process')
      }
    } else if (code !== 1 || owner.schema !== 'masc.setup_server_unread.v1') {
      throw new Error('unknown server ownership result')
    }
    await delay(200, undefined, { signal })
  }
  throw new ChildTimeout('owned server readiness')
}

let controls: Controls = {}
async function probe(number: number, fixture: ReturnType<typeof fixtures>) {
  manifest.active_run = number
  entering('prepare')
  const cwd = join(scratch, `run-${number}`)
  const home = join(cwd, 'home'), workspace = join(cwd, 'workspace'), prefix = join(cwd, 'prefix')
  const isolated = {
    HOME: home, XDG_CONFIG_HOME: join(home, 'config'), XDG_CACHE_HOME: join(home, 'cache'),
    XDG_DATA_HOME: join(home, 'data'), XDG_STATE_HOME: join(home, 'state'), TMPDIR: join(cwd, 'tmp'),
  }
  mkdirSync(cwd, { mode: 0o700 })
  mkdirSync(workspace)
  for (const dir of Object.values(isolated)) mkdirSync(dir, { mode: 0o700 })
  const env: NodeJS.ProcessEnv = {
    ...isolated, MASC_HOST: fixture.host, MASC_OTEL_ENABLED: '0', PLAYWRIGHT_BROWSERS_PATH: cache,
  }
  for (const key of ['PATH', 'LANG', 'LC_ALL', 'LD_LIBRARY_PATH']) {
    if (process.env[key] !== undefined) env[key] = process.env[key]
  }
  const run = { cwd, env }
  const actual = await execute(run, binary, ['build-commit'])
  assert.equal(actual.toString().trim(), sha)
  const helperDigest = digest(executableBytes(helper))
  assert.equal(helperDigest, manifest.preflight_sha256)
  assert.equal((await execute(run, helper, ['build-commit'])).toString().trim(), sha)
  entering('install')
  await execute(run, 'bash', ['-c', install, 'patchbay-install', inputs, dashboard, prefix, binary, helper],
    { log: 'install.log' })
  assert.equal(digest(executableBytes(helper)), helperDigest)
  const installed = join(prefix, 'masc')
  const installedDigest = digest(executableBytes(installed))
  assert.equal(installedDigest, manifest.binary_sha256)
  assert.deepEqual(identity(join(prefix, 'assets/dashboard')), manifest.dashboard_identity)
  entering('init')
  await execute(run, installed, ['init', '--config-only', '--base-path', workspace], { log: 'init.log' })
  const config = join(workspace, '.masc/config')
  writeFileSync(join(config, 'runtime.toml'), readFileSync(join(inputs, runtime), 'utf8') + '\n' + fixture.runtime)
  const keepers = join(config, 'keepers')
  mkdirSync(keepers, { recursive: true })
  for (const name of readdirSync(keepers)) if (name.endsWith('.toml')) unlinkSync(join(keepers, name))
  env.MASC_CONFIG_BOOTSTRAP = 'skip'
  const resultDir = join(staged, `run-${number}`)
  mkdirSync(resultDir)
  const record: Installation = {
    run: number, private_home: home, private_prefix: prefix, isolated_environment: isolated,
    binary_sha256: installedDigest, preflight_sha256: helperDigest, server_exits: [], passed: false,
  }
  manifest.runs.push(record)
  checkpoint()

  async function journey(phase: Phase) {
    entering(`${phase}-startup`)
    const port = await loopbackPort(fixture.host)
    const server = start(run, installed, ['--port', String(port), '--base-path', workspace],
      { log: phase + '-server.log' })
    try {
      const origin = await ready(run, installed, workspace, port, server)
      assert(server.child.exitCode === null && server.child.signalCode === null)
      entering(`${phase}-browser`)
      const request = { origin, workspace, run: number, output: resultDir, phase, sourceSha: sha, ...fixture.request }
      await execute(run, process.execPath, [join(inputs, browser)],
        { log: phase + '-browser.log', input: JSON.stringify(request) })
      assert(server.child.exitCode === null && server.child.signalCode === null)
      entering(`${phase}-shutdown`)
    } finally {
      server.stop()
      const code = await server.closed
      record.server_exits.push({ phase, code, stopped: code !== null })
      checkpoint()
    }
    const { code } = await server.result()
    assert.equal(code, 0, 'owned server failed to stop cleanly')
  }

  await journey('preset')
  // Install disabled examples only after the first server has fully exited.
  entering('refusals-fixtures')
  const patchDir = join(config, 'patches')
  mkdirSync(patchDir, { recursive: true })
  for (const { id, content } of fixture.patches)
    writeFileSync(join(patchDir, id + '.toml'), content, { flag: 'wx' })
  await journey('refusals')
  record.passed = true
  checkpoint()
}

function privateError(file: string, error: unknown) {
  writeFileSync(join(scratch, file), error instanceof Error ? error.stack ?? error.message : String(error))
}

function cancelled() {
  if (signal.aborted) {
    manifest.passed = false
    manifest.cancelled_signal = signal.reason
    process.exitCode = 128 + signal.reason
  }
}

async function publish() {
  const pending = join(scratch, 'index.html')
  try {
    if (Object.hasOwn(manifest.inputs, viewer)) {
      // The viewer is executable. Load it only after verifying its committed bytes.
      const { report }: typeof import('./patchbay-installed-report.mts') =
        await import(pathToFileURL(join(inputs, viewer)).href)
      const result = report(staged, manifest, controls)
      if (manifest.passed && !result.complete) {
        manifest.passed = false
        manifest.stage = 'report'
        manifest.failure_kind = 'incomplete_evidence'
        process.exitCode = 1
      }
      writeFileSync(pending, result.html)
      // Let any cancellation queued during synchronous image reads settle before
      // exposing one final result. No child or async operation remains at rename.
      await setImmediate()
      if (signal.aborted && result.complete)
        writeFileSync(pending, report(staged, { ...manifest, passed: false }, controls).html)
      renameSync(pending, join(staged, 'index.html'))
    }
  } catch (error) {
    if (manifest.passed) {
      manifest.passed = false
      manifest.stage = 'report'
      manifest.failure_kind = 'report_failed'
    }
    process.exitCode = 1
    privateError('report-error.log', error)
  } finally {
    cancelled()
    if (manifest.passed) manifest.stage = 'complete'
    // Publish the page, receipt, readbacks and images in one filesystem operation.
    writeFileSync(join(staged, 'acceptance.json'), JSON.stringify(manifest, null, 2) + '\n')
    renameSync(staged, join(output, 'evidence'))
    console.log(JSON.stringify({ kind: 'a12-installed-acceptance', ...manifest }))
  }
}

try {
  checkpoint()
  checkSource()
  await prepareInputs()
  const fixture = fixtures()
  controls = fixture.accepted
  for (const n of [1, 2]) await probe(n, fixture)
  delete manifest.active_run
  entering('report')
  manifest.passed = true
} catch (error) {
  process.exitCode = 1
  if (!signal.aborted) {
    manifest.failure_kind = error instanceof ChildFailure ? 'child_failed'
      : error instanceof ChildTimeout ? 'child_timeout' : 'probe_failed'
    privateError('probe-error.log', error)
  }
} finally {
  await publish()
}

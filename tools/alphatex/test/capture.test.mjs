import test from 'node:test'
import assert from 'node:assert/strict'
import { mkdtemp, writeFile, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { devices, monitorInput, monitorTiming, record } from '../capture.mjs'
import { capturedMidiFixture } from './helpers/captured-midi-fixture.mjs'

test('discovery cancellation rejects AbortError and spawn failure rejects its actual cause', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'masc-discovery-cancel-'))
  const executable = join(directory, 'discovery')
  try {
    await writeFile(executable, `#!/usr/bin/env node
process.stdout.write(JSON.stringify({kind: 'devices', audio: [], midi: []}))
`, { mode: 0o700 })
    const controller = new AbortController()
    const discovery = devices({ executable, signal: controller.signal })
    // Register rejection handling before cancellation to avoid unhandled rejections.
    const rejected = assert.rejects(discovery, { name: 'AbortError' })
    controller.abort()
    await rejected
    await assert.rejects(devices({ executable, signal: controller.signal }), { name: 'AbortError' })
    await assert.rejects(devices({ executable: join(directory, 'missing') }), { code: 'ENOENT' })
    assert.deepEqual(await devices({ executable }), { kind: 'devices', audio: [], midi: [] })
  } finally { await rm(directory, { recursive: true, force: true }) }
})

const buffers = { kind: 'alsa', inputPeriodFrames: 240, outputBufferFrames: 882, outputSampleRate: 44100 }
const active = { state: 'active', input: { id: 'interface' }, output: { id: 'phones' }, sampleRate: 48000, channels: 1, buffers }
const start = { kind: 'monitoring', monitoring: active }
const stop = { kind: 'stopped', session: { state: 'monitored' } }

async function nativeEvents(root, events) {
  const executable = join(root, 'events')
  await writeFile(executable, `#!/usr/bin/env node
for (const event of ${JSON.stringify(events)}) console.log(JSON.stringify(event))
`, { mode: 0o700 })
  return executable
}

test('ALSA acknowledges negotiated stream sizes at different rates and never sums them as latency', async t => {
  const root = await mkdtemp(join(tmpdir(), 'masc-monitor-alsa-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const received = []
  const handle = monitorInput({ input: 'interface', monitorOutput: 'phones', onEvent: event => received.push(event),
    executable: await nativeEvents(root, [start, stop]) })
  assert.equal((await handle.completion).state, 'monitored')
  assert.deepEqual(monitorTiming(received[0].monitoring), { inputPeriodMs: 5, outputBufferMs: 20 })
  const old = { kind: 'device-reported', inputSeconds: .005, outputSeconds: .02 }
  for (const info of [
    { ...active, buffers: { ...buffers, outputSampleRate: 0 } },
    { ...active, buffers: { ...buffers, inputPeriodFrames: 1.5 } },
    { ...active, buffers: undefined, latency: old },
    { ...active, latency: { ...old, source: 'coreaudio' } },
  ]) assert.throws(() => monitorTiming(info), /monitoring timing/)
})

test('a successful exit cannot replace a single valid monitor acknowledgement before stop', async t => {
  const root = await mkdtemp(join(tmpdir(), 'masc-monitor-protocol-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const bad = { kind: 'monitoring', monitoring: { ...active, buffers: { ...buffers, outputBufferFrames: 0 } } }
  for (const events of [[stop], [stop, start], [start, start, stop], [bad, stop], [start, stop, stop]]) {
    const handle = monitorInput({ input: 'interface', monitorOutput: 'phones', executable: await nativeEvents(root, events) })
    await assert.rejects(handle.completion, /monitoring|after the session stopped/)
  }
})

test('a monitored take must keep its acknowledged streams through stop and the saved manifest', async () => {
  await capturedMidiFixture(async ({ root, input: directory, files }) => {
    const session = { ...JSON.parse(files['session.json']), monitoring: active }
    const changed = { ...session, monitoring: { ...active, output: { id: 'other' } } }
    const run = async (events, saved) => {
      await writeFile(join(directory, 'session.json'), JSON.stringify(saved))
      return record({ directory, input: 'interface', monitorOutput: 'phones', executable: await nativeEvents(root, events) }).completion
    }
    const end = { kind: 'stopped', session }
    assert.deepEqual((await run([start, end], session)).manifest.monitoring, active)
    await assert.rejects(run([end], session), /Missing selected input monitoring/)
    await assert.rejects(run([start, { ...end, session: changed }], session), /disagrees/)
    await assert.rejects(run([start, end], changed), /disagrees/)
  })
})


test('actual input monitor wrapper pins both UIDs, waits for native close and refuses mismatched acknowledgements', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'masc-monitor-protocol-')), executable = join(directory, 'monitor')
  try {
    await writeFile(executable, `#!/usr/bin/env node
const args=process.argv.slice(2), emit=value=>process.stdout.write(JSON.stringify(value)+'\\n')
const input=args[args.indexOf('--input')+1], output=args[args.indexOf('--monitor-output')+1]
if(args[0]!=='monitor'||args.includes('--directory')||args.includes('--midi'))process.exit(2)
emit({kind:'monitoring',monitoring:{state:'active',input:{id:input},output:{id:output==='wrong'?'different':output},sampleRate:48000,channels:2,latency:{kind:'device-reported',source:'coreaudio',inputSeconds:.001,outputSeconds:.002}}})
process.stdin.resume();process.stdin.on('end',()=>{emit({kind:'stopped',session:{state:'monitored'}});process.stdout.end();})
`, { mode: 0o700 })
    let acknowledge
    const started = new Promise(resolve => { acknowledge = resolve })
    const handle = monitorInput({ input: 'selected input', monitorOutput: 'selected output', executable, onEvent: event => { if (event.kind === 'monitoring') acknowledge(event) } })
    let closed = false; handle.completion.then(() => { closed = true })
    const info = await started
    assert.equal(info.monitoring.output.id, 'selected output'); assert.equal(closed, false)
    assert.deepEqual(monitorTiming(info.monitoring), { presentationMs: 3 })
    handle.stop(); handle.stop(); await handle.completion; assert.equal(closed, true)
    const wrong = monitorInput({ input: 'selected input', monitorOutput: 'wrong', executable })
    await assert.rejects(wrong.completion, /Invalid selected input monitoring acknowledgement/)
    await assert.rejects(monitorInput({ input: 'x', monitorOutput: 'y', executable: join(directory, 'absent') }).completion, { code: 'ENOENT' })
  } finally { await rm(directory, { recursive: true, force: true }) }
})

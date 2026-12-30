// Probe only: repeat the start of the studio journey and name the Playwright
// call that never gets an answer.
import { spawn, execFileSync } from 'node:child_process'
import { createInterface } from 'node:readline'
const command = process.argv.slice(2)
const hung = { asked: 0, skipped: 0 }, ran = { asked: 0, skipped: 0 }, began = Date.now()
for (let round = 1; round <= 40 && Date.now() - began < 21 * 60000; round++) {
  const variant = round % 2 ? 'asked' : 'skipped'
  ran[variant]++
  const child = spawn('xvfb-run', ['--auto-servernum', ...command], { detached: true, stdio: ['ignore', 'pipe', 'pipe'],
    env: { ...process.env, PROBE_LATENCY: variant, LIBGL_ALWAYS_SOFTWARE: '1', DEBUG: 'pw:api,pw:channel' } })
  const open = new Map(), tail = []
  let batch = 0, passed = false, last = Date.now()
  const read = line => {
    last = Date.now()
    tail.push(new Date().toISOString().slice(11, 23) + ' ' + line.slice(0, 260)); if (tail.length > 6) tail.shift()
    if (line.startsWith('HANG ')) console.log(line)
    if (line.includes('Music batch reopens')) batch = Date.now()
    if (line.includes('Music backing waveform')) passed = true
    const at = line.indexOf('{"id":')
    if (at < 0) return
    const id = line.slice(at).match(/^\{"id":"?([^",}]+)/)?.[1]
    if (/SEND ?[>►]/.test(line)) open.set(id, line.slice(at, at + 400))
    else if (/[<◀] ?RECV/.test(line)) open.delete(id)
  }
  for (const stream of [child.stdout, child.stderr]) createInterface({ input: stream }).on('line', read)
  let ended = false
  child.on('exit', () => { ended = true })
  const start = Date.now()
  while (!passed && !ended && Date.now() - start < 240000 && !(batch && Date.now() - batch > 150000)) await new Promise(r => setTimeout(r, 500))
  console.log('ROUND', round, variant, passed ? 'passed' : ended ? 'ended' : 'HUNG', 'after', Math.round((Date.now() - start) / 1000) + 's', 'batch', batch ? Math.round((Date.now() - batch) / 1000) + 's ago' : 'never', 'quiet', Math.round((Date.now() - last) / 1000) + 's')
  if (!passed) {
    hung[variant]++
    console.log('UNANSWERED', open.size)
    for (const line of tail) console.log('  TAIL', line)
    console.log(execFileSync('ps', ['-eo', 'pid,stat,pcpu,etimes,args', '--sort=-pcpu']).toString().split('\n').slice(0, 14).map(x => '  PS ' + x.slice(0, 170)).join('\n'))
  }
  try { process.kill(-child.pid, 'SIGKILL') } catch {}
  for (const name of ['ms-playwright', '^Xvfb']) try { execFileSync('pkill', ['-9', '-f', name]) } catch {}
  await new Promise(r => setTimeout(r, 1500))
}
console.log('RESULT', JSON.stringify({ ran, hung }))

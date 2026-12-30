// Probe only: is the page alive while its frames stand still?
import { execSync } from 'node:child_process'
const within = (work, ms = 6000) => Promise.race([work.catch(e => 'error ' + e.message.slice(0, 200)),
  new Promise(r => setTimeout(r, ms, 'NO ANSWER in ' + ms + 'ms'))])
const sh = command => { try { return execSync(command, { timeout: 60000, stdio: ['ignore', 'pipe', 'pipe'] }).toString() } catch (e) { return 'failed ' + e.message.slice(0, 200) } }
const say = (name, value) => { for (const line of (typeof value === 'string' ? value : JSON.stringify(value)).split('\n')) console.log('HANG', name, line.slice(0, 400)) }
const audioThreads = text => text.split(/\n(?=Thread )/).filter(x => /"(Audio|Cubeb|Graph|threaded-ml|Web Content|firefox)|pa_|cubeb/i.test(x)).join('\n')
const state = page => page.evaluate(async () => {
  const audio = () => (window.__audio ?? []).map(x => [x.state, x.currentTime, x.sampleRate])
  const before = audio(); let frames = 0, on = true
  const tick = () => { frames++; if (on) requestAnimationFrame(tick) }
  requestAnimationFrame(tick)
  await new Promise(r => setTimeout(r, 1500)); on = false
  const line = document.querySelector('[data-backing="cursor"]')
  return { frames, visibility: document.visibilityState, focus: document.hasFocus(), before, after: audio(),
    play: document.querySelector('[data-el=play]')?.getAttribute('data-mode'), cursor: line && [line.getAttribute('visibility'), line.getAttribute('x1')] }
})
export async function hangReport(page) {
  say('studio', await within(page.evaluate(() => 'alive')))
  say('studio', await within(state(page)))
  for (const context of page.context().browser().contexts()) for (const other of context.pages())
    if (other !== page) say('other', await within(state(other)))
  say('pulse', sh('pactl info; pactl list short sinks; pactl list short sink-inputs; pactl list short clients'))
  const pids = sh("pgrep -f 'ms-playwright/firefox.*(isForBrowser|wait-for-browser)'").trim().split('\n')
  for (const pid of pids) say('stack ' + pid, audioThreads(sh(`sudo gdb -batch -nx -ex 'set pagination off' -ex 'thread apply all bt 14' -p ${pid} 2>/dev/null | grep -E '^#|^Thread' | cut -c1-170`)))
  for (const pid of pids) say('threads ' + pid, sh(`for t in /proc/${pid}/task/*; do echo $(cat $t/comm) $(cut -d' ' -f3 $t/stat); done | sort | uniq -c | sort -rn | head -40`))
  await page.bringToFront().catch(() => {})
  say('after bringToFront', await within(state(page)))
}

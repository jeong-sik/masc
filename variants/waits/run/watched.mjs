// Has the engine say what it waits for when its browser has not answered something for 40 s, and who still answers then.
import { readFileSync, writeFileSync } from 'node:fs'
const file = 'src/eyes/browser.ts'
let text = readFileSync(file, 'utf8')
const swap = (was, is) => { if (text.split(was).length !== 2) throw new Error(`the engine has another shape: ${was}`); text = text.replace(was, () => is) }
swap("import { join } from 'node:path'\n", `import { join } from 'node:path'
import { appendFileSync } from 'node:fs'
import { execFileSync } from 'node:child_process'
const labelOf = (method: string, params: Record<string, any>): string => {
  if (method === 'Page.captureScreenshot') return \`picture \${params.format} of \${JSON.stringify(params.clip)}, beyond \${params.captureBeyondViewport}\`
  if (method !== 'Runtime.evaluate') return \`\${method} \${JSON.stringify(params).slice(0, 160)}\`
  return \`in the page: \${/return JSON\\.stringify\\(await \\(([^]{0,90})/.exec(params.expression)?.[1]?.replace(/\\s+/g, ' ') ?? String(params.expression).slice(0, 60)}\`
}
const SILENT = 40_000
`)
swap('  let next = 0, alive = true\n', `  let next = 0, alive = true
  const asked = new Map<number, { what: string; page: string; at: number; isEvent?: boolean }>(), past: string[] = []
  const began = Date.now()
  let told = 0, heardAt = Date.now()
  const say = (line: string) => { if (process.env.WAITS) appendFileSync(process.env.WAITS, \`\${process.pid} \${line}\\n\`) }
  const answers = async (ms: number, work: Promise<unknown>): Promise<string> => {
    const at = Date.now(); let clock: ReturnType<typeof setTimeout> | undefined
    const came = await Promise.race([work.then(got => \`answers \${JSON.stringify(got)?.slice(0, 90)}\`, (problem: unknown) => \`refuses: \${String(problem).slice(0, 120)}\`), new Promise<string>(yes => { clock = setTimeout(yes, ms, 'does NOT answer') })])
    clearTimeout(clock)
    return \`\${came} after \${Date.now() - at} ms\`
  }
  const seen = new Set<number>()
  const watch = setInterval(() => {
    const isSilent = Date.now() - heardAt > SILENT, late = [...asked.entries()].filter(([, one]) => Date.now() - one.at > SILENT && (!one.isEvent || isSilent))
    if (told > 2 || !alive || !late.length || seen.has(late[0]![0])) return
    told++; seen.add(late[0]![0])
    void (async () => {
      const [first, one] = late[0]!, page = one.page || undefined
      say(\`STANDSTILL in \${process.argv.slice(1).join(' ').slice(-90)}, a browser of \${Math.round((Date.now() - began) / 1000)} s, call \${first} of \${next}\`)
      for (const [id, open] of asked) say(\`  open: \${id} \${open.what} of page \${open.page.slice(0, 5)}, \${Math.round((Date.now() - open.at) / 1000)} s\`)
      say(\`  before it: \${past.slice(-14).join(' | ')}\`)
      try { say(execFileSync('ps', ['-eo', 'pid,ppid,stat,pcpu,time,args'], { encoding: 'utf8' }).split('\\n').filter(line => line.includes(profile)).map(line => \`  \${line.replace(/--user-data-dir=\\S+/, '').slice(0, 60)} \${/--type=\\S+/.exec(line)?.[0] ?? 'browser'}\${/--utility-sub-type=\\S+/.exec(line)?.[0] ?? ''}\`).join('\\n')) } catch (problem) { say(String(problem)) }
      const isOpen = () => asked.has(first)
      const clip = { x: 0, y: 0, width: 40, height: 40, scale: 1 }
      const tries: [string, () => Promise<unknown>][] = [
        ['the browser', () => send('Browser.getVersion', {})],
        ['the page', () => send('Runtime.evaluate', { expression: '1 + 1', returnByValue: true }, page)],
        ['its state', () => send('Runtime.evaluate', { expression: 'JSON.stringify([document.readyState, document.visibilityState, document.hasFocus(), innerWidth, innerHeight, document.fonts.status, document.getAnimations().length, document.images.length])', returnByValue: true }, page)],
        ['its layout', () => send('Runtime.evaluate', { expression: 'document.body.getBoundingClientRect().height', returnByValue: true }, page)],
        ['its next frame', () => send('Runtime.evaluate', { expression: 'new Promise(yes => requestAnimationFrame(() => yes(performance.now())))', returnByValue: true, awaitPromise: true }, page)],
        ['its fonts', () => send('Runtime.evaluate', { expression: 'document.fonts.ready.then(all => all.size)', returnByValue: true, awaitPromise: true }, page)],
        ['another picture of it', () => send('Page.captureScreenshot', { format: 'png', captureBeyondViewport: true, clip }, page).then(({ data }) => String(data).length)],
        ['a picture of its screen', () => send('Page.captureScreenshot', { format: 'png' }, page).then(({ data }) => String(data).length)],
        ['a new page and its picture', async () => {
          const { browserContextId } = await send('Target.createBrowserContext', { disposeOnDetach: true }), { targetId } = await send('Target.createTarget', { url: 'about:blank', browserContextId }), { sessionId } = await send('Target.attachToTarget', { targetId, flatten: true })
          const { data } = await send('Page.captureScreenshot', { format: 'png', clip }, String(sessionId))
          return String(data).length
        }],
        // What might bring it on again.
        ['told to come to the front', () => send('Page.bringToFront', {}, page)],
        ['told to be active', () => send('Page.setWebLifecycleState', { state: 'active' }, page)],
        ['told of a focus', () => send('Emulation.setFocusEmulationEnabled', { enabled: true }, page)],
        ['given another size', () => send('Emulation.setDeviceMetricsOverride', { width: 777, height: 555, deviceScaleFactor: 1, mobile: false }, page)],
      ]
      for (const [who, ask] of tries) {
        const was = isOpen(), said = await answers(5000, ask())
        say(\`  \${who} \${said}\${was && !isOpen() ? ', AND WHAT WAS OPEN CAME' : ''}\`)
      }
      await new Promise(yes => setTimeout(yes, 3000))
      say(\`  in the end what was open \${isOpen() ? 'is still open' : 'came'}\`)
    })()
  }, 2000)
  watch.unref()
`)
swap("  child.once('exit', (code, signal) => end(`the browser ended (${signal ?? code})`))", "  child.once('exit', (code, signal) => { clearInterval(watch); end(`the browser ended (${signal ?? code})`) })")
swap('    waiting.set(id, { method, sessionId, resolve, reject })\n    write?.write(', `    asked.set(id, { what: labelOf(method, params as Record<string, any>), page: sessionId ?? '', at: Date.now() })
    const done = () => { const one = asked.get(id); asked.delete(id); if (one) { past.push(\`\${id} \${one.what.slice(0, 110)} \${Date.now() - one.at}ms\`); if (past.length > 40) past.shift() } }
    waiting.set(id, { method, sessionId, resolve: answer => { done(); resolve(answer) }, reject: problem => { done(); reject(problem) } })
    write?.write(`)
swap("      const message = JSON.parse(Buffer.concat(parts).toString('utf8')) as Message\n", "      const message = JSON.parse(Buffer.concat(parts).toString('utf8')) as Message\n      heardAt = Date.now()\n")
swap("stop = listen(id, method, m => { stop(); waiting.delete(mark); resolve(m.params ?? {}) })\n            waiting.set(mark, { method, sessionId: id, resolve, reject })",
  "stop = listen(id, method, m => { stop(); waiting.delete(mark); asked.delete(mark); resolve(m.params ?? {}) })\n            asked.set(mark, { what: `that it is told of ${method}`, page: id, at: Date.now(), isEvent: true })\n            waiting.set(mark, { method, sessionId: id, resolve, reject })")
swap("          for (const key of [...listeners.keys()]) if (key.startsWith(`${id} `)) listeners.delete(key)\n", "          for (const key of [...listeners.keys()]) if (key.startsWith(`${id} `)) listeners.delete(key)\n          for (const [mark, one] of asked) if (one.isEvent && one.page === id) asked.delete(mark)\n")
writeFileSync(file, text)

// Starts Chromium and talks to it over a pair of pipes. No debugging port is
// opened: whoever reaches such a port drives every signed-in site, and a
// Keeper's container can reach the ports of its host.
import { type ChildProcess, spawn } from 'node:child_process'
import type { Readable, Writable } from 'node:stream'
import { type Browser, type ConnectOverCDPTransport, chromium } from 'playwright-core'
import { SdkError } from './errors.ts'

const FLAGS = [
  '--no-first-run', '--no-default-browser-check', '--no-startup-window', '--remote-debugging-pipe',
  // The pipe alone makes Chromium tell every site that it is under automation.
  // To a site this is the ordinary browser of the person who signed in, as ego lite is.
  '--disable-blink-features=AutomationControlled',
  // A window that lies behind others keeps drawing and running its page.
  // Otherwise a screenshot waits for a picture that is not made.
  '--disable-backgrounding-occluded-windows', '--disable-renderer-backgrounding', '--disable-background-timer-throttling',
  '--disable-features=CalculateNativeWinOcclusion,MacWebContentsOcclusion',
]

function pipes(write: Writable, read: Readable): ConnectOverCDPTransport {
  let rest: Buffer[] = []
  const transport: ConnectOverCDPTransport = {
    send: message => { write.write(JSON.stringify(message) + '\0') },
    close: () => { write.end() },
  }
  read.on('data', (chunk: Buffer) => {
    let from = 0
    for (let end = chunk.indexOf(0); end >= 0; end = chunk.indexOf(0, from)) {
      const message = Buffer.concat([...rest, chunk.subarray(from, end)]).toString('utf8')
      rest = []
      from = end + 1
      transport.onmessage?.(JSON.parse(message) as object)
    }
    if (from < chunk.length) rest.push(chunk.subarray(from))
  })
  read.on('close', () => transport.onclose?.('the browser closed its pipe'))
  write.on('error', () => transport.onclose?.('the browser closed its pipe'))
  return transport
}

export interface Running { browser: Browser; process: ChildProcess; ended: Promise<void> }

/** Starts the program on a profile folder, which keeps its sign-ins from one start to the next. The signal ends the program. */
export async function startChromium(options: { program: string; profile: string; headless: boolean; scratch: string; signal: AbortSignal }): Promise<Running> {
  const child = spawn(options.program, [...FLAGS, ...(options.headless ? ['--headless'] : []), `--user-data-dir=${options.profile}`],
    { stdio: ['ignore', 'ignore', 'inherit', 'pipe', 'pipe'], signal: options.signal })
  const ended = new Promise<void>(resolve => { child.once('exit', () => resolve()); child.once('error', () => resolve()) })
  const failed = new Promise<never>((_, reject) => {
    child.once('error', error => reject(new SdkError(`${options.program} did not start: ${error.message}`)))
    // Chromium that finds the profile in use hands over to the running one and leaves.
    child.once('exit', code => reject(new SdkError(`${options.program} ended at its start (${code ?? 'signal'}); its profile ${options.profile} may be open in another browser`)))
  })
  failed.catch(() => undefined)
  try {
    const transport = pipes(child.stdio[3] as Writable, child.stdio[4] as Readable)
    const browser = await Promise.race([chromium.connectOverCDP(transport, { isLocal: true, artifactsDir: options.scratch }), failed])
    return { browser, process: child, ended }
  } catch (error) {
    // Left alone it would keep the lock of the profile, and no other could start.
    child.kill()
    throw error
  }
}

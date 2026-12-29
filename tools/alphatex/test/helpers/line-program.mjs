// A program that is driven by lines on its input and reports in lines.
import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { setTimeout as delay } from 'node:timers/promises'

const waitMilliseconds = 10_000
const running = new Map()

// A program that never ends would hold a check until its CI job is cancelled
// without a word. After `seconds` this prints what each one said and gives up.
export function giveUpAfter(seconds) {
  setTimeout(() => {
    for (const [child, program] of running) console.error(`still running: ${child.spawnargs.join(' ')}\n${program.text()}`)
    killPrograms()
    process.exit(1)
  }, seconds * 1000).unref()
}

export function startProgram(command, args = []) {
  const child = spawn(command, args, { stdio: ['pipe', 'pipe', 'pipe'] })
  const lines = []
  let rest = '', errors = ''
  const ended = new Promise((resolve, reject) => {
    child.once('error', reject)
    child.once('close', (code, signal) => { running.delete(child); resolve(code ?? signal) })
  })
  const program = {
    child, lines, ended, onLine() {},
    text: () => `${lines.join('\n')}\n${errors}`,
    json: () => lines.map(line => JSON.parse(line)),
    tell: value => child.stdin.write(JSON.stringify(value) + '\n'),
    async until(test, what) {
      const deadline = Date.now() + waitMilliseconds
      while (!test()) {
        if (Date.now() > deadline) assert.fail(`${command} ${args.join(' ')}: no ${what}\n${program.text()}`)
        await delay(5)
      }
    },
  }
  running.set(child, program)
  child.stdin.on('error', () => {})
  child.stderr.setEncoding('utf8').on('data', text => { errors += text })
  child.stdout.setEncoding('utf8').on('data', text => {
    const parts = (rest + text).split('\n')
    rest = parts.pop()
    for (const line of parts) { lines.push(line); program.onLine(line) }
  })
  return program
}
export function killPrograms() { for (const child of running.keys()) child.kill('SIGKILL') }

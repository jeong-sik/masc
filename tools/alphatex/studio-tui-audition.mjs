import { spawn } from 'node:child_process'
import { createInterface } from 'node:readline'
import { fileURLToPath } from 'node:url'
import { transportPath } from './playback.mjs'

// CoreAudio renders the selected SoundFont alongside backing playback. An
// acknowledgement starts each audition's note length after the preset loads.
export class StudioNoteAudition {
  constructor({ soundfontPath, output, failed }) {
    this.font = soundfontPath ?? fileURLToPath(import.meta.resolve('@coderline/alphatab/soundfont/sonivox.sf2'))
    this.output = output; this.failed = failed
    this.sequence = 0; this.queue = Promise.resolve()
  }

  note(channel, program, { pitch, velocity }, seconds) {
    const owner = this.owner ?? this.open()
    clearTimeout(owner.timer)
    owner.note = { kind: 'on', id: ++this.sequence, channel, program, pitch, velocity }
    owner.seconds = seconds
    if (owner.ready) owner.send(owner.note)
  }

  open() {
    const args = ['audition', '--font', this.font]
    if (this.output !== undefined) args.push('--output', this.output)
    const child = spawn(transportPath, args, { stdio: ['pipe','pipe','pipe'] })
    const owner = { child, send(message) { child.stdin.write(JSON.stringify(message) + '\n') } }
    this.owner = owner
    let detail = ''
    const fail = error => {
      if (this.owner === owner) { this.stop(); this.failed(error) }
    }
    child.stderr.setEncoding('utf8').on('data', bytes => { detail = bytes.trim() })
    child.on('error', fail); child.stdin.on('error', fail)
    createInterface({ input: child.stdout }).on('line', line => {
      if (this.owner !== owner) return
      try {
        const event = JSON.parse(line)
        if (event.kind === 'ready') {
          owner.ready = true
          if (owner.note) owner.send(owner.note)
        } else if (event.kind === 'on' && event.id === owner.note?.id) {
          owner.timer = setTimeout(() => {
            if (this.owner === owner) owner.send({ kind: 'off', id: event.id })
          }, owner.seconds * 1000)
        } else if (event.kind === 'error') fail(new Error(event.message))
      } catch (error) { fail(error) }
    })
    const done = new Promise(resolve => child.once('close', (code, signal) => {
      clearTimeout(owner.timer)
      if (this.owner === owner) fail(new Error(detail || `Note audition ended (${code ?? signal})`))
      resolve()
    }))
    this.queue = Promise.all([this.queue, done]).then(() => {})
    return owner
  }

  stop() {
    const owner = this.owner
    if (!owner) return
    this.owner = null; clearTimeout(owner.timer)
    owner.child.stdin.end()
  }
}

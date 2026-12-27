// The player in the audio thread. It is built as a file of its own and loaded by player.ts.
import { arithmeticOf } from './arithmetic'
import { PlayerCore } from './core'
import { PLAYER, type Setup, type ToAudio, type ToPage } from './protocol'

// What TypeScript's DOM library leaves out: the globals of an AudioWorklet
// (https://webaudio.github.io/web-audio-api/#AudioWorkletGlobalScope).
declare const sampleRate: number
declare const currentFrame: number
declare class AudioWorkletProcessor {
  readonly port: MessagePort
}
declare function registerProcessor(
  name: string,
  processor: new (options: { processorOptions: Setup }) => AudioWorkletProcessor & {
    process(inputs: Float32Array[][], outputs: Float32Array[][]): boolean
  },
): void

/** The page hears of the place this often, in frames. */
const REPORT = 1024

const reasonOf = (error: unknown) => (error instanceof Error ? error.message : String(error))

// The arithmetic writes zeros once the last sound has died away.
const isSilent = (samples: Float32Array) => samples.every(sample => sample === 0)

/** The players that make music now. All of them share the time of this thread. */
const sounding = new Set<MusicPlayer>()

class MusicPlayer extends AudioWorkletProcessor {
  private core: PlayerCore | null = null
  private reported = -REPORT
  private silent = false

  constructor({ processorOptions: { program } }: { processorOptions: Setup }) {
    super()
    this.port.onmessage = ({ data }: MessageEvent<ToAudio>) => {
      if (data.kind === 'close') this.end()
      else this.guard(core => core.tell(data))
      // The page may have waited for this, so silence is said again.
      this.silent = false
    }
    try {
      this.core = new PlayerCore(arithmeticOf(program, sampleRate), sampleRate, (song, offset, pulse) => {
        // A sample has reached the speakers once the output clock has passed it.
        this.say({ kind: 'pulse', song, at: currentFrame + offset + 1, pulse })
      })
    } catch (error) {
      this.fail(error)
    }
  }

  process(_inputs: Float32Array[][], [output]: Float32Array[][]): boolean {
    const [left, right] = output ?? []
    if (left === undefined || right === undefined) return this.core !== null
    this.guard(core => {
      const ended = core.render(left, right, sounding.size === (sounding.has(this) ? 1 : 0))
      if (core.playing) sounding.add(this)
      else sounding.delete(this)
      if (ended !== null) this.say({ kind: 'ended', song: ended })
      const silent = !core.playing && !core.busy && !core.ringing && isSilent(left) && isSilent(right)
      if (silent && !this.silent) this.say({ kind: 'silent' })
      this.silent = silent
      if (core.playing && currentFrame - this.reported >= REPORT) {
        this.reported = currentFrame
        const where = core.where()
        if (where !== null) this.say({ kind: 'place', at: currentFrame + left.length, where })
      }
    })
    return this.core !== null
  }

  private say(message: ToPage): void {
    this.port.postMessage(message)
  }

  private end(): void {
    this.core = null
    sounding.delete(this)
  }

  /** What failed once is not asked again: its state can be half of one and half of another. */
  private fail(error: unknown): void {
    this.end()
    this.say({ kind: 'failed', why: reasonOf(error) })
  }

  private guard(use: (core: PlayerCore) => void): void {
    if (this.core === null) return
    try {
      use(this.core)
    } catch (error) {
      this.fail(error)
    }
  }
}

registerProcessor(PLAYER, MusicPlayer)

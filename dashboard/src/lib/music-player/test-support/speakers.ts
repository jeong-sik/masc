// The audio of a browser for tests. Time passes when a test says so, and messages between the
// page and the audio thread come a little later than they are sent, as they do in a browser.
import { vi } from 'vitest'

const RATE = 48_000
const QUANTUM = 128
/** A screen shows a new picture about this often, in frames. */
const PICTURE = 768

class Port {
  onmessage: ((event: { readonly data: unknown }) => void) | null = null
  other: Port | null = null
  constructor(private readonly send: (arrive: () => void) => void = queueMicrotask) {}
  postMessage(data: unknown, transfer: Transferable[] = []): void {
    const sent = transfer.length ? structuredClone(data, { transfer }) : data
    this.send(() => this.other?.onmessage?.({ data: sent }))
  }
}

interface Processor {
  process(inputs: Float32Array[][], outputs: Float32Array[][]): boolean
}

class Context {
  state: 'running' | 'suspended' | 'closed' = 'suspended'
  frame = 0
  readonly sampleRate = RATE
  readonly destination = {}
  readonly level = { value: 1 }
  readonly processors = new Map<string, new (options: unknown) => Processor>()
  readonly nodes = new Set<Node>()
  readonly audioWorklet: { addModule(url: string): Promise<void> }

  constructor(readonly speakers: Speakers) {
    speakers.contexts.push(this)
    this.audioWorklet = {
      addModule: async () => {
        vi.stubGlobal('registerProcessor', (name: string, processor: new (options: unknown) => Processor) => {
          this.processors.set(name, processor)
        })
        await speakers.load()
      },
    }
  }
  async resume(): Promise<void> {
    this.state = 'running'
  }
  async suspend(): Promise<void> {
    this.state = 'suspended'
  }
  async close(): Promise<void> {
    this.state = 'closed'
  }
  createGain() {
    return { gain: this.level, connect: () => undefined }
  }
  get currentTime() {
    return this.frame / RATE
  }
  getOutputTimestamp() {
    return { contextTime: Math.max(0, this.frame - this.speakers.latency) / RATE }
  }
}

class Node {
  readonly port = new Port()
  onprocessorerror: (() => void) | null = null
  readonly processor: Processor

  constructor(private readonly context: Context, name: string, options: { readonly processorOptions: unknown }) {
    const processor = context.processors.get(name)
    if (processor === undefined) throw new Error(`no processor has the name ${name}`)
    portOfNext = new Port(arrive => context.speakers.toPage(arrive))
    portOfNext.other = this.port
    this.port.other = portOfNext
    this.processor = new processor(options)
  }
  connect(): void {
    this.context.nodes.add(this)
  }
  disconnect(): void {
    this.context.nodes.delete(this)
  }
}

let portOfNext = new Port()

export class Speakers {
  readonly contexts: Context[] = []
  hear?: (output: readonly Float32Array[], level: number) => void
  /** What the device has in store, in frames. */
  latency = 0
  private pictures: Array<() => void> = []
  private late: Array<() => void> | null = null

  /** `load` runs the file of the audio thread. */
  constructor(public load: () => Promise<unknown>) {
    const speakers = this
    vi.stubGlobal('sampleRate', RATE)
    vi.stubGlobal('AudioContext', class extends Context {
      constructor() {
        super(speakers)
      }
    })
    vi.stubGlobal('AudioWorkletNode', Node)
    vi.stubGlobal('AudioWorkletProcessor', class {
      readonly port = portOfNext
    })
    vi.stubGlobal('requestAnimationFrame', (picture: () => void) => this.pictures.push(picture))
    vi.stubGlobal('cancelAnimationFrame', () => {
      this.pictures = []
    })
  }

  get awake(): boolean {
    return this.contexts.some(context => context.state === 'running')
  }

  toPage(arrive: () => void): void {
    if (this.late === null) queueMicrotask(arrive)
    else this.late.push(arrive)
  }

  /** What the audio thread says from now on is on its way until `arrive`. */
  hold(): void {
    this.late = []
  }

  arrive(): void {
    const late = this.late ?? []
    this.late = null
    for (const arrive of late) arrive()
  }

  /** Draw the latest report without advancing the device clock. */
  picture(): void {
    for (const picture of this.pictures.splice(0)) picture()
  }

  async pass(frames: number): Promise<void> {
    for (let passed = 0; passed < frames; passed += QUANTUM) {
      for (const context of this.contexts) {
        if (context.state !== 'running') continue
        vi.stubGlobal('currentFrame', context.frame)
        for (const node of context.nodes) {
          const output = [new Float32Array(QUANTUM), new Float32Array(QUANTUM)]
          if (!node.processor.process([], [output])) context.nodes.delete(node)
          this.hear?.(output, context.level.value)
        }
        context.frame += QUANTUM
      }
      if (passed % PICTURE === 0) this.picture()
      await Promise.resolve()
    }
  }
}

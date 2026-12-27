import { waveRenderer, type WaveRequest } from './wave-render'

const receive = waveRenderer(reply => self.postMessage(reply))
self.addEventListener('message', ({ data }: MessageEvent<WaveRequest>) => receive(data))

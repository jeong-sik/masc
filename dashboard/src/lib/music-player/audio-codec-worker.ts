import { encodeRenderedAudio, type EncodeJob, type EncodeReply } from './audio-codec'

function reply(value: EncodeReply) {
  self.postMessage(value)
}

self.addEventListener('message', ({ data }: MessageEvent<EncodeJob>) => {
  let percent = 0
  void encodeRenderedAudio(data, ratio => {
    const next = Math.floor(ratio * 100)
    if (next > percent) {
      percent = next
      reply({ kind: 'progress', ratio })
    }
  }).then(blob => reply({ kind: 'complete', blob }))
    .catch((error: unknown) => reply({ kind: 'failed', message: error instanceof Error ? error.message : String(error) }))
})

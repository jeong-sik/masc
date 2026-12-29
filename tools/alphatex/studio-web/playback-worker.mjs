import { playbackMix } from './playback.mjs'

const mix = playbackMix()

self.onmessage = async ({ data: { id, request } }) => {
  try {
    const bytes = await mix(request)
    self.postMessage({ id, bytes }, [bytes.buffer])
  } catch (error) {
    self.postMessage({ id, error: error.message ?? String(error) })
  }
}

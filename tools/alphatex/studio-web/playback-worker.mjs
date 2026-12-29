import { playbackBytes } from './playback.mjs'

self.onmessage = async ({ data: { id, request } }) => {
  try {
    const bytes = await playbackBytes(request)
    self.postMessage({ id, bytes }, [bytes.buffer])
  } catch (error) {
    self.postMessage({ id, error: error.message ?? String(error) })
  }
}

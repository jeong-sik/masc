import { buildWorldAtlasPacket, type WorldAtlasJob, type WorldAtlasPacket } from './world-memory-atlas-packet'

interface AtlasWorkerScope {
  postMessage(data: WorldAtlasPacket, transfer: Transferable[]): void
}

self.addEventListener('message', ({ data }: MessageEvent<WorldAtlasJob>) => {
  const packet = buildWorldAtlasPacket(data)
  const port = self as unknown as AtlasWorkerScope
  port.postMessage(packet, [packet.positions.buffer, packet.relations.buffer, packet.memberships.buffer])
})

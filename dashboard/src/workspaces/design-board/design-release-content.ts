import { err, ok } from '../../lib/result'
import type { Release, ReleasedFile } from './design-answers'
import type { Line, Reply } from './design-line'
import { pieceAt, sha256 } from './design-pictures'

const damaged = '받은 파일이 온전하지 않습니다.'

export async function listFiles(line: Line, design: string, release: Release, current: () => boolean):
Promise<Reply<readonly ReleasedFile[]> | null> {
  const reply = await line.readIfCurrent('release_files', { design, tar: release.tar }, current)
  if (!reply || !reply.ok) return reply
  if (reply.value.tar !== release.tar) return err('다른 판의 파일 목록입니다.')
  const names = new Set<string>()
  let end = 0
  for (const { path, from, bytes } of reply.value.files) {
    const name = path.toLowerCase()
    if (names.has(name) || from < end || from >= release.bytes || bytes > release.bytes - from) {
      return err('발행한 파일 목록을 확인할 수 없습니다.')
    }
    end = from + bytes
    names.add(name)
  }
  return ok(reply.value.files)
}

export interface Content {
  readonly blob: Blob
  readonly text?: string
}

export async function readFile(line: Line, release: Release, file: ReleasedFile, current: () => boolean):
Promise<Reply<Content> | null> {
  const parts: Uint8Array<ArrayBuffer>[] = []
  let from = file.from
  const end = from + file.bytes
  while (from < end && current()) {
    const most = end - from
    const reply = await line.readIfCurrent('pictures', { of: [{ sha: release.tar, from, most }] }, current)
    if (!reply || !reply.ok) return reply
    const [piece] = reply.value.pictures
    if (piece === undefined) return err(damaged)
    if ('say' in piece) return err(piece.say)
    if (piece.type !== 'application/x-tar' || piece.bytes !== release.bytes) return err(damaged)
    const part = pieceAt(piece, release.tar, from)
    if (part === null || part.length > most) return err(damaged)
    parts.push(part)
    from += part.length
  }
  if (!current()) return null
  // Never navigate to markup or scripts under the dashboard's origin.
  const blob = new Blob(parts, { type: 'application/octet-stream' })
  if (await sha256(blob) !== file.sha) return err(damaged)
  if (!current()) return null
  if (!file.text) return ok({ blob })
  try {
    return ok({ blob, text: new TextDecoder('utf-8', { fatal: true }).decode(await blob.arrayBuffer()) })
  } catch {
    return err('파일을 텍스트로 읽을 수 없습니다.')
  }
}

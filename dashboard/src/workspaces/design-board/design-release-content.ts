import { err, ok } from '../../lib/result'
import type { Code, Release, ReleasedFile } from './design-answers'
import type { Line, Reply } from './design-line'
import { pieceAt, sha256 } from './design-pictures'
import { LOOKS_AGAIN_MS } from './design-store'

const damaged = '받은 파일이 온전하지 않습니다.'

/** Every file has a name of its own and lies in the tar, after the one before it. */
function checked(code: Code): Reply<Code> {
  const names = new Set<string>()
  let end = 0
  for (const { path, from, bytes } of code.files) {
    const name = path.toLowerCase()
    if (names.has(name) || from < end || from >= code.bytes || bytes > code.bytes - from) {
      return err('파일 목록을 확인할 수 없습니다.')
    }
    end = from + bytes
    names.add(name)
  }
  return ok(code)
}

/** The code that the studio makes of a draft. It answers while it packs, and is asked again until it has it. */
export async function codeOf(line: Line, design: string, draft: number, current: () => boolean): Promise<Reply<Code> | null> {
  while (current()) {
    const reply = await line.readBeside('code', { design, draft })
    if (!reply.ok) return reply
    if (reply.value.code) return checked(reply.value.code)
    await new Promise(resolve => setTimeout(resolve, LOOKS_AGAIN_MS))
  }
  return null
}

/** The files of a release, as it went out. */
export async function filesOf(line: Line, design: string, release: Release, current: () => boolean): Promise<Reply<Code> | null> {
  const reply = await line.readIfCurrent('release_files', { design, tar: release.tar }, current)
  if (!reply || !reply.ok) return reply
  const { tar, bytes } = reply.value
  return tar === release.tar && bytes === release.bytes ? checked(reply.value) : err('다른 판의 파일 목록입니다.')
}

export interface Content {
  readonly blob: Blob
  readonly text?: string
}

export async function readFile(line: Line, code: Code, file: ReleasedFile, current: () => boolean):
Promise<Reply<Content> | null> {
  const parts: Uint8Array<ArrayBuffer>[] = []
  let from = file.from
  const end = from + file.bytes
  while (from < end && current()) {
    const most = end - from
    const reply = await line.readIfCurrent('pictures', { of: [{ sha: code.tar, from, most }] }, current)
    if (!reply || !reply.ok) return reply
    const [piece] = reply.value.pictures
    if (piece === undefined) return err(damaged)
    if ('say' in piece) return err(piece.say)
    if (piece.type !== 'application/x-tar' || piece.bytes !== code.bytes) return err(damaged)
    const part = pieceAt(piece, code.tar, from)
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

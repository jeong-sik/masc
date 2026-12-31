import { err, ok } from '../../lib/result'
import type { Code, Release, ReleasedFile } from './design-answers'
import type { Line, Reply } from './design-line'
import { pieceAt, sha256 } from './design-pictures'
import { LOOKS_AGAIN_MS } from './design-store'

const damaged = '받은 파일이 온전하지 않습니다.'
const TAR = 'application/x-tar'
/** A tar is made of such blocks. One before each file says what that is, and the file fills its last one up. */
const BLOCK = 512
/** Two empty ones are its end. */
const END = 2 * BLOCK

/** Every file has a name of its own and lies in the tar with the block about it, after the one before it. No code takes any other. */
function checked(code: Code): Reply<Code> {
  const names = new Set<string>()
  const paths = new Set(code.files.map(({ path }) => path))
  let end = 0
  for (const { path, from, bytes } of code.files) {
    const name = path.toLowerCase()
    if (names.has(name) || from < end + BLOCK || from >= code.bytes || bytes > code.bytes - from) {
      return err('파일 목록을 확인할 수 없습니다.')
    }
    end = from + bytes
    names.add(name)
  }
  if (code.begin?.some(({ takes }) => takes.some(path => !paths.has(path)))) return err('파일 목록을 확인할 수 없습니다.')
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

/** Some bytes of a tar, in the pieces that the worker gives. */
async function piecesOf(
  line: Line, { tar, bytes }: Code, from: number, end: number, current: () => boolean, onPiece?: (bytes: number) => void,
): Promise<Reply<readonly Uint8Array<ArrayBuffer>[]> | null> {
  const parts: Uint8Array<ArrayBuffer>[] = []
  while (from < end && current()) {
    const most = end - from
    const reply = await line.readIfCurrent('pictures', { of: [{ sha: tar, from, most }] }, current)
    if (!reply || !reply.ok) return reply
    const [piece] = reply.value.pictures
    if (piece === undefined) return err(damaged)
    if ('say' in piece) return err(piece.say)
    if (piece.type !== TAR || piece.bytes !== bytes) return err(damaged)
    const part = pieceAt(piece, tar, from)
    if (part === null || part.length > most) return err(damaged)
    parts.push(part)
    from += part.length
    onPiece?.(part.length)
  }
  return current() ? ok(parts) : null
}

export interface Content {
  readonly blob: Blob
  readonly text?: string
}

export async function readFile(line: Line, code: Code, file: ReleasedFile, current: () => boolean):
Promise<Reply<Content> | null> {
  const reply = await piecesOf(line, code, file.from, file.from + file.bytes, current)
  if (!reply || !reply.ok) return reply
  // Never navigate to markup or scripts under the dashboard's origin.
  const blob = new Blob([...reply.value], { type: 'application/octet-stream' })
  if (await sha256(blob) !== file.sha) return err(damaged)
  if (!current()) return null
  if (!file.text) return ok({ blob })
  try {
    return ok({ blob, text: new TextDecoder('utf-8', { fatal: true }).decode(await blob.arrayBuffer()) })
  } catch {
    return err('파일을 텍스트로 읽을 수 없습니다.')
  }
}

/** Bytes of a tar that follow each other, and what in them has a SHA-256 to check them by. */
interface Run {
  readonly from: number
  readonly end: number
  readonly holds: readonly Pick<ReleasedFile, 'from' | 'bytes' | 'sha'>[]
}
/** What somebody can save of a tar. */
export interface Cut {
  readonly bytes: number
  readonly runs: readonly Run[]
  /** None where the tar brings its own. */
  readonly end: number
}
export const allOf = ({ tar, bytes }: Code): Cut =>
  ({ bytes, runs: [{ from: 0, end: bytes, holds: [{ from: 0, bytes, sha: tar }] }], end: 0 })
/** Some of the files alone, as a tar of their own. Those that lie beside each other are read together. */
export function someOf({ files }: Code, paths: readonly string[]): Cut {
  const runs: Run[] = []
  for (const file of files.filter(({ path }) => paths.includes(path))) {
    const from = file.from - BLOCK
    const end = file.from + Math.ceil(file.bytes / BLOCK) * BLOCK
    const last = runs.at(-1)
    if (last?.end === from) runs.splice(-1, 1, { from: last.from, end, holds: [...last.holds, file] })
    else runs.push({ from, end, holds: [file] })
  }
  return { bytes: runs.reduce((sum, run) => sum + run.end - run.from, END), runs, end: END }
}

/** `onShare` hears how much of it is here, from 0 to 1. */
export async function readTar(line: Line, code: Code, cut: Cut, current: () => boolean, onShare: (share: number) => void):
Promise<Reply<Blob> | null> {
  const parts: Blob[] = []
  let got = 0
  for (const { from, end, holds } of cut.runs) {
    const reply = await piecesOf(line, code, from, end, current, (bytes) => {
      got += bytes
      onShare(got / cut.bytes)
    })
    if (!reply || !reply.ok) return reply
    const part = new Blob([...reply.value])
    for (const file of holds) {
      const at = file.from - from
      if (await sha256(part.slice(at, at + file.bytes)) !== file.sha) return err(damaged)
    }
    parts.push(part)
  }
  return current() ? ok(new Blob([...parts, new Uint8Array(cut.end)], { type: TAR })) : null
}

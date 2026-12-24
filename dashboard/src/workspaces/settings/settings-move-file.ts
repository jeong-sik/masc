/**
 * The one file of a move between servers: the settings as the server wrote
 * them, and the secrets it sealed under a passphrase.
 */

import { isRecord } from '../../components/common/normalize'

export interface MoveFile {
  /** Absent when only secrets were chosen. */
  readonly settings?: unknown
  /** Absent when no secret was chosen. */
  readonly secrets?: unknown
}

export function readMoveFile(text: string): MoveFile {
  let raw: unknown
  try {
    raw = JSON.parse(text)
  } catch {
    throw new Error('JSON 파일이 아닙니다.')
  }
  // Until 0.89 the settings and the secrets were two files, each with its version at the top.
  if (isRecord(raw) && raw.schema_version !== undefined) {
    throw new Error('이전 버전에서 만든 파일입니다. 두 서버를 같은 버전으로 맞춘 뒤 다시 내보내세요.')
  }
  if (!isRecord(raw) || (raw.settings === undefined && raw.secrets === undefined)) {
    throw new Error('masc 가 내보낸 파일이 아닙니다.')
  }
  return { settings: raw.settings, secrets: raw.secrets }
}

const localDate = (at: Date) =>
  [at.getFullYear(), at.getMonth() + 1, at.getDate()].map((part) => String(part).padStart(2, '0')).join('-')

export function downloadMoveFile(file: MoveFile) {
  const url = URL.createObjectURL(new Blob([JSON.stringify(file, null, 2)], { type: 'application/json' }))
  const link = document.createElement('a')
  link.href = url
  link.download = `masc-settings-${localDate(new Date())}.json`
  link.click()
  URL.revokeObjectURL(url)
}

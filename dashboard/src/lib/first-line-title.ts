const TITLE_CHARS = 80

/** The title of a post that carries none: its first line. */
export function firstLineTitle(body: string): string {
  const end = body.indexOf('\n')
  const line = (end === -1 ? body : body.slice(0, end)).trim()
  return line.length > 0 ? line.slice(0, TITLE_CHARS) : '제목 없음'
}

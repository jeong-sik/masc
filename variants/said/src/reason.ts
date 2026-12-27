// What went wrong, in words for whoever asked. The system names the file that
// it could not use, and whoever asks can do nothing with a file or a folder of
// this machine. Whoever leaves one out here writes it to the log.
import { getSystemErrorMap } from 'node:util'

/** A failed fetch keeps what went wrong in its cause. */
export function reason(problem: unknown): string {
  if (!(problem instanceof Error)) return String(problem)
  const { path, errno = 0, message } = problem as NodeJS.ErrnoException
  const said = path === undefined ? message : getSystemErrorMap().get(errno)?.[1] ?? 'the system does not say why'
  return problem.cause instanceof Error ? `${said}, ${reason(problem.cause)}` : said
}

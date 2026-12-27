// The questions as they come in, one a line. A line ends at "\n" and nowhere
// else: JSON can hold every other character that some programs take for the end
// of one, such as U+2028.
import { addAbortSignal, type Readable } from 'node:stream'

const END = '\n'.charCodeAt(0)

/** The lines of an input, until it ends or `ending` says so. */
export async function* linesOf(input: Readable, ending: AbortSignal): AsyncGenerator<string> {
  const chunks: AsyncIterable<Buffer> = addAbortSignal(ending, input), parts: Buffer[] = []
  // A letter can begin in one chunk and end in the next, so a line is read when it is whole.
  const line = () => Buffer.concat(parts.splice(0)).toString('utf8')
  try {
    for await (const chunk of chunks) {
      let from = 0
      for (let at = chunk.indexOf(END); at >= 0; at = chunk.indexOf(END, from)) {
        parts.push(chunk.subarray(from, at))
        yield line()
        from = at + 1
      }
      if (from < chunk.length) parts.push(chunk.subarray(from))
    }
  } catch (problem) {
    if (ending.aborted) return
    throw problem
  }
  if (parts.length) yield line()
}

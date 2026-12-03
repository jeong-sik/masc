import { baseStyle } from './terminal-style.mjs'

// Each foreground view owns the terminal while it is visible. A child can
// replace every cell, so returning to its parent starts a fresh frame.
const owners = new WeakMap()

export class TerminalScreen {
  constructor(output) {
    this.output = output
    this.lines = []
  }

  present(lines, graphics = '') {
    const rows = this.output.rows || 24, columns = this.output.columns || 80
    const fresh = owners.get(this.output) !== this || rows !== this.rows || columns !== this.columns
    const next = []
    let bytes = ''
    for (let index = 0; index < rows; index++) {
      const line = lines[index] ?? ''
      next.push(line)
      if (fresh || line !== this.lines[index]) {
        // Replace text first, then erase any suffix of the previous line.
        bytes += `\x1b[${index + 1};1H${line}\x1b[K`
      }
    }
    if (bytes || graphics) this.output.write(`\x1b[?2026h${baseStyle}${bytes}${graphics}${baseStyle ? '\x1b[0m' : ''}\x1b[?2026l`)
    this.lines = next
    this.rows = rows
    this.columns = columns
    owners.set(this.output, this)
  }
}

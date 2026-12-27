/** The least that is a font: a list of one table, and that table, which knows no letters. */
export function letterless(): Buffer {
  const HEAD = 12, ROW = 16, EMPTY = 4, font = Buffer.alloc(HEAD + ROW + EMPTY)
  font.writeUInt16BE(1, 4); font.write('cmap', HEAD, 'latin1')
  font.writeUInt32BE(HEAD + ROW, HEAD + 8); font.writeUInt32BE(EMPTY, HEAD + 12)
  return font
}

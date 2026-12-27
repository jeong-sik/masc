// All written sources keep their original bytes next to the performance.
const textScores = ['.atex', '.alphatex']
export const scoreExtensions = ['.gp', '.gp3', '.gp4', '.gp5', '.gpx', '.musicxml', '.xml', '.mxl', ...textScores]

// The first binary importer reads a fixed-size GP header before it can
// reject the format. A short, valid AlphaTex fragment has no such header.
export function scoreSource(name, bytes) {
  if (!name || !textScores.some(extension => name.toLowerCase().endsWith(extension))) return bytes
  return new TextDecoder('utf-8', { fatal: true }).decode(bytes)
}

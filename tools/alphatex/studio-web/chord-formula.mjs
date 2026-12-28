const formulas = new Map([
  ['', '1 3 5'], ['m', '1 b3 5'], ['maj7', '1 3 5 7'], ['m7', '1 b3 5 b7'], ['7', '1 3 5 b7'],
  ['sus2', '1 2 5'], ['sus4', '1 4 5'], ['7sus4', '1 4 5 b7'], ['dim', '1 b3 b5'], ['aug', '1 3 #5'],
  ['dim7', '1 b3 b5 bb7'], ['m7b5', '1 b3 b5 b7'], ['mMaj7', '1 b3 5 7'],
  ['6', '1 3 5 6'], ['m6', '1 b3 5 6'], ['add9', '1 3 5 9'], ['madd9', '1 b3 5 9'],
  ['9', '1 3 5 b7 9'], ['m9', '1 b3 5 b7 9'], ['maj9', '1 3 5 7 9'],
  ['11', '1 3 5 b7 9 11'], ['m11', '1 b3 5 b7 9 11'], ['13', '1 3 5 b7 9 13'],
  ['7b9', '1 3 5 b7 b9'], ['7#9', '1 3 5 b7 #9'], ['maj7#11', '1 3 5 7 #11'],
  ['7#11', '1 3 5 b7 #11'], ['7b5', '1 3 b5 b7'], ['7#5', '1 3 #5 b7'], ['5', '1 5'],
  ['6/9', '1 3 5 6 9'], ['m6/9', '1 b3 5 6 9'], ['9sus4', '1 4 5 b7 9'],
  ['maj11', '1 3 5 7 9 11'], ['maj13', '1 3 5 7 9 11 13'], ['m13', '1 b3 5 b7 9 11 13'],
])
export const chordSuffixes = [...formulas.keys()]

// Degree numbers in a chord symbol and their letters within one octave.
const letters = new Map([[5, '5'], [9, '2'], [11, '4'], [13, '6']])
export const adjustableDegrees = [...letters.keys()]

export function chordBody({ tonic, quality, alterations }) {
  const changes = adjustableDegrees.filter(n => alterations.has(n)).map(n => alterations.get(n) + n)
  return tonic + quality + (changes.length ? '(' + changes.join(',') + ')' : '')
}

// A slash before a note names a bass. The slash within 6/9 belongs to the quality.
export function chordFormula(symbol) {
  if (typeof symbol !== 'string') return null
  const normalized = symbol.replaceAll('♭', 'b').replaceAll('♯', '#')
  const low = /\/([A-G][b#]?)$/u.exec(normalized)
  const name = low ? normalized.slice(0, low.index) : normalized
  const match = /^([A-G][b#]?)([^()]*)(?:\(([^()]+)\))?$/u.exec(name)
  if (!match) return null
  const [, tonic, quality, changes] = match
  const formula = formulas.get(quality)
  if (!formula) return null
  const alterations = new Map()
  const intervals = formula.split(' ')
  if (changes) for (const token of changes.split(',')) {
    const change = /^([b#]?)(5|9|11|13)$/u.exec(token.trim())
    if (!change) return null
    const degree = Number(change[2])
    if (alterations.has(degree)) return null
    alterations.set(degree, change[1])
    const index = intervals.findIndex(tone => tone.replace(/^[#b]+/u, '') === change[2])
    if (index < 0) intervals.push(change[0])
    else intervals[index] = change[0]
  }
  // Preserve a lower 2, 4 or 6 when adding a raised or lowered extension.
  const tones = intervals.map(term => term.replace(/\d+$/u, n => letters.get(Number(n)) ?? n))
  return { tonic, quality, alterations, bass: low?.[1], name, tones }
}

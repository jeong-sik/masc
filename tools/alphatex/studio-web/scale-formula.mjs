// Chromatic steps above the tonic, in the one accepted spelling for
// a hand-built set. Named scales keep their own diatonic spelling.
export const steps = ['1', 'b2', '2', 'b3', '3', '4', '#4', '5', 'b6', '6', 'b7', '7']
const longest = steps.join(' ').length

export function customScale(value) {
  if (typeof value !== 'string' || value.length > longest) return false
  const parts = value.split(' ')
  if (parts[0] !== steps[0] || parts.length < 2) return false
  let prior = 0
  for (const item of parts.slice(1)) {
    const index = steps.indexOf(item)
    if (index <= prior) return false
    prior = index
  }
  return true
}

// Rotate the seven degrees, measuring each from its new tonic.
export function minorModes(parent) {
  const octave = steps.length
  return parent.slice(1).map(({ pitch: root }, mode) =>
    parent.slice(mode + 1).concat(parent.slice(0, mode + 1))
      .map(({ pitch }, letter) => ({ letter, pitch: (pitch + octave - root) % octave })))
}

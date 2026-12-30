// What the scales are called on screen. The English names are the stored values.
const korean = new Map([
  ['major', '장음계'], ['minor', '자연 단음계'], ['harmonic minor', '화성 단음계'], ['melodic minor', '가락 단음계'],
  ['major pentatonic', '메이저 펜타토닉'], ['minor pentatonic', '마이너 펜타토닉'],
  ['major blues', '메이저 블루스'], ['minor blues', '마이너 블루스'],
  ['dorian', '도리안'], ['phrygian', '프리지안'], ['lydian', '리디안'], ['mixolydian', '믹솔리디안'], ['locrian', '로크리안'],
  ['whole tone', '온음음계'], ['altered', '얼터드'],
])
// A mode of a minor scale is named after the degree it starts on.
export function scaleLabel(name) {
  const [parent, degree] = name.split(' · ')
  const label = korean.get(parent) ?? parent
  return degree ? label + ' ' + degree + '번째 선법' : label
}

// Those that most exercises are about come first.
export const scaleGroups = [
  ['자주 쓰는 음계', ['major', 'minor', 'minor pentatonic', 'major pentatonic', 'minor blues', 'major blues']],
  ['선법', ['dorian', 'phrygian', 'lydian', 'mixolydian', 'locrian']],
]

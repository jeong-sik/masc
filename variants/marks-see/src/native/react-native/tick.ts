// A file that goes with a screen on which somebody ticks something. React Native
// has a switch for that, which is much larger.

export const TICKS = `// What somebody ticks.
import { Pressable, type PressableProps, type StyleProp, View, type ViewStyle } from 'react-native'

const BLUE = '#0075ff', RIM = '#767676'

/** A box to tick as a browser draws it, or a round one that goes off when another of them goes on. */
export function Tick({ isOn, onChange, round = false, size = 13, tint = BLUE, style, ...given }: Omit<PressableProps, 'style' | 'onPress' | 'children'> & {
  readonly isOn: boolean
  readonly onChange: (isOn: boolean) => void
  readonly round?: boolean
  readonly size?: number
  readonly tint?: string
  readonly style?: StyleProp<ViewStyle>
}) {
  const unit = size / 13, white = '#ffffff'
  const box: ViewStyle = { width: size, height: size, borderWidth: unit, borderColor: isOn ? tint : RIM, borderRadius: round ? size / 2 : 2 * unit, backgroundColor: isOn && !round ? tint : white }
  const dot: ViewStyle = { margin: 1.5 * unit, flex: 1, borderRadius: size / 2, backgroundColor: tint }
  const hook: ViewStyle = { position: 'absolute', left: 3.35 * unit, top: 0.91 * unit, width: 4.5 * unit, height: 8.2 * unit, borderColor: white, borderRightWidth: 1.9 * unit, borderBottomWidth: 1.9 * unit, transform: [{ rotate: '43deg' }] }
  return (
    // A finger needs more room than it takes.
    <Pressable role={round ? 'radio' : 'checkbox'} aria-checked={isOn} hitSlop={Math.max(0, (44 - size) / 2)} {...given} onPress={() => onChange(round || !isOn)} style={[{ width: size, height: size, alignItems: 'center', justifyContent: 'center' }, style]}>
      <View style={box}>{isOn && <View style={round ? dot : hook} />}</View>
    </Pressable>
  )
}
`

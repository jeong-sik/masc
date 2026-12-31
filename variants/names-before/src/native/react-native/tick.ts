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
  const white = '#ffffff'
  const box: ViewStyle = { width: size, height: size, borderWidth: 1, borderColor: isOn ? tint : RIM, borderRadius: round ? size / 2 : isOn ? 2 : 2.5, backgroundColor: isOn && !round ? tint : white }
  const dot: ViewStyle = { margin: 0.2 * size - 1, flex: 1, borderRadius: size / 2, backgroundColor: tint }
  const hook: ViewStyle = { position: 'absolute', left: 0.32 * size - 1, top: 0.1 * size - 1, width: 0.35 * size, height: 0.66 * size, borderColor: white, borderRightWidth: 0.16 * size, borderBottomWidth: 0.16 * size, transform: [{ rotate: '38.6deg' }] }
  return (
    // A finger needs more room than it takes.
    <Pressable role={round ? 'radio' : 'checkbox'} aria-checked={isOn} hitSlop={Math.max(0, (44 - size) / 2)} {...given} onPress={() => onChange(round || !isOn)} style={[{ width: size, height: size, alignItems: 'center', justifyContent: 'center' }, style]}>
      <View style={box}>{isOn && <View style={round ? dot : hook} />}</View>
    </Pressable>
  )
}
`

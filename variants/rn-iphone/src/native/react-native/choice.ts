// A file that goes with a screen on which somebody chooses one of a list. React
// Native has no view for that.

export const CHOICES = `// What somebody chooses one of.
import { type ReactNode, useState } from 'react'
import { Modal, Pressable, type PressableProps, ScrollView, type StyleProp, StyleSheet, Text, type ViewStyle } from 'react-native'

/** A list that opens where somebody touches it. What stands in it is how it looks while it is closed. */
export function Choice({ chosen, offers, onChange, children, ...given }: Omit<PressableProps, 'style' | 'onPress' | 'children'> & {
  readonly chosen: string
  readonly offers: readonly string[]
  readonly onChange: (chosen: string) => void
  readonly style?: StyleProp<ViewStyle>
  readonly children: ReactNode
}) {
  const [isOpen, setOpen] = useState(false), close = () => setOpen(false)
  return (
    <>
      <Pressable role="combobox" aria-expanded={isOpen} aria-valuetext={given['aria-label'] === undefined ? undefined : chosen} {...given} onPress={() => setOpen(true)}>{children}</Pressable>
      {/* An iPhone that lies on its side would turn the screen upright for one that does not say all of these. */}
      <Modal visible={isOpen} transparent animationType="fade" supportedOrientations={['portrait', 'portrait-upside-down', 'landscape']} onRequestClose={close}>
        <Pressable accessible={false} onPress={close} style={styles.around}>
          <ScrollView style={styles.list}>
            {offers.map((offer, i) => (
              <Pressable key={i} role="option" aria-selected={offer === chosen} onPress={() => { onChange(offer); close() }} style={[styles.offer, offer === chosen && styles.chosen]}>
                <Text style={styles.words}>{offer}</Text>
              </Pressable>
            ))}
          </ScrollView>
        </Pressable>
      </Modal>
    </>
  )
}

const styles = StyleSheet.create({
  around: { flex: 1, alignItems: 'center', justifyContent: 'center', padding: 24, backgroundColor: '#00000066' },
  list: { flexGrow: 0, width: '100%', maxWidth: 320, borderRadius: 12, backgroundColor: '#ffffff' },
  offer: { justifyContent: 'center', minHeight: 48, paddingVertical: 12, paddingHorizontal: 20 },
  chosen: { backgroundColor: '#0000000f' },
  words: { fontSize: 16, color: '#1f1f1f' },
})
`

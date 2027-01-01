// A file that goes with a screen on which something opens and closes. React
// Native has no view for that.

export const FOLDS = `// What opens and closes.
import { Children, useState } from 'react'
import { Pressable, View, type ViewProps } from 'react-native'

/** The first thing in it is its title, which opens and closes the others. That is \`called\` something where it does not say so itself. */
export function Folds({ open = false, called, children, ...given }: ViewProps & { readonly open?: boolean; readonly called?: string }) {
  const [isOpen, setOpen] = useState(open), [title, ...rest] = Children.toArray(children)
  return (
    <View {...given}>
      <Pressable role="button" aria-label={called} aria-expanded={isOpen} onPress={() => setOpen(!isOpen)}>{title}</Pressable>
      {isOpen && rest}
    </View>
  )
}
`

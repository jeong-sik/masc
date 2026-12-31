// A file that goes with a screen on which something opens and closes. React
// Native has no view for that.

export const FOLDS = `// What opens and closes.
import { Children, useState } from 'react'
import { Pressable, View, type ViewProps } from 'react-native'

/** The first thing in it is its title, which opens and closes the others. */
export function Folds({ open = false, children, ...given }: ViewProps & { readonly open?: boolean }) {
  const [isOpen, setOpen] = useState(open), [title, ...rest] = Children.toArray(children)
  return (
    <View {...given}>
      <Pressable role="button" aria-expanded={isOpen} onPress={() => setOpen(!isOpen)}>{title}</Pressable>
      {isOpen && rest}
    </View>
  )
}
`

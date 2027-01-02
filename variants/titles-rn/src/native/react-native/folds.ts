// A file that goes with a screen on which something opens and closes. React
// Native has no view for that.

export const FOLDS = `// What opens and closes.
import { Children, type ReactNode, useState } from 'react'
import { Pressable, View, type ViewProps } from 'react-native'

/** The first thing in it is its title, which opens and closes the others. One that changes with that is given as \`title\`. It is \`called\` something where it does not say so itself. */
export function Folds({ open = false, called, title, children, ...given }: ViewProps & {
  readonly open?: boolean
  readonly called?: string
  readonly title?: (isOpen: boolean) => ReactNode
}) {
  const [isOpen, setOpen] = useState(open), all = Children.toArray(children), [first, ...rest] = title ? [title(isOpen), ...all] : all
  return (
    <View {...given}>
      <Pressable role="button" aria-label={called} aria-expanded={isOpen} onPress={() => setOpen(!isOpen)}>{first}</Pressable>
      {isOpen && rest}
    </View>
  )
}
`

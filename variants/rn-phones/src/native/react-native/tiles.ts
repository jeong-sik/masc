// A file that goes with a screen where a picture comes again and again. React
// Native lays a px of its file on a point of the screen, and a phone has two or
// three of those for each px of a page.

export const TILES = `// A picture that comes again and again.
import { Image, type ImageProps, PixelRatio, Platform, View, type ViewProps } from 'react-native'

/** How much smaller than on a page React Native draws a picture in tiles. A browser draws it as large. */
const POINTS = Platform.OS === 'web' ? 1 : PixelRatio.get()

/** One of them is \`width\` by \`height\`, and the first begins so far from the corner. \`file\` is how large the picture is by itself. */
export function Tiles({ source, file, width = file.width, height = file.height, x = 0, y = 0, across = true, down = true, style, ...given }: ViewProps & {
  readonly source: ImageProps['source']
  readonly file: { readonly width: number; readonly height: number }
  readonly width?: number
  readonly height?: number
  readonly x?: number
  readonly y?: number
  readonly across?: boolean
  readonly down?: boolean
}) {
  const scaleX = (POINTS * width) / file.width, scaleY = (POINTS * height) / file.height
  const left = across && x ? x - width : x, top = down && y ? y - height : y
  return (
    <View {...given} style={[style, { overflow: 'hidden' }]}>
      <View style={[{ position: 'absolute', left, top }, across ? { right: 0 } : { width }, down ? { bottom: 0 } : { height }]}>
        <Image
          source={source}
          resizeMode="repeat"
          style={{
            width: \`\${100 / scaleX}%\`,
            height: \`\${100 / scaleY}%\`,
            // In less room than one of them needs, all of them would get smaller.
            minWidth: file.width / POINTS,
            minHeight: file.height / POINTS,
            transformOrigin: 'top left',
            transform: [{ scaleX }, { scaleY }],
          }}
        />
      </View>
    </View>
  )
}
`

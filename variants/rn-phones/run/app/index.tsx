// Shows the page that the machine asks for, at three widths, and tells where every view lies.
import { registerRootComponent } from 'expo'
import { useFonts } from 'expo-font'
import { useEffect, useRef, useState } from 'react'
import { Dimensions, PixelRatio, Platform, StatusBar, View } from 'react-native'
import { SafeAreaProvider } from 'react-native-safe-area-context'
import { held } from './kit'
import { pages } from './pages'

const post = (path: string, told: unknown) => fetch(`http://127.0.0.1:9099/${path}`, { method: 'POST', body: JSON.stringify(told) })
const soon = (ms: number) => new Promise(done => setTimeout(done, ms))

function boxes(root: any) {
  const all: Record<string, number[]> = {}, from = root.getBoundingClientRect()
  const walk = (view: any) => {
    if (view.id) { const at = view.getBoundingClientRect(); all[view.id] = [at.x - from.x, at.y - from.y, at.width, at.height, 0] }
    for (let n = 0; n < view.children.length; n++) walk(view.children[n])
  }
  walk(root)
  return all
}
function Page({ name }: { name: string }) {
  const { Screen, fontFiles } = pages[name]!, [loaded, error] = useFonts(fontFiles), root = useRef<any>(null), [width, setWidth] = useState(390)
  useEffect(() => {
    if (error) void post('said', { text: `fonts: ${error.message}` })
    if (!loaded) return
    void (async () => {
      const { width: wide, height: high } = Dimensions.get('window'), is: Record<string, unknown> = {}
      await post('said', { text: `${Platform.OS} ${Platform.Version}, ${wide}x${high} at ${PixelRatio.get()}, letters ${PixelRatio.getFontScale()}, bar ${StatusBar.currentHeight}` })
      for (const one of [360, 430, 390]) { setWidth(one); await soon(900); is[one] = boxes(root.current) }
      await post('boxes', is)
      for (let y = 0, n = 0; n < 9; n++) {
        held.page?.scrollTo({ y, animated: false }); await soon(500); await post('shoot', { y })
        if (y + high >= held.high) break
        y += 700
      }
      await post('done', { high: held.high })
    })().catch(why => post('said', { text: `stopped: ${why?.stack ?? why}` }))
  }, [loaded, error])
  return loaded ? <View ref={root} style={{ width, flex: 1 }}><Screen key={width} /></View> : null
}
function App() {
  const [name, setName] = useState<string>()
  useEffect(() => { fetch('http://127.0.0.1:9099/page').then(r => r.text()).then(setName) }, [])
  return name ? <SafeAreaProvider><Page name={name} /></SafeAreaProvider> : null
}
registerRootComponent(App)

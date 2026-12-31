// Shows the page that the machine asks for, as an app would, and tells where the keyboard begins.
import { registerRootComponent } from 'expo'
import { useFonts } from 'expo-font'
import { useEffect, useState } from 'react'
import { Keyboard, PixelRatio } from 'react-native'
import { SafeAreaProvider, useSafeAreaInsets } from 'react-native-safe-area-context'
import { pages } from './pages'

const post = (path: string, told: unknown) => fetch(`http://127.0.0.1:9099/${path}`, { method: 'POST', body: JSON.stringify(told) }).catch(() => {})
function Page({ name }: { name: string }) {
  const { Screen, fontFiles } = pages[name]!, [loaded, error] = useFonts(fontFiles)
  useEffect(() => { if (loaded || error) void post('ready', { error: error?.message }) }, [loaded, error])
  return loaded ? <Screen /> : null
}
function Told() {
  const insets = useSafeAreaInsets()
  useEffect(() => { void post('insets', { ...insets, keyboard: Keyboard.metrics()?.screenY }) }, [insets])
  return null
}
function App() {
  const [name, setName] = useState<string>()
  useEffect(() => {
    const shown = Keyboard.addListener('keyboardDidShow', ({ endCoordinates }) => void post('keyboard', { top: endCoordinates.screenY, scale: PixelRatio.get() }))
    fetch('http://127.0.0.1:9099/page').then(r => r.text()).then(setName)
    return () => shown.remove()
  }, [])
  return name ? <SafeAreaProvider><Told /><Page name={name} /></SafeAreaProvider> : null
}
registerRootComponent(App)

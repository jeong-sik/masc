// What the screens take of React Native. Their page can be scrolled from outside.
import { ScrollView as Plain, type ScrollViewProps } from 'react-native'
export { Image, KeyboardAvoidingView, Modal, Platform, Pressable, StatusBar, StyleSheet, Switch, Text, TextInput, View } from 'react-native'

export const held: { page?: { scrollTo(to: { y: number; animated: boolean }): void } | undefined; high: number } = { high: 0 }
export const ScrollView = (props: ScrollViewProps) => props.horizontal ? <Plain {...props} /> : <Plain {...props} ref={it => { held.page = it ?? undefined }} onContentSizeChange={(_, high) => { held.high = high }} />

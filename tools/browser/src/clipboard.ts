// A paste is a real one: the content lies in the clipboard while the keys are
// pressed. The SDK does that with the clipboard of macOS and puts back what was
// in it. Without a window, and on Linux, the browser has one that it fills itself.
import { withTemporaryClipboardText as withTheirs } from 'ego-sdk/clipboard'
import { OWN_CLIPBOARD } from './clipboard-key.ts'

type Content = Parameters<typeof withTheirs>[0]

export async function withTemporaryClipboardText<T>(content: Content, action: () => Promise<T>): Promise<T> {
  const { ego } = globalThis as unknown as { ego: { [OWN_CLIPBOARD]: (content: Content) => Promise<boolean> } }
  return await ego[OWN_CLIPBOARD](content) ? action() : withTheirs(content, action)
}

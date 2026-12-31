// What the browser of ego lite puts into a script's process as `globalThis.ego`,
// here in front of the process that holds the browser. The ego SDK is built on it.
import { type Json, type SdkError, toWire } from './errors.ts'
import { OWN_CLIPBOARD, OWN_ENDED, OWN_KEEPING, OWN_LEAVING, OWN_NUMBERING, OWN_WORKING } from './own-keys.ts'
import type { Line } from './client.ts'

/** The calls that answer a failure with its text and code. Only a snapshot throws. */
const CALLS = ['useTaskSpace', 'createTaskSpace', 'claimTaskSpace', 'takeOverTaskSpace', 'handOffTaskSpace', 'completeTaskSpace', 'closeTaskSpace', 'listTaskSpaces', 'listProfiles', 'createTab', 'listTabs'] as const

export function native(line: Line): object {
  const ego = {
    onCDPMessage: undefined as ((message: string) => void) | undefined,
    onSendCDPMessageError: undefined as ((message: string, code: string) => void) | undefined,
    sendCDPMessage: (message: string) => { line.speak(message) },
    [OWN_CLIPBOARD]: (content: Json) => line.call('copy', [content]),
    [OWN_ENDED]: line.over,
    [OWN_NUMBERING]: () => line.call('numbering', []),
    [OWN_KEEPING]: (targetId: string, hosts: string[]) => line.call('keepToHosts', [targetId, hosts]),
    [OWN_LEAVING]: (targetId: string) => line.call('leftFor', [targetId]),
    // Only what a person sees depends on it, so a command does not wait for it. A browser that has ended is told of by the next call.
    [OWN_WORKING]: (now: boolean) => { line.call('working', [now]).catch(() => undefined) },
    snapshot: (options?: Json) => line.call('snapshot', [options ?? {}]).catch((error: SdkError) => { throw Object.assign(new Error(error.message), { error_code: error.code }) }),
    ...Object.fromEntries(CALLS.map(name => [name, (...args: Json[]) => line.call(name, args).catch((error: SdkError) => { const { message, code } = toWire(error); return { error: message, error_code: code } })])),
  }
  line.hear(told => { if ('cdp' in told) ego.onCDPMessage?.(JSON.stringify(told.cdp)); else ego.onSendCDPMessageError?.(told.refused.message, told.refused.code) })
  return ego
}

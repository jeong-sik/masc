// What a call can fail with. The names, codes and fields are the ones that
// masc's connection scripts read (assets/browser/ego-native-error.js and
// lib/browser_ego_release.ml), so they are part of the contract.

export type Json = null | boolean | number | string | Json[] | { [key: string]: Json | undefined }
export type Fields = { [key: string]: Json | undefined }

export class SdkError extends Error {
  readonly fields: Fields
  constructor(message: string, fields: Fields = {}, name = 'Error') {
    super(message)
    this.name = name
    this.fields = fields
  }
}

/**
 * The target was not pressed, because no single usable element was found.
 * `transient`: it can still turn up. `permanent`: the same call fails again.
 */
export const unresolved = (message: string, kind: 'transient' | 'permanent') => new SdkError(message, { kind }, 'ElementResolutionError')

/** The first line of what Playwright says, without the name of its method and its call log. */
export function reason(error: unknown): string {
  const text = error instanceof Error ? error.message : String(error)
  return (text.split('\n')[0] ?? '').replace(/^[a-zA-Z]+\.[a-zA-Z]+: /, '').replace(/^Error: /, '')
}

/** What a target was not pressed for: what lay over it, or else the last thing that Playwright's call log says was waited for. */
export function held(error: unknown): string {
  const [, ...log] = (error instanceof Error ? error.message : '').split('\n').map(line => line.replace(/^\s*-\s*/, '').trim()).filter(line => line !== '' && line !== 'Call log:')
  return log.find(line => line.includes('intercepts pointer events')) ?? [reason(error), ...log.slice(-1)].join(' ')
}

export interface WireError { name: string; message: string; fields: Fields }
export const toWire = (error: unknown): WireError => error instanceof SdkError
  ? { name: error.name, message: error.message, fields: error.fields }
  : { name: error instanceof Error ? error.name : 'Error', message: reason(error), fields: {} }
export const fromWire = ({ name, message, fields }: WireError): Error => Object.assign(new SdkError(message, fields, name), fields)

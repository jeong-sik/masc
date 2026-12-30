// The SDK that citrolabs publishes (package.json pins its commit). It is taken
// from its sources when the program is bundled (scripts/bundle.ts), and puts its
// functions into the script's process when it is loaded.
declare module 'ego-sdk' {
  export {}
}
declare module 'ego-sdk/clipboard' {
  export function withTemporaryClipboardText<T>(content: string | { text: string; html?: string }, action: () => Promise<T>): Promise<T>
}
declare module 'ego-sdk/snapshot-result' {
  export function rewriteSnapshotRefIds(content: string, refIds: ReadonlyMap<string, string>): string
}

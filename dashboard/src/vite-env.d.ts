/// <reference types="vite/client" />

declare module '*.css'

/** The source identity `vite build` read when it started (vite.config.ts);
 *  null under `vite serve` and in tests. */
declare const __MASC_SOURCE_IDENTITY__: string | null

/** The SHA-256 of the persisted documents `vite build` shipped
 *  (dev/persisted-documents-plugin.ts); null under `vite serve` and in tests. */
declare const __MASC_DASHBOARD_BUNDLE_HASH__: string | null

declare module '*config/remote-mcp.toml' {
  const config: ReturnType<typeof import('../dev/remote-mcp').parseRemoteMcp>
  export default config
}

declare module '*/take-page.js?function' {
  /** Gives the page of this window as one file that runs nothing, as it stands when it is called. */
  const takePage: (give: (file: Blob) => void) => Promise<unknown>
  export default takePage
}

declare module 'virtual:masc-sound' {
  const program: import('../dev/sound-program-plugin').SoundProgram
  export default program
}

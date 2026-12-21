/// <reference types="vite/client" />

declare module '*.css'

/** The source identity `vite build` read when it started (vite.config.ts);
 *  null under `vite serve` and in tests. */
declare const __MASC_SOURCE_IDENTITY__: string | null

declare module '*config/remote-mcp.toml' {
  const config: ReturnType<typeof import('../dev/remote-mcp').parseRemoteMcp>
  export default config
}

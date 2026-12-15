/// <reference types="vite/client" />

declare module '*.css'

declare module '*config/remote-mcp.toml' {
  const config: ReturnType<typeof import('../dev/remote-mcp').parseRemoteMcp>
  export default config
}

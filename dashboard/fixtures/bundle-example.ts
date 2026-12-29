/** Build an example from its own entry point, without deployment files or .env. */
import { fileURLToPath } from 'node:url'
import { build } from 'vite'

export async function bundleExample(entry: URL) {
  const root = fileURLToPath(new URL('..', import.meta.url))
  const result = await build({
    root, configFile: false, envFile: false, publicDir: false, logLevel: 'error',
    build: {
      write: false, cssCodeSplit: false, modulePreload: false, target: 'es2022', assetsInlineLimit: () => true,
      rollupOptions: { input: fileURLToPath(entry), output: { format: 'iife', inlineDynamicImports: true } },
    },
  })
  if (!('output' in result)) throw new Error('Expected one preview output.')
  const script = result.output.find(file => file.type === 'chunk' && file.isEntry)
  const style = result.output.find(file => file.type === 'asset' && file.fileName.endsWith('.css'))
  if (script?.type !== 'chunk' || style?.type !== 'asset' || typeof style.source !== 'string') {
    throw new Error('Missing preview script or stylesheet.')
  }
  return {
    css: style.source.replace(/<\/style/gi, '<\\/style'),
    js: script.code.replace(/<\/script/gi, '<\\/script'),
  }
}

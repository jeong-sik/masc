import type { Plugin } from 'vite'

const FUNCTION_QUERY = '?function'
const CALL = '()'

/**
 * `import take from './take-page.js?function'` gives the function of a script that is one call of a function.
 *
 * A Keeper sends such a script to a page as text. The dashboard cannot run text: its policy has no `unsafe-eval`. So the
 * script is built into the dashboard, without the call at its end.
 */
export function scriptFunctionPlugin(): Plugin {
  return {
    name: 'masc-dashboard-script-function',
    enforce: 'pre',
    transform(code, id) {
      if (!id.endsWith(FUNCTION_QUERY)) return undefined
      const script = code.trimEnd()
      if (!script.endsWith(CALL)) this.error(`${id} does not end with the call of its function.`)
      return { code: `export default ${script.slice(0, -CALL.length)}`, map: null }
    },
  }
}

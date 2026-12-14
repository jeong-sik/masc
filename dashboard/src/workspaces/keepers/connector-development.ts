import { asRecord, asString } from '../../lib/json-coerce'
import { changeTemplates } from './connector-changes'
import { parseUrl } from '../../lib/parse-url'
import { collection, hasError, list, meta, operations, type ConnectorItem, type Registration, type Row, type Template } from './connector-model'

function index(value: unknown) {
  return typeof value === 'number' && Number.isSafeInteger(value) && value >= 0 ? value : undefined
}

function diagnostic(row: Row, envelope: Row | null): ConnectorItem | null {
  const message = asString(row.message) ?? asString(row.description)
  const file = asString(row.file ?? row.filePath ?? row.path ?? row.uri ?? envelope?.file ?? envelope?.uri)
  if (!file || !message) return null
  const start = asRecord(asRecord(row.range)?.start)
  // LSP ranges use zero-based positions. Explicit display coordinates
  // supplied by an IDE are already presentation values.
  const line = start ? index(start.line) : undefined
  const column = start ? index(start.character) : undefined
  const position = [file, line === undefined ? index(row.line ?? row.lineNumber) : line + 1,
    column === undefined ? index(row.column) : column + 1].filter(value => value !== undefined).join(':')
  const severity = row.severity ?? row.level
  const code = asString(row.code) ?? index(row.code)?.toString()
  const snippet = typeof row.snippet === 'string' && row.snippet.trim() ? row.snippet : undefined
  return {
    kind: 'diagnostic', title: message, href: null,
    metadata: meta({ level: asString(severity) ?? index(severity)?.toString(), path: position, code }),
    preview: snippet ? { kind: 'code', source: snippet } : undefined,
  }
}

function device(row: Row): ConnectorItem | null {
  const title = asString(row.serial) ?? asString(row.id)
  const status = asString(row.state ?? row.status)
  if (!title || !status) return null
  return {
    kind: 'device', title, href: null,
    metadata: meta({ status, model: row.model, type: row.product }), excerpt: asString(row.device),
  }
}

function tab(row: Row): ConnectorItem | null {
  const url = typeof row.url === 'string' ? parseUrl(row.url) : null
  if (!url || !['http:', 'https:'].includes(url.protocol)) return null
  const title = asString(row.title) ?? url.hostname
  // A visited website is not a connector-owned destination.
  return {
    kind: 'browser', title, href: null, metadata: meta({
      host: url.hostname, status: typeof row.active === 'boolean' ? row.active ? '활성' : '비활성' : undefined,
    }), excerpt: asString(row.text),
  }
}

function inventoryTab(row: Row): ConnectorItem | null {
  if (row.url !== 'about:blank') return tab(row)
  return { kind: 'browser', title: asString(row.title) ?? '빈 탭', href: null, metadata: meta({ type: 'about:blank' }) }
}

const tabs: Template['decode'] = (value, envelope) => {
  if (envelope && ((Object.hasOwn(envelope, 'complete') && envelope.complete !== true)
    || (Object.hasOwn(envelope, 'unavailableTabs')
      && (!Array.isArray(envelope.unavailableTabs) || envelope.unavailableTabs.length)))) return null
  return list(Array.isArray(value) ? value : envelope?.tabs, inventoryTab)
}

function testCase(row: Row): ConnectorItem | null {
  const title = asString(row.title)
  const status = asString(row.status)
  if (!title || !status) return null
  const ms = index(row.duration)
  return {
    kind: 'test', title, href: null,
    metadata: meta({ status, project: row.projectName, path: row.file, duration: ms == null ? undefined : `${ms} ms` }),
    excerpt: asString(row.message),
  }
}

const report: Template['decode'] = (value, envelope) => {
  if (!Array.isArray(envelope?.suites)) return list(envelope?.tests ?? value, testCase)
  const pending = [...envelope.suites].reverse()
  const records: Row[] = []
  while (pending.length) {
    const suite = asRecord(pending.pop())
    if (!suite || hasError(suite) || !Array.isArray(suite.specs)) return null
    for (const entry of suite.specs) {
      const spec = asRecord(entry)
      if (!spec || !Array.isArray(spec.tests)) return null
      // A failed spec is data in a successful Playwright report.
      const { ok, ...fields } = spec
      if ((ok !== undefined && typeof ok !== 'boolean') || hasError(fields)) return null
      for (const raw of spec.tests) {
        const test = asRecord(raw)
        if (!test || hasError(test) || !Array.isArray(test.results)) return null
        const last = asRecord(test.results.at(-1))
        records.push({
          title: spec.title, file: spec.file, projectName: test.projectName,
          status: test.status ?? last?.status, duration: last?.duration, message: asRecord(last?.error)?.message,
        })
      }
    }
    if (suite.suites !== undefined) {
      if (!Array.isArray(suite.suites)) return null
      for (let i = suite.suites.length - 1; i >= 0; i--) pending.push(suite.suites[i])
    }
  }
  return list(records, testCase)
}

export const developmentTemplates: Registration[] = [
  ...changeTemplates,
  ...operations('adb', ['devices', 'list_devices'], '기기', collection('devices', device)),
  ...operations('vscode', ['get_diagnostics', 'diagnostics', 'get_errors'], '진단', collection('diagnostics', diagnostic)),
  ...operations('ide', ['get_diagnostics', 'diagnostics', 'getDiagnostics'], '진단', collection('diagnostics', diagnostic)),
  ...operations('xcode', ['XcodeListNavigatorIssues', 'XcodeRefreshCodeIssuesInFile', 'list_issues'], '진단', collection('issues', diagnostic)),
  ...operations('playwright', ['test_report', 'run_tests'], '테스트', report),
  ...operations('playwright', ['browser_tabs', 'list_tabs'], '브라우저 탭', tabs),
  ...operations('ego-lite', ['tabs', 'list_tabs'], '브라우저 탭', tabs),
  ['BrowserTabs', { service: 'masc', operation: '브라우저 탭', decode: tabs }],
  ['masc_browser_tabs', { service: 'masc', operation: '브라우저 탭', decode: tabs }],
]

import { pageInfo } from './connector-pagination'
import { githubTemplates } from './connector-github'
import { redactJsonValue } from '../../components/primitives/structured-payload'
import { asRecord } from '../../lib/json-coerce'
import { publicToolOutput } from './connector-mcp'
import { atlassianArgs, atlassianTemplates, rovoData } from './connector-atlassian'
import { hasError, recordedArgs, type ConnectorResult, type Row, type Template } from './connector-model'
import { mediaTemplates } from './connector-media'
import { driveTemplates } from './connector-drive'
import { studioTemplates } from './connector-studio'
import { githubDiffText } from './connector-changes'
import { repositoryTemplates } from './connector-repository'
import { developmentTemplates } from './connector-development'
import { datadogExport, datadogTruncated, serviceActivityTemplates } from './connector-service-activity'
import { operationsTemplates } from './connector-operations'
import { metricTemplates } from './connector-metrics'
import { driveFetchProjection, driveTextTemplates, embeddedDocument } from './connector-text-documents'
import { documentTemplates } from './connector-documents'
import { workspaceTemplates } from './connector-workspace'

export type { ConnectorResult } from './connector-model'

const templates = new Map<string, Template>([
  ...driveTemplates,
  ...atlassianTemplates,
  ...githubTemplates,
  ...workspaceTemplates,
  ...documentTemplates,
  ...driveTextTemplates,
  ...operationsTemplates,
  ...serviceActivityTemplates,
  ...metricTemplates,
  ...studioTemplates,
  ...mediaTemplates,
  ...developmentTemplates,
  ...repositoryTemplates,
])

export function connectorTemplate(name: string) {
  return templates.get(name)
}

// Only recorded methods in the tool's own registry can refine an operation.
// The same selection drives filtering, search, projection and card labels.
export function connectorOperation(name: string, input: unknown) {
  const base = connectorTemplate(name)
  if (!base) return
  if (base.resolve) {
    const call = base.resolve(input)
    const template = call && connectorTemplate(call.name)
    if (!call || !template || template.service !== base.service || template.resolve) return
    return { template, key: call.name, input: call.args, method: undefined }
  }
  if (base.service === 'atlassian') {
    const args = atlassianArgs(input)
    if (!args && recordedArgs(input)) return
    return { template: base, key: name, input: args, method: undefined }
  }
  const method = base.methods && recordedArgs(input)?.method
  if (method === undefined) return { template: base, key: name, method, input }
  if (typeof method !== 'string') return
  const variant = base.methods?.get(method)
  if (!variant) return
  const template: Template = { service: base.service, ...variant }
  return { template, key: name + ':' + method, method, input }
}

export function connectorResult(name: string, content: string | Row, input?: unknown): ConnectorResult | null {
  const selected = connectorOperation(name, input)
  if (!selected) return null
  const { template, method } = selected
  const readsDiff = template.diff === true
  // Flattened resource bodies no longer carry the audience. Do not
  // reinterpret their contents as a new document or a patch.
  if (typeof content === 'string' && (template.documentSource || template.visibleText || readsDiff)
    && /^[ \t]*MCP resource reference: /m.test(content)) return null
  const output = publicToolOutput(content, {
    isTruncated: template.service === 'datadog' ? datadogTruncated : undefined,
    providerContent: name === 'googledrive_fetch' ? driveFetchProjection : undefined,
    visibleText: template.visibleText,
    plainText: readsDiff ? githubDiffText : undefined,
  })
  if (!output) return null
  if (output.value == null && template.service === 'datadog' && typeof content === 'string') {
    return datadogExport(name, template.operation, content)
  }
  let value = output.value
  const outer = asRecord(value)
  if (hasError(outer) || (method && outer && Object.hasOwn(outer, 'method') && outer.method !== method)) return null
  // Rovo can wrap the text response in data. Other providers own that key.
  if (template.service === 'atlassian' && outer && Object.hasOwn(outer, 'data')) {
    value = rovoData(outer, selected.key)
  }
  const envelope = asRecord(value)
  if (hasError(envelope)) return null
  // Use the original viewer's masking rules before deriving labels,
  // groups, chart data or searchable table cells.
  let masked: unknown
  try {
    masked = redactJsonValue(value)
  } catch {
    return null
  }
  const view = template.documentSource === 'embedded' && output.documents
    ? embeddedDocument(output.documents, template.service === 'github')
    : template.decode(masked, asRecord(masked), selected.input, output.images)
  if (!view) return null
  // Rovo can return the continuation beside data. Prefer the nested page's
  // fields when present, without copying the wrapper into the card.
  const pageSource = outer && outer !== envelope ? { ...outer, ...envelope } : envelope
  // The recorded transport can be complete while the service result isn't.
  const { truncated } = output
  const page = view.kind === 'list' && pageInfo(template.service, pageSource, view.items.length,
    !view.items.length && !view.emptyLabel ? selected.input : undefined, truncated ? { more: false, ...view.page, incomplete: true } : view.page)
  const supplementary = view.kind !== 'images' && output.images
  return { service: template.service, operation: template.operation, ...view, ...(page && { page }), ...(truncated && { truncated }),
    ...(supplementary && { supplementalImages: supplementary }) }
}

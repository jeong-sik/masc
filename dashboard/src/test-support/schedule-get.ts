import { isRecord } from '../lib/type-guards'

/** The dashboard must ask the schedule tool a read-only question. */
export function scheduleGet(request: unknown, read: (id: string) => unknown): Response {
  const tool = 'masc_schedule_get'
  if (!isRecord(request) || request.method !== 'tools/call' || !isRecord(request.params)
    || request.params.name !== tool || !isRecord(request.params.arguments)
    || Object.keys(request.params.arguments).length !== 1 || typeof request.params.arguments.schedule_id !== 'string') {
    throw new Error('Expected a schedule ID lookup')
  }
  const row = read(request.params.arguments.schedule_id)
  return Response.json({ jsonrpc: '2.0', id: request.id, result: {
    isError: false, content: [{ type: 'text', text: JSON.stringify(row) }], structuredContent: row,
    _meta: { 'com.github.yousleepwhen.masc/call': { tool, envelope: { kind: 'tool_call', tool, status: 'ok' } } },
  } })
}

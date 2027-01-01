/** The Goal tool result carried by JSON-RPC, without the transport ID. */
export function goalToolResult(tool: 'masc_goal_upsert' | 'masc_goal_measure', data: unknown) {
  return {
    isError: false, resultType: 'complete',
    _meta: { 'com.github.yousleepwhen.masc/call': { tool, envelope: { kind: 'tool_call', tool, status: 'ok' } } },
    content: [{ type: 'text', text: JSON.stringify(data) }], structuredContent: data,
  }
}

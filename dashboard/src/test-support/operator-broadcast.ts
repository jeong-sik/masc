// The operator action, its preview, and the saved Workspace message
// returned by operator_control.ml and workspace_broadcast.ml.
export function broadcastPreview(message: string) {
  return {
    status: 'ok', confirm_required: true, confirm_token: 'opc_test', trace_id: 'ops-1', tool_name: 'masc_broadcast',
    preview: { actor: 'operator', action_type: 'broadcast', target_type: 'workspace', target_id: null, payload: { message } },
  } as const
}

function executed(message: string) {
  const { trace_id, tool_name, preview, confirm_token } = broadcastPreview(message)
  return { trace_id, tool_name, executed_action: { ...preview, trace_id, confirm_token, delegated_tool: tool_name } }
}

export function broadcastDenied(message: string) {
  return { ...executed(message), status: 'ok', decision: 'deny', result_status: 'not_executed' }
}

export function broadcastSaved(message: string, kind = 'passive', mention: string | null = null, reason?: string) {
  const status = kind === 'rejected' ? 'error' : kind === 'pending' || kind === 'deferred' ? 'deferred' : 'ok'
  return {
    ...executed(message), status, decision: 'confirm',
    result: {
      tool_name: 'masc_broadcast',
      result: {
        ok: status === 'ok', request_id: 'wmsg-1', seq: 42, from_agent: 'operator', content: message,
        workspace_only: false, fanout_state: 'finished', mention,
        mention_delivery: reason === undefined ? { kind } : { kind, reason },
      },
    },
  }
}

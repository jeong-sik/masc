(** Private worker control protocol. The host obtains credential admission
    before [call], which owns serialization of each individual RPC and
    checks the local guard under its mutex, before the first write. [files]
    travel in the caller's context only: a [Direct] tool never has any, since
    {!Lane_addon_worker_protocol.initialize} refuses one that marks them. *)
val run : invocation:Lane_addon_types.tool_invocation ->
  authorize:Lane_addon_call_context.mediation option ->
  principal:Lane_addon_call_context.principal -> model:string option -> files:Lane_addon_call_context.sent_files ->
  name:string -> arguments:Yojson.Safe.t ->
  call:(check:Lane_addon_call_context.dispatch_check option ->
        name:string -> arguments:Yojson.Safe.t ->
        (Mcp_protocol.Mcp_types.tool_result, Lane_addon_call_context.invocation_error) result) ->
  (Mcp_protocol.Mcp_types.tool_result, Lane_addon_call_context.invocation_error) result

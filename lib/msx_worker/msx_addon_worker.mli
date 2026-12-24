(** Worker protocol only. It does not initialize MASC, resolve Keepers or publish
    Board events. The containing process must install its activity observer. *)
val create :
  base_path:string ->
  max_reply_bytes:int ->
  slot_cap:Machine_checkpoint.slot_cap ->
  unit ->
  Mcp_protocol_eio.Server.t
(** [max_reply_bytes] is the host's limit on one reply line, the package's
    [resources.max_reply_bytes]. An observation keeps the newest samples of
    its sound that fit under it, so the screen still arrives. A later
    observation of the same change mark sends the same clip; when the rest of
    its reply grew (the time), it sends the newest part of that
    clip instead, ending at the same sample. Samples older than any reply
    could carry are not kept while they wait ({!Msx_lane.install_sound_keep}).

    [slot_cap] is the most slots [masc_msx_save] keeps, the package
    command's [--max-saved-slots]. A save under a new name past it is
    refused; [masc_msx_delete] makes room ({!Msx_lane.save}). *)

val contain :
  tool:Msx_tool.t -> start_time:Tool_timing.started -> (unit -> Mcp_protocol.Mcp_types.tool_result) ->
  Mcp_protocol.Mcp_types.tool_result
(** The worker's exception boundary, applied to every machine call. An
    exception raised by the call becomes a runtime failure. Its effect is
    unknown, unless the tool only reads ({!Msx_tool.reads_only}) and so had
    none. The process and its machine survive. Cancellation is re-raised. *)

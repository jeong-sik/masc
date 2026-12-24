(** Standalone DOS worker. The host owns identity, credential admission and
    Board publication; this process owns machine state and tool execution. *)
val create :
  ?capture_sound:bool ->
  base_path:string ->
  max_reply_bytes:int ->
  slot_cap:Machine_checkpoint.slot_cap ->
  unit ->
  Mcp_protocol_eio.Server.t
(** Builds the worker over [base_path]. With no machine loaded, it first
    resumes the autosave with the controller free when the autosave holds the
    machine that was running ({!Dos_lane.resume_autosave},
    {!Dos_lane.resume_mark_path}). Otherwise, or when the autosave does not
    restore, it starts with no machine and keeps serving; a failed restore is
    named in every no-machine answer.

    [capture_sound] defaults to [true]. When [false], the worker installs
    {!Dos_lane.install_sound_keep} [(Some 0)] so waiting PCM samples are
    discarded without buffering, skips {!Dos_lane.live_with_sound} and WAV
    encoding, and emits {!Machine_observation_packet.Sound.off} (no
    [lane-wav:] artifact).

    [max_reply_bytes] is the host's limit on one reply line, the package's
    [resources.max_reply_bytes]. An observation keeps the newest samples of
    its sound that fit under it, so the screen still arrives. A later
    observation of the same change mark sends the same clip; when the rest of
    its reply grew (the time, the holder, the activity), it sends the newest
    part of that clip instead, ending at the same sample. Samples older than
    any reply could carry are not kept while they wait
    ({!Dos_lane.install_sound_keep}).

    [slot_cap] is the most named slots [masc_dos_save] keeps, the package
    command's [--max-saved-slots]. A save under a new name past it is
    refused; [masc_dos_delete] makes room ({!Dos_lane.save}). *)

val contained :
  tool_name:string ->
  can:Machine_controller_contract.call_effect ->
  (unit -> (Mcp_protocol.Mcp_types.tool_result, string) result) ->
  (Mcp_protocol.Mcp_types.tool_result, string) result
(** Runs a tool handler and turns an exception it raises into an error result
    with [Runtime_failure], the exception and its backtrace in the structured
    content. [can] is what the handler can change: a call that only reads is
    told as [Proven_pre_effect], any other as [Effect_outcome_unknown]
    ({!Machine_pad_laws.ending_of}). [Eio.Cancel.Cancelled] is re-raised.
    Every tool [create] registers with a handler goes through it. *)

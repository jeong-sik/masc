val snapshot : config:Workspace.config -> keeper_name:string ->
  Lane_addon_exports.export_snapshot

val may_use_mac_apps : base_path:string -> keeper_name:string -> bool
(** Whether the Keeper's file says [\[keeper.tools\] mac_apps = true] now. A
    file that cannot be read lets it use none. The server gives this to
    {!Lane_addon_instance.install_mac_apps_switch}. *)

val withheld_skill_sources : config:Workspace.config -> keeper_name:string -> string list
(** {!Lane_addon_exports.withheld_skill_sources} for this Keeper. *)

val still_starting : config:Workspace.config -> keeper_name:string -> bool
(** {!Lane_addon_configuration_pass.still_starting} for what this Keeper reads. A turn
    keeps the tools it opened with, so one that opens now lacks theirs. *)

val wait_before_turn :
  config:Workspace.config -> keeper_name:string -> Keeper_lane_start.t -> float option
(** [Some seconds] asks the caller to check again after that long. Both the
    heartbeat and a direct request consult the same start of this lane. *)

val data_of_worker_result : Mcp_protocol.Mcp_types.tool_result -> Yojson.Safe.t
(** The worker's reply as the call's [data]: the reply's JSON with each image
    or audio block cut to its type, MIME type and base64 length. On a
    successful reply the bytes stay in the call's [content_blocks], so a model
    still reads them once. A failed result has no [content_blocks], so the
    bytes of an image in an error reply reach no model; the DOS and MSX
    workers attach images to successful replies only. A text block without
    annotations that is the serialization of [structuredContent]
    ({!Keeper_mcp_content.restates_structured}) is left out, because the
    value is already there. Other text blocks, [structuredContent],
    [isError] and [_meta] are unchanged. A file is stored before this
    ({!call}), so what is left of it here is texts. *)

val call :
  config:Workspace.config -> keeper_name:string ->
  export:Lane_addon_tool_export.t -> arguments:Yojson.Safe.t -> Keeper_tool_execution.t
(** Call the tool and return its reply for the Keeper.

    A file in the reply, an embedded resource with a [blob], goes to the blob
    store and its base64 to no reader. In its place the reply has one text
    with its URI, declared type and size, and one that is exactly its
    [masc:blob] marker, whose sha256 [keeper_artifact_transfer] takes. The
    result retains the blob. A blob that is not canonical padded base64, is
    larger than {!Tool_blob_store.max_served_bytes} or could not be written is
    not stored, and one text names it and says why. Either way the reply stays
    the success or failure the worker said it is. *)

val call_admitted :
  model:string option -> config:Workspace.config -> keeper_name:string -> surface:Keeper_capability_surface.t ->
  export:Lane_addon_tool_export.t -> arguments:Yojson.Safe.t -> Keeper_tool_execution.t
(** A pre-dispatch refusal may discover a compatible, explicitly enrolled
    replacement. Both the call and the check must be on the frozen surface.
    An unconfirmed mutation is never forwarded to the new worker.
    If the same installation and package now serve the name from a
    different worker and no such check or read is allowed, the refusal
    explains that a new turn is needed to see the current tools.
    [model] is what the attempt that makes the call asked its runtime for. *)

val call_machine :
  model:string option -> config:Workspace.config -> keeper_name:string -> surface:Keeper_capability_surface.t ->
  served:Machine_tools.served -> arguments:Yojson.Safe.t -> Keeper_tool_execution.t
(** {!call_admitted} on the worker tool of the machine the arguments name.
    Arguments that name no machine this Keeper reaches, or that the machine
    does not take, are refused before anything is sent. The reply carries the
    name the model called. *)

val explain :
  config:Workspace.config -> keeper_name:string -> export:Lane_addon_tool_export.t -> arguments:Yojson.Safe.t ->
  (Lane_addon_call_context.explained, string) result
(** What this call stands for, for whoever approves it. The call is not made. A
    worker that does not say leaves the arguments as they are. [Error] says why
    the call cannot be made: nobody is asked about it. *)

val call_checked_webhook :
  route:Lane_addon_tool_export.webhook_route ->
  recheck:Lane_addon_call_context.dispatch_check ->
  config:Workspace.config -> keeper_name:string -> surface:Keeper_capability_surface.t ->
  export:Lane_addon_tool_export.t -> arguments:Yojson.Safe.t ->
  (Keeper_tool_execution.t, Lane_addon_exports.tool_call_error) result
(** Checked calls stay on the exact worker selected by the frozen
    surface. No replacement may inherit a pending dispatch guard. *)

val install_success_observer :
  (config:Workspace.config -> keeper_name:string -> tool_name:string -> Yojson.Safe.t ->
   Tool_dispatch.observer_id option) ->
  unit
(** Runs after a host-admitted Keeper tool returns successful structured content.
    Return the registration that handled this success, or [None] to let the
    ordinary dispatch observers handle it. *)

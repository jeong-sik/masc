(** Read pixels into the calling model without a vision provider sub-call.
    Paths use the ordinary Keeper sandbox boundary. An artifact handle
    ([att_<sha256>] or the 64-hex SHA-256) resolves in that Keeper's verified
    image store first, then in the Agent Core media store of its BasePath
    ({!Keeper_vision_tool.load_history_media}), which holds the images of the
    Keeper history by that SHA-256. That store has no per-Keeper read rule,
    like {!Keeper_artifact_read} over the same blob store. A picture kept only
    as evidence of a Lane observation is read by [instance_id], [seq] and
    [evidence_uri] together ({!Lane_addon_snapshot.read_retained_image}), judged
    as this Keeper's turn. Every successful read keeps its bytes as a durable
    attachment, which any Keeper that knows the SHA-256 can read: the instance's
    read visibility governs this read, not the copy. The model-facing
    transport owns image capability admission for its materialized runtime
    snapshot. *)
val handle :
  ?turn_sandbox_factory:Keeper_sandbox_factory.t ->
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  args:Yojson.Safe.t ->
  unit ->
  Keeper_tool_execution.t

val admission_hook : accepts_image_input:bool -> Agent_core.Hooks.hook
(** Reject before execution on a text-only attempt. The caller captures the
    selected runtime's capability once; the hook also covers deferred loading. *)

(** The three group check tools: start, status and cancel (RFC
    a-production-template-brings-qualified-desks-and-typed-checks, D3).

    Start is for a member of a group that defines the named check. It reads
    the listed [artifact:] files where the calling Keeper's files are (its
    host folder, or its remote box), packs them into [deliverable.tar] and
    starts the run. Status and cancel are for the Keeper that started the run,
    also after it left the group. None of the three depends on the Keeper's
    sandbox profile. *)

val handle :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  continuation_channel:Keeper_continuation_channel.t option ->
  name:string ->
  args:Yojson.Safe.t ->
  Keeper_tool_execution.t
(** Run the named tool with this server's check run service and root switch.
    A server without them refuses every call. *)

val run :
  Keeper_check_run_service.t ->
  sw:Eio.Switch.t ->
  config:Workspace.config ->
  keeper:string ->
  continuation_channel:Keeper_continuation_channel.t option ->
  name:string ->
  args:Yojson.Safe.t ->
  Keeper_tool_execution.t
(** {!handle} with the service and the switch given. [sw] must outlive the
    calling turn ({!Keeper_check_run_service.start}). *)

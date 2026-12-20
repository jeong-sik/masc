(** Keeper_turn_up — keeper start/reconfigure handler.

    Orchestrates the [masc_keeper_up] tool by delegating to
    [Keeper_turn_up_args] (parse/validate), [Keeper_turn_up_create]
    (new keeper), and [Keeper_turn_up_update] (existing keeper). *)

type tool_result = Keeper_types_profile.tool_result

(** Handle the [masc_keeper_up] MCP tool call: parse args, look up the
    existing Keeper metadata, and dispatch to create or update. Both paths
    reject a manifest change since parsing and check the full configuration
    revision again at commit. [create_only] refuses an existing manifest or
    existing metadata before either path runs. *)
val handle_keeper_up :
  ?judged_keeper:Keeper_id.Keeper_name.t ->
  _ Keeper_types_profile.context ->
  Yojson.Safe.t ->
  tool_result

module For_testing : sig
  val handle_with_preflight :
    docker_preflight:(image:string -> timeout_sec:float -> unit -> Keeper_sandbox_runtime.docker_preflight option) ->
    _ Keeper_types_profile.context -> Yojson.Safe.t -> tool_result
  (** Exercise the production handler with a deterministic change during
      preflight, after manifest parsing and before revision observation. *)
end

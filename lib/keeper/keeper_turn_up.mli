(** Keeper_turn_up — keeper start/reconfigure handler.

    Orchestrates the [masc_keeper_up] tool by delegating to
    [Keeper_turn_up_args] (parse/validate), [Keeper_turn_up_create]
    (new keeper), and [Keeper_turn_up_update] (existing keeper). *)

type tool_result = Keeper_types_profile.tool_result

(** The HTTP handler needs the same admission control before it can record
    an operator owner. A repeated field is ambiguous even when one is false. *)
val create_only_requested : Yojson.Safe.t -> (bool, string) result

(** Any snapshot precludes a new Keeper. Check the path without creating
    its directory or decoding the contents. Callers check access first. *)
val snapshot_occupies_name : Workspace.config -> string -> (bool, string) result

val name_conflict_code : string
val name_conflict : unit -> tool_result
(** The same refusal before operator registration and at final admission.
    No declaration was applied by the rejected request. *)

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

val start_declaration :
  _ Keeper_types_profile.context -> name:string -> sha256:string -> tool_result
(** Materialize the exact declaration the server just saved. Never reconfigure
    an existing Keeper or write a replacement for a missing declaration. *)

module For_testing : sig
  val handle_with_preflight :
    docker_preflight:(image:string -> timeout_sec:float -> unit -> Keeper_sandbox_runtime.docker_preflight option) ->
    _ Keeper_types_profile.context -> Yojson.Safe.t -> tool_result
  (** Exercise the production handler with a deterministic change during
      preflight, after manifest parsing and before revision observation. *)
end

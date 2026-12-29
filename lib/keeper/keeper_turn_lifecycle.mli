(** Keeper lifecycle tools submit durable, non-blocking shutdown operations. *)

type tool_result = Keeper_types_profile.tool_result

val accepted_field : string
(** Field of a [handle_keeper_down] answer that took a shutdown operation, new
    or already running. *)

val already_absent_field : string
(** Field of a [handle_keeper_down] answer for a name with no lane and no
    metadata. *)

val operation_json : accepted:bool -> Keeper_shutdown_types.t -> Yojson.Safe.t
(** The acknowledgement of a submitted or already fenced shutdown. *)

val active_operation :
  config:Workspace.config -> string -> (Keeper_shutdown_types.t option, string) result
(** The durable shutdown currently fencing a launch, including a shutdown
    whose worker has outlived the registry entry. *)

val handle_keeper_down :
  ?judged_keeper:Keeper_id.Keeper_name.t ->
  _ Keeper_types_profile.context ->
  Yojson.Safe.t ->
  tool_result

val register_remove_pending_confirms_by_target :
  (Workspace.config ->
   target_type:Operator_action_constants.target_type ->
   target_id:string option ->
   (int, string) result) ->
  unit

module For_testing : sig
  val remove_pending_confirms_by_target :
    config:Workspace.config ->
    target_type:Operator_action_constants.target_type ->
    target_id:string option ->
    (int, string) result

  val reset_remove_pending_confirms_by_target : unit -> unit
end

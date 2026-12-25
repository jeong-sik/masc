(** Pending board-event collection for the keeper heartbeat loop. *)

val collect_keepalive_board_events :
  ctx:'a Keeper_types_profile.context ->
  meta_current:Keeper_meta_contract.keeper_meta ->
  unit
(** Queue the keeper's new board events, which advances its cursor. A paused
    Keeper queues none and its cursor stays. *)

val fleet_health_json :
  base_path:string -> keeper_names:string list -> Yojson.Safe.t
(** Fleet health for recent board-event collection failures. A failure means
    the reactive board scanner queued nothing more because collection raised;
    the next successful collection for that keeper clears the failure. *)

module For_testing : sig
  val reset : unit -> unit

  val record_collection_failure :
    base_path:string -> keeper_name:string -> message:string -> unit

  val clear_collection_failure :
    base_path:string -> keeper_name:string -> unit
end

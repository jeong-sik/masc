(** Compact runtime-trust rows of the operator snapshot. *)

val fleet_readers :
  profile_snapshot:Keeper_types_profile.keeper_profile_snapshot ->
  config:Workspace.config ->
  (meta:Keeper_meta_contract.keeper_meta -> Yojson.Safe.t) *
  (keeper_name:string -> Keeper_status_bridge.approval_queue_attention)
(** {!Keeper_runtime_trust_snapshot.fleet_readers} with each trust cut to the
    fields a snapshot row carries. A trust that could not be read is logged
    and reads as [`Null]. *)

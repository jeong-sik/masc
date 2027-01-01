(** Distinguish a worker request from the observation it may produce, and
    a preserved bundle from the delivery that may follow it. *)
type delivery =
  | Preserve_only
  | Keeper_accepted of string
  | Keeper_deferred of string
  | Broadcast_committed
  | Delivery_failed
  | Delivery_pending_commit
  | Delivery_outcome_unknown
  | Delivery_unconfirmed

type receipt =
  | Attached of string
  | Observation_requested of string
  | Resources_retained of string
  | Already_released of string
  | Evidence_stored of { count : int; delivery : delivery }

val decode_attach :
  manifest_path:string -> expected_execution_revision:string option ->
  run_id:string -> binding:Yojson.Safe.t -> Yojson.Safe.t -> (receipt, string) result

val decode_observe : instance_id:string -> Yojson.Safe.t -> (receipt, string) result
val decode_retain : instance_id:string -> Yojson.Safe.t -> (receipt, string) result

val detach_declaration : instance_id:string -> Yojson.Safe.t -> (Yojson.Safe.t, string) result
(** Check the addressed instance, the terminal phase and the lifecycle release.
    The declaration alone cannot establish that the worker stopped. *)

val decode_evidence :
  instance_id:string -> row_ids:string list -> keeper_name:string option ->
  broadcast:bool -> request_id:string option -> Yojson.Safe.t -> (receipt, string) result

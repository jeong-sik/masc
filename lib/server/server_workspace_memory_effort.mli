(** An owner's bounded record of what its walks cost in waits and calls.
    No text, identities or event log. No decisions depend on these counts. *)

type t
val empty : t

type operation = Search | Classify
type receipt =
  | Dispatched
  | Wait_ended of Exact_lane_walk.wait_end * float
      (** Elapsed milliseconds for one offer, irrespective of queue count. *)

val record : t -> operation -> receipt -> t
val reuse_search : t -> t
(** Once per validated plan actually used for a fresh retrieval. *)

val reject_search : t -> Workspace_memory_search_plan.violation -> t
(** Once per JSON search answer refused by the host reader, even if
    another candidate succeeds. Independent of pass withdrawals. *)

type withdrawal =
  | Read_scope_changed
  | Pass_retired
  | Lane_changed
  | Input_committed of Workspace_memory_inputs.losses

val withdraw : t -> withdrawal -> t
(** Count each retired pass once. Distinct input checks may overlap. *)

val withdrawal_json : withdrawal -> Yojson.Safe.t
val to_json : since:string -> t -> Yojson.Safe.t

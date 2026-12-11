(** Work committed by the Task authority before routing or receiver I/O. *)
type cable_visit = Patchbay_causes.cable_visit = { patch_id : string; cable_id : string; recipient : string }
type causal_root = Patchbay_causes.causal_root = { root_event_id : string; revision_digest : string; visits : cable_visit list }
val roots_to_yojson : causal_root list -> Yojson.Safe.t
val roots_of_yojson : Yojson.Safe.t -> (causal_root list, string) result

type work = Submitted | Completed
type intent = {
  event_id : string;
  observed_at : float;
  task_id : string;
  work : work;
  actor : string option;
  owner : string option;
  goal_ids : string list;
  revision_digest : string;
  causes : causal_root list;
  turn_ref : string option;
}
type committed = private { sequence : int; input : intent; changed : bool }
type t
val empty : t
val record : sequence:int -> intent -> t -> t * committed
val head : t -> committed option
val acknowledge : committed -> t -> t
val committed_to_yojson : committed -> Yojson.Safe.t
val of_yojson : Yojson.Safe.t -> (t, string) result
val to_yojson : t -> Yojson.Safe.t
val pp : Format.formatter -> t -> unit

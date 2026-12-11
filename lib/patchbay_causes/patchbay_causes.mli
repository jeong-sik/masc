(** The immutable input occurrence and exact cable recipients it traversed. *)
type cable_visit = { patch_id : string; cable_id : string; recipient : string } [@@deriving yojson, show]
type causal_root = { root_event_id : string; revision_digest : string; visits : cable_visit list } [@@deriving yojson, show]

val valid_root : causal_root -> bool
val roots_to_yojson : causal_root list -> Yojson.Safe.t
val roots_of_yojson : Yojson.Safe.t -> (causal_root list, string) result

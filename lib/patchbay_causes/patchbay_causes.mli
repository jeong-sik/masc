(** The immutable input occurrence and exact cable recipients it traversed. *)

(** A successful wake visits the chosen Keeper. A stall visits the
    blocked destination's output, independently of any Keeper turn. *)
type visit_recipient = Keeper_visit of string | Stall_visit of string [@@deriving show]
type cable_visit = { patch_id : string; cable_id : string; recipient : visit_recipient } [@@deriving yojson, show]
type causal_root = { root_event_id : string; revision_digest : string; visits : cable_visit list } [@@deriving yojson, show]

val valid_root : causal_root -> bool

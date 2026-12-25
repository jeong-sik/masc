(** The immutable input occurrence and exact cable recipients it traversed. *)

(** A successful wake visits the chosen Keeper. A stall visits the
    blocked destination's output, independently of any Keeper turn. *)
type visit_recipient = Keeper_visit of string | Stall_visit of string [@@deriving show]
type cable_visit = { patch_id : string; cable_id : string; recipient : visit_recipient } [@@deriving yojson, show]
type causal_root = { root_event_id : string; revision_digest : string; visits : cable_visit list } [@@deriving yojson, show]

val valid_root : causal_root -> bool
val roots_to_yojson : causal_root list -> Yojson.Safe.t
val roots_of_yojson : Yojson.Safe.t -> (causal_root list, string) result
val merge_causal_roots : causal_root list -> causal_root list
val derived_output_causes : parents:causal_root list -> event_id:string -> revision_digest:string -> causal_root list
(** Keep every input occurrence with its own visits. A new derived occurrence
    inherits the union of their cable visits. An input that has yet to reach a
    recipient still makes that cable eligible. *)

module Measurement : sig
  type resolution = Recorded | Aborted
  type t = {
    measurement_id : string;
    goal_id : string;
    keeper : string;
    turn : Shared_types.Turn_ref.t;
    revision : Agent_core_sha256.t;
    prior_roots : causal_root list;
    store_revision : int;
  }
  val to_yojson : t -> Yojson.Safe.t
  val of_yojson : Yojson.Safe.t -> (t, string) result
end

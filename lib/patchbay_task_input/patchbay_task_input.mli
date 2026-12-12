(** Work committed by the Task authority before routing or receiver I/O. *)

module Revision = Revision
module Action = Shared_types.Task_action

type visit_recipient = Patchbay_causes.visit_recipient = Keeper_visit of string | Stall_visit of string
type cable_visit = Patchbay_causes.cable_visit = { patch_id : string; cable_id : string; recipient : visit_recipient }
type causal_root = Patchbay_causes.causal_root = { root_event_id : string; revision_digest : string; visits : cable_visit list }
val roots_to_yojson : causal_root list -> Yojson.Safe.t
val roots_of_yojson : Yojson.Safe.t -> (causal_root list, string) result

type work = Submitted | Completed | Claimed | Started | Cancelled | Released
val move : Action.t -> work
val action : work -> Action.t
type intent = {
  event_id : string;
  observed_at : float;
  task_id : string;
  work : work;
  actor : string option;
  owner : string option;
  goal_ids : string list;
  revision_digest : string;
  canonical_details : string option;
  (** Present for newly committed moves. A row written before private Task
      custody was introduced has no captured source details. *)
  causes : causal_root list;
  turn_ref : string option;
}
type evidence = private { occurrence : string; task : string; action : Action.t; revision : string; details : string }
val capture : occurrence:string -> task:string -> action:Action.t -> revision:string ->
  details:Yojson.Safe.t -> (evidence, string) result
val evidence : intent -> (evidence option, string) result
val evidence_to_yojson : evidence -> Yojson.Safe.t
val evidence_of_yojson : Yojson.Safe.t -> (evidence, string) result
val contents : evidence -> Yojson.Safe.t

type committed = private { sequence : int; input : intent; changed : bool }
type t
val empty : t
val record : sequence:int -> intent -> t -> t * committed
(** The backlog revision is the lower bound. Several observations in one
    primary commit (claim then start) each get their own ordered sequence. *)

val head : t -> committed option
val acknowledge : committed -> t -> t
val committed_to_yojson : committed -> Yojson.Safe.t
val of_yojson : Yojson.Safe.t -> (t, string) result
val to_yojson : t -> Yojson.Safe.t
val public_to_yojson : t -> Yojson.Safe.t option
val pp : Format.formatter -> t -> unit

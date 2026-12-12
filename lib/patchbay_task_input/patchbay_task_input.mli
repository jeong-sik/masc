(** Work committed by the Task authority before routing or receiver I/O. *)

module Revision = Revision
module Action = Shared_types.Task_action

type visit_recipient = Patchbay_causes.visit_recipient = Keeper_visit of string | Stall_visit of string
type cable_visit = Patchbay_causes.cable_visit = { patch_id : string; cable_id : string; recipient : visit_recipient }
type causal_root = Patchbay_causes.causal_root = { root_event_id : string; revision_digest : string; visits : cable_visit list }
val roots_to_yojson : causal_root list -> Yojson.Safe.t
val roots_of_yojson : Yojson.Safe.t -> (causal_root list, string) result

type work =
  | Submitted | Completed | Claimed | Started | Cancelled | Released
  | Created
  | Approved of string
  | Rejected of string
(** Verdict payloads name the producer. The actor is the deciding authority,
    and both the event ID and Task revision are the verification ID. *)

val move : Action.t -> work
val action : work -> Action.t option
(** Only a Task transition has an agent action. *)

type links = Known of string list | Awaiting_index
(** [Known []] means authoritatively unlinked. [Awaiting_index] retains the
    obligation until the primary link registry can be read. *)

type intent = {
  event_id : string;
  observed_at : float;
  task_id : string;
  work : work;
  actor : string option;
  owner : string option;
  goal_ids : links;
  revision_digest : string;
  canonical_details : string option;
  (** Private source content, omitted from public projections. *)
  causes : causal_root list;
  turn_ref : string option;
}
type evidence = private { occurrence : string; task : string; work : work; revision : string; details : string }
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
    primary commit (claim then start) each get their own ordered sequence.
    A creation acknowledged ahead of those moves cannot release its number. *)

val has_pending_links : t -> task_id:string -> bool
val resolve_links : t -> task_id:string -> goal_ids:string list -> t
(** Bind only sources still waiting for this Task's authoritative links. *)

val freeze_pending_links : t -> lookup:(task_id:string -> string list option) -> t option
(** Apply one authoritative registry snapshot to every affected waiting row.
    [None] from [lookup] leaves that Task alone. No changes yield [None]. *)

val head : t -> committed option
val independent_creation : t -> committed option
(** The earliest creation, provided no earlier fact names the same Task. *)

val acknowledge : committed -> t -> t
(** Acknowledge the exact head, or the first independent creation when
    the head is waiting on its Goal links. All other rows stay pending. *)

val committed_to_yojson : committed -> Yojson.Safe.t
val of_yojson : Yojson.Safe.t -> (t, string) result
val to_yojson : t -> Yojson.Safe.t
val public_to_yojson : t -> Yojson.Safe.t option
val pp : Format.formatter -> t -> unit

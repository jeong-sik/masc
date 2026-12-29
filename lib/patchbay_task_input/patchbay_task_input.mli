(** Work committed by the Task authority before routing or receiver I/O. *)

module Revision = Revision
module Action = Shared_types.Task_action

type visit_recipient = Patchbay_causes.visit_recipient = Keeper_visit of string | Stall_visit of string
type cable_visit = Patchbay_causes.cable_visit = { patch_id : string; cable_id : string; recipient : visit_recipient }
type causal_root = Patchbay_causes.causal_root = { root_event_id : string; revision_digest : string; visits : cable_visit list }

(** How a Task rejection's flaws compare with the Task's earlier rejections
    that named flaws (RFC
    a-production-template-brings-qualified-desks-and-typed-checks D5). The
    verdict's commit computes it once, for the row it appends to the Task. *)
module Flaw_progress : sig
  type t =
    | First  (** No earlier rejection was the baseline. *)
    | Shrunk  (** The ids are a proper subset of the baseline's. *)
    | Not_shrinking  (** Neither: the rejection rings [verdict_stopped]. *)

  val to_string : t -> string
  (** ["first"], ["shrunk"] or ["not_shrinking"]. *)

  val of_string : string -> t option
  val all : t list
end

type work =
  | Submitted | Completed | Claimed | Started | Cancelled | Released
  | Created
  | Approved of string
  | Rejected of string  (** A rejection that named no flaws. *)
  | Rejected_with_flaws of { producer : string; progress : Flaw_progress.t }
(** Verdict payloads name the producer. The actor is the deciding authority,
    and both the event ID and Task revision are the verification ID. A
    rejection that named flaws carries their progress, and its source names
    it under {!flaw_progress_key}. *)

val flaw_progress_key : string

val move : Action.t -> work
val action : work -> Action.t option
(** Only a Task transition has an agent action. *)

type links = Known of string list | Awaiting_index
(** [Known []] means authoritatively unlinked. [Awaiting_index] retains the
    obligation until the primary link registry can be read. *)

type verification_history = { recorded_at : float; entry : Yojson.Safe.t }
(** A Task ledger row protected by the same commit as the verification. *)

type intent = {
  event_id : string;
  observed_at : float;
  task_id : string;
  work : work;
  actor : string option;
  owner : string option;
  goal_ids : links;
  revision_digest : string;
  submission_verification_id : string option;
  (** The verification opened by this submission. Older rows have [None].
      This identity is independent of the semantic revision digest. *)
  verification_history : verification_history option;
  (** The private ledger row, replayed before acknowledging the source. *)
  canonical_details : string option;
  (** Private source content, omitted from public projections. *)
  causes : causal_root list;
  turn_ref : string option;
}

val verification_id : intent -> string option

type evidence = private { occurrence : string; task : string; work : work; revision : string; details : string }
val evidence : intent -> (evidence option, string) result

type committed = private { sequence : int; input : intent; changed : bool }

type rejection = private {
  rejected_task : string;
  verification_id : string;
  reason : string;
}

val rejection : committed -> (rejection option, string) result
(** The reason published on the Task transition, bound to its verification.
    Only rejections have one. An inconsistent verdict source returns [Error].
    The evaluator's reads remain private to the source. *)

type t
val empty : t
val record : sequence:int -> intent -> t -> t * committed
(** The backlog revision is the lower bound. Several observations in one
    primary commit (claim then start) each get their own ordered sequence. *)

val has_pending_links : t -> task_id:string -> bool
val resolve_links : t -> task_id:string -> goal_ids:string list -> t
(** Bind only sources still waiting for this Task's authoritative links. *)

val freeze_pending_links : t -> lookup:(task_id:string -> string list option) -> t option
(** Apply one authoritative registry snapshot to every affected waiting row.
    [None] from [lookup] leaves that Task alone. No changes yield [None]. *)

val head : t -> committed option
val pending : t -> committed list

val acknowledge : committed -> t -> t
(** Removes the exact accepted row. Rows of another Task may settle while
    one Task is waiting for its verification ledger. *)

val committed_to_yojson : committed -> Yojson.Safe.t
val of_yojson : Yojson.Safe.t -> (t, string) result
val to_yojson : t -> Yojson.Safe.t
val public_to_yojson : t -> Yojson.Safe.t option
val pp : Format.formatter -> t -> unit

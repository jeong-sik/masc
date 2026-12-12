(** The operator's view of one Keeper's personal Memory, and the retraction it
    sends.

    The rows are private. They live only in {!view}: {!close} and opening
    another view drop them. What outlives a view is the [plan_id] of each
    retraction still unanswered and the minimum revision of any Keeper
    whose retraction was durable but whose snapshot was behind. No
    account, fact, or reason is retained after closing.

    A confirmation starts only on a loaded list, and every way out of that
    list withdraws it, so a fact chosen from one list is never sent against
    another. It also starts only while no retraction waits for its answer:
    an answer reads the list again, and one arriving during a confirmation
    would drop it while the reason is typed. *)

open Masc_tui_core
open Masc_tui_protocol

type listing =
  | Awaiting_recovery of Wire_personal_memory.recovery
  | Reading
  | Not_sent of Rbac.deny_reason
      (** This session may not read the route, so nothing was asked. *)
  | Failed of Wire_personal_memory.read_failure
  | Loaded of Wire_personal_memory.inventory

type confirmation = {
  fact : Wire_personal_memory.fact;  (** The row the operator chose. *)
  reason_input : string;
}

type retraction =
  | Idle
  | Confirming of confirmation
  | Withdrawn
      (** A confirmation was dropped without being sent: the list was read
          again, or the keyboard left it. *)
  | Sending of Wire_personal_memory.retraction_request
  | Answered of {
      memory_id : string;
      outcome : Wire_personal_memory.retraction_outcome;
    }

type view = {
  keeper : string;
  generation : int;
  listing : listing;
  cursor : string option;  (** The chosen row's [memory_id]. *)
  retraction : retraction;
}

type t

val empty : t
val view : t -> view option

val close : t -> t
(** Drop the view and every row in it. *)

val open_reading : keeper:string -> t -> t * int
(** A new view that waits for the read of the returned generation. *)

val open_not_sent : keeper:string -> Rbac.deny_reason -> t -> t

val read_again : t -> (t * string * int) option
(** The open view drops its rows and waits for a new read: the result carries
    its Keeper and the new generation. *)

val observe :
  keeper:string ->
  generation:int ->
  (Wire_personal_memory.inventory, Wire_personal_memory.read_failure) result ->
  t ->
  t
(** Applies only to the view that waits for this generation. *)

val selection_index : view -> int option
val selected : view -> Wire_personal_memory.fact option

val move :
  direction:Masc_tui_keymap.Keymap.move_dir -> page_rows:int -> t -> t
(** A chosen row that left the list stays chosen, and nothing is selected,
    until the operator moves. *)

val begin_confirmation : t -> t
(** Confirm the selected row. Nothing changes while {!has_unanswered}. *)

val cancel_confirmation : t -> t
(** The operator takes the confirmation back. *)

val withdraw_confirmation : t -> t
(** Something else ends the confirmation. Its reason is dropped and the view
    says nothing was sent. *)

val append_reason : string -> t -> t
val backspace_reason : t -> t
val clear_reason : t -> t

val send :
  plan_id:string -> t -> (t * Wire_personal_memory.retraction_request) option
(** [None] unless a confirmation has a non-blank reason. *)

val answer :
  Wire_personal_memory.retraction_request ->
  Wire_personal_memory.retraction_outcome ->
  t ->
  t
(** Forget the request's [plan_id]. The open view shows the outcome only when
    it is the view that sent it. *)

val rereads_after : Wire_personal_memory.retraction_outcome -> bool
(** Whether to request an automatic refresh. A recovery receipt needs
    operator attention before another read. *)

type read_back =
  | Still_listed
  | No_longer_listed
  | Not_read

val read_back : memory_id:string -> view -> read_back

val holds_rows : t -> bool

val has_unanswered : t -> bool
(** A retraction was sent and its answer has not arrived, in this view or in
    one closed since. *)

val forget_unanswered : t -> t

(** Revision requirements are private to a workspace and session. *)
val forget_recovery : t -> t

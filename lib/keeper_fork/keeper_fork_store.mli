(** Blocking transaction boundary. Call through the service's I/O executor.
    One database for the workspace. Every decision reads the authoritative
    row, checks the observed version and commits under BEGIN IMMEDIATE. *)
module Fork = Keeper_fork
module Laws = Keeper_fork_laws

type t
type error =
  | Invalid of string
  | Unavailable of string
  | Corrupt of string
  | Input_conflict
  | Stale_revision
  | Invalid_transition
  | Receipt_mismatch

val database_filename : string
(** ["keeper-forks.sqlite3"], directly under the workspace runtime directory. *)
val describe : error -> string
val exists : directory:string -> (bool, error) result
(** Detect a journal to recover without creating files for an unused workspace. *)

val open_store : directory:string -> (t, error) result
(** Creates the private database under the existing workspace runtime
    directory. An open handle refuses a replaced file. *)

val maintain : t -> ?pages:int -> unit -> (unit, error) result
(** Run bounded, non-destructive SQLite maintenance outside any explicit
    transaction: [PRAGMA incremental_vacuum(<max 1 pages>)],
    [PRAGMA wal_checkpoint(PASSIVE)], and [PRAGMA optimize]. Never deletes
    fork tickets or events. Lock contention returns [Error (Unavailable _)];
    callers treat maintenance as best-effort. *)

type claims = private { first : float; last : float; count : int; returned : float option }
(** [returned] is the last reservation's release back to Waiting. It
    remains visible through cancellation and clears on the next claim. *)

type row = private
  { database : t
  ; id : string
  ; ticket : int64
  ; admission_digest : string
  ; input : Fork.input
  ; created : float
  ; revision : int64
  ; phase : Fork.phase
  ; claims : claims option
  ; settled : (int64 * float) option
  ; joined : float option
  ; last_delivery_failure : (float * string) option
  ; resolution : string option
  }

type admission = Created of row | Existing of row
val submit : t -> now:float -> Fork.input -> (admission, error) result
val get : t -> keeper:string -> id:string -> (row option, error) result
(** None for an absent occurrence or another Keeper's occurrence. *)
val dialogue_record :
  t option -> directory:string -> keeper:string -> operation:string -> (row option, error) result
(** Read a prior native event even when this process has no supervisor. *)

val panel_claimed :
  t option -> directory:string -> keeper:string -> event:string -> (bool, error) result
(** Read even when no supervisor is installed. Never creates a database.
    A settled source stays claimed across Keeper and server restarts. *)

val open_panels : t option -> directory:string -> (string list, error) result
(** The webhook event of each panel among {!pending}. The panel reads its
    invitation from that webhook until it is settled. Read as
    {!panel_claimed} is. *)

val owners : t -> (string list, error) result
val pending_for : t -> keeper:string -> (row list, error) result
(** Read a single scheduling partition. Both active indexes must agree with
    the input and journal, including the row's current revision. *)

val pending : t -> (row list, error) result
(** Unfinished rows and unresolved effects, in ticket order. *)
val previous_proposal :
  row -> position:int64 -> same_route:(Yojson.Safe.t option -> (bool, string) result) ->
  (row option, error) result
(** Replay at most one candidate, selected by owner, lifetime, parent,
    original route and earlier settlement. Check the decoded audience,
    settlement clock and result kind before disclosure. *)

val history : t -> keeper:string -> before:int64 option -> limit:int -> (row list, error) result
(** Newest tickets first. [before] is an exclusive ticket cursor. *)

type snapshot = private
  { outstanding : row list
  ; recent : row list
  ; next_before : int64 option
  }

val inspect_parent :
  directory:string -> keeper:string -> trace:string -> parent:string ->
  before:int64 option -> limit:int -> ((row list * int64 option) option, error) result
(** Thought branches requested by this exact turn, newest ticket first.
    The read transaction neither creates the journal nor runs any work.
    [None] means the journal is absent. *)

val inspect_active :
  directory:string -> keeper:string -> (snapshot option, error) result
(** The complete outstanding set with no history page, so damage to a
    retired ticket cannot prevent inspection of a healthy active set. *)

val inspect :
  directory:string -> keeper:string -> before:int64 option -> limit:int ->
  (snapshot option, error) result
(** Read the active set and one admission page in one read transaction.
    [None] means there is no journal. Does not initialize, recover or
    issue work. Use a new [next_before] for the next older page. *)

val claim : ?uid:string -> ?blocked:Fork.resource list -> t -> keeper:string -> trace:string -> now:float -> (row option, error) result
(** The sole path to [Running]. Only the active lifetime supplies new
    candidates. A channel also requires the exact [uid]. Occupied resources and unresolved effects span lifetimes.
    [blocked] holds keys awaiting an external readiness notification. *)

val claim_pass :
  ?uid:string -> t -> keeper:string -> trace:string -> now:float ->
  blocked:Fork.resource list -> prepared:row list -> (row list, error) result
(** Claim every prepared row whose resource is free, in one transaction. Only an exact waiting
    revision in [prepared] can run. An earlier unprepared ticket still
    owns its place within that resource. Other resources can pass. *)

type change =
  | Capture of Fork.invitation * string
      (** Resolve the authenticated delivery once, keeping the original
          owner, trace, route, task, persona and execution basis. *)
  | Cancel
  | Worker_stopped
  | Propose of Fork.draft
  | Begin_effect of Fork.draft * Laws.clearance
  | Applied of string
  | Refused of string
  | Outcome_unknown of string
  | Writer_exited of string
  | Delivery_failed of string
  | Acknowledge of string
  | Destination_closed of string
(** [Writer_exited] needs evidence that the previous model/effect worker
    cannot write again. [Destination_closed] names authoritative evidence
    that the exact destination no longer accepts this action. It releases a
    resource without changing the original uncertain outcome. *)

val change : t -> now:float -> row -> change -> (row, error) result
val accept_receipt : t -> now:float -> row -> string -> (row, error) result
(** Acknowledgement of the original settlement survives an intervening
    readback of the destination. Recheck the exact receipt under the
    current revision without delivering it a second time. *)
val request_cancel : t -> now:float -> row -> (row, error) result
(** A stop belongs to the immutable invocation. Re-read under the writer
    lock so a concurrent start can be stopped and a lost stop receipt is
    replayed without appending another transition. *)

val confirm_closed : t -> now:float -> row -> string -> (row, error) result
(** Apply the station’s exact closure evidence even when a concurrent parent acceptance
    advanced the revision. The result itself remains uncertain. *)

val can_compute : t -> row -> (bool, error) result
(** Require this exact running reservation before a model attempt. *)

val can_issue : t -> row -> Laws.clearance -> (bool, error) result
(** Re-read and match the exact dispatch intent after the worker mutex. *)

val receipt : row -> string option
(** Digest over the exact input, fork id, immutable result and settlement
    sequence. None until settlement. Only the destination's confirmation
    of this identity permits [Acknowledge]. *)
val held : row -> bool
(** An unresolved send still holds its resource. Never a channel reply: no
    evidence could end that hold. *)
val holds_room : trace:string -> uid:string option -> row -> bool
(** The next fork of this row's resource waits: an unresolved send, or a
    settled channel reply of this lifetime that has not joined yet. *)
val ready_in_order : row list -> row list
(** Ready results in settlement order, independent of unfinished siblings. *)

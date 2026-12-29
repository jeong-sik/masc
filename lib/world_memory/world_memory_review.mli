(** Personal decisions on immutable, visible World records. This store is
    independent of the World ledger. It never changes the shared claims or
    emits a workspace-wide invalidation. *)
type reader
val reader : config:Workspace.config -> Auth_gate.authenticated -> reader option
(** An active human member's own dashboard session. The account and workspace
    are taken from the request, never from an input field. The workspace
    identity includes [config.base_path]. Moving or copying a workspace to a
    different path starts a separate personal list, even with the same log. *)

type scope = Current | History
type decision = Unreviewed | Later | Checked
type mark = private
  { seq : int
  ; version : string
  ; decision : decision
  ; generation : int
  ; change_id : string option
  }
(** [version] binds an account, workspace and exact record. A newer decision
    for the same version has a higher generation and a new change id, including
    on clearing. [None] is the first-write precondition only. Clears and
    old editions retain their preconditions. Dropping them would let an
    earlier first write succeed again. *)

type failure =
  | Stale
  | Conflict
  | Unavailable
  | Uncertain

val current : reader -> World_memory_view.t -> (mark list, failure) result
val history : reader -> Memory_diff_projection.world_diff -> (mark list, failure) result
(** Join only to records from this reader's projection. No names, text, raw
    claim ids or personal marks for hidden records leave the store. A claim
    and the event which wrote it share a mark. Missing evidence has none. *)

type request =
  { scope : scope
  ; seq : int
  ; version : string
  ; decision : decision
  ; expected_change_id : string option
  }

val set : reader -> reads_keeper:(string -> bool) -> request -> (mark, failure) result
(** Recheck visibility and the version, then commit against both the target
    change id and the complete private file snapshot. On [Conflict] or
    [Uncertain] reread before deciding whether to submit another change. *)

val dirname : string

module For_testing : sig
  val set_with_rewrite_io
    :  before_sync_rewrite_parent:(string -> unit)
    -> io:Fs_compat.private_jsonl_transaction_io_for_testing
    -> reader
    -> reads_keeper:(string -> bool)
    -> request
    -> (mark, failure) result
end

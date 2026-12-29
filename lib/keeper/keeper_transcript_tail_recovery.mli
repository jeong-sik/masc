(** Close interrupted tool cycles at boot or before a new turn.

    Checkpoint persistence deliberately stores the in-flight tool cycle so
    recovery knows which calls were dispatched
    ({!Keeper_transcript_unit.partition}'s [protected_suffix]). Nothing closed
    it, so provider admission rejected the history on every reload and the
    lane stayed permanently unresumable.

    The boot pass runs during the [Recovering_persistence] phase, before keeper loops
    start, so no writer races the compare-and-swap. Shutdown hooks cannot cover
    this: an ungraceful kill runs none.

    A keeper's history is first read from its last message back to the last
    one that requests tool calls ({!Keeper_transcript_unit.read_tail_message}).
    A history whose last request has its results is left as it is. A history
    whose last request awaits results is read whole, and
    {!Keeper_transcript_unit.partition} identifies the unanswered calls.
    When the checkpoint names a native request, each matching settlement
    supplies its original result. Other calls close with an unknown effect.
    For a history that parses the two readings agree, so
    nothing is appended to a history that the first reading leaves.

    A history whose last request has its results is not parsed here: the
    reading does not judge the messages it reads, reads none before the last
    request, does not read the header objects and does not check the chains.
    So nothing that is wrong with such a history is reported at boot,
    wherever it lies: a structural break, an object that is missing or does
    not match its digest among those not read, a chain that does not match.
    The keeper's next turn reads the whole history and meets it there. *)

(** What the save did to the turn the closed tool cycle belongs to. *)
type turn =
  | Turn_ended  (** Its messages became one bundle. *)
  | Turn_left_open
      (** The end of the process cut the run of a chat operation. The operation
          can run again, so what the cut run saved stays open
          ({!Keeper_turn_log_turn.note_resumable_operation}), the results
          appended here included. When it does not run again, the Keeper's next
          turn closes them. *)
  | Operation_unread of string
      (** Whether a chat operation was cut off is not known. The messages stay
          open: a closed message does not open again. *)

type keeper_outcome =
  | Nothing_to_close
      (** No durable metadata, no canonical checkpoint yet, a canonical of a
          version this build supersedes, or a history whose last request has
          its results. It does not say that the history parses: such a
          history is not parsed here. *)
  | Closed of { tool_use_ids : string list; result_errors : string list; turn : turn }
      (** The last request has its results. [result_errors] reports unavailable
          or mismatched evidence. A call which simply has not settled is not a
          read error. *)
  | Unparseable of Keeper_transcript_unit.structural_error
      (** Genuine corruption — only the open tail is recoverable. Reported
          for a history whose last request awaits results; no other history
          is parsed here. *)
  | Meta_unavailable of string
  | Checkpoint_unavailable of Keeper_checkpoint_store.Saved_history.ref_error
      (** The head or the end of the history could not be read, or the whole
          history of a keeper whose last request awaits results. *)
  | Commit_rejected of Keeper_checkpoint_store.checkpoint_cas_error

type report =
  { examined : int
  ; closed : int
  ; tool_results_appended : int
  ; unparseable : int
        (** Of the histories read whole, which are those whose last request
            awaits results. *)
  ; failed : int
        (** Metadata, load, and commit failures. A load failure may concern
            the checkpoint or the journal named by an open request. A Keeper
            closed with unavailable evidence, or with [Operation_unread],
            counts in [closed] and [failed].
            [Unparseable] is counted separately: it is a correct refusal, not
            a recovery failure. *)
  ; outcomes : (string * keeper_outcome) list  (** In enumeration order. *)
  }

val recover_before_turn :
  base_path:string -> keeper_name:string -> session_dir:string ->
  trace_id:Keeper_id.Trace_id.t -> Keeper_turn_history.t ->
  (Keeper_turn_history.t, Keeper_checkpoint_store.checkpoint_load_error) result
(** Resolve a stored native request against its journal before the next turn
    starts from it. Unlinked histories pass through unchanged. A linked open
    request requires a confirmed save against the history's exact source; the
    turn then gets what is stored, read from the message [history] starts
    at. *)

val recover_open_tails :
  operation_was_cut_off:(string -> (bool, string) result) -> Workspace.config -> report
(** Close every persisted keeper's open tool cycle. Each keeper is independent:
    a keeper whose recovery fails is reported in its outcome and the next
    keeper is read, because a single unrecoverable lane must not keep the rest
    of the fleet down.

    [operation_was_cut_off keeper_name] says whether the end of a process cut
    the run of a chat operation that has not run since
    ({!Keeper_owner_registry.operation_cut_off_at_start}). It is asked only for
    a keeper whose last request awaits results. *)

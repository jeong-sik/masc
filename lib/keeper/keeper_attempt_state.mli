(** What one candidate carries between its requests and the retries around them. *)

type in_run_answer =
  | In_run_front_held of { before : Keeper_carried_front.seed option }
  | In_run_rounds_dropped

type attempt_state =
  { last_request : Keeper_carried_range.sent_request option ref
  ; request_start : Keeper_request_start.t option ref
        (* Where the request this composition made starts in the history,
           recorded when it goes out (RFC librarian-call-only-proposes
           §11.3). *)
  ; ledger : Keeper_model_input_ledger.t option ref
  ; ledger_unread : bool ref
        (* Whether [ledger] still waits for its read from the table. The
           table names positions by message number and gives a ledger only
           on a list, so the read waits for the first composition's
           history. *)
  ; current_turn_results : Keeper_carried_range.current_turn_results ref
        (* Read by every composition, so every request of a resent attempt
           keeps the same results as markers and the results the resent
           attempt produces, which lie past the refused atoms, go verbatim. *)
  ; current_turn_demotion : (unit -> int option) option ref
        (* Set by each composition: the atom count of the request it composed
           when demoting the tool results and bound arguments in those atoms
           would carry fewer bytes, [None] when it would change nothing. *)
  ; in_turn_demotion : Keeper_carried_range.in_turn_overflow_demotion ref
        (* Escalated only by [Keeper_in_run_candidates] past [this_turn_start] after a
           mid-turn size refusal: demotes already-closed current-turn [ToolUse]
           arguments and [ToolResult] bodies, falling back to deterministic
           head+tail previews when blob demotion cannot shrink the payload. *)
  ; dropped_current_turn_atoms : Set.Make(Int).t ref
        (* Atom indices of oldest completed tool-round cycles inside the
           current turn dropped by [Keeper_in_run_candidates] after mid-turn overflow. *)
  ; last_composed_bytes : int option ref
        (* [transmitted_bytes] of the most recent composition in this attempt,
           used by [Keeper_in_run_candidates] to skip demotion rungs that do not shrink. *)
  ; retained_results : Keeper_client_tool_outbox.run_carrier
        (* The run's first attempt loads the outbox; every later attempt
           carries that snapshot in the form the capacity-refusal hook left
           it, and acknowledges that snapshot (RFC
           retained-results-carrier-shrinks-to-an-address §5.1, §6.1). *)
  ; compaction_anchor : Keeper_compaction.compaction_anchor option ref
        (* Latest committed immutable compaction anchor loaded from per-Keeper
           SQLite WAL and refreshed whenever hard-limit / ContextOverflow
           eviction commits a new epoch. *)
  ; pending_anchor : Keeper_compaction.prepared_anchor option ref
        (* The summary a refusal step folded for the request it sends
           instead, out of the store until that request's answer says
           whether the moved front stays ([settle_refusal_anchor]). A
           composition carries it ahead of [compaction_anchor]. *)
  ; in_run_answer : in_run_answer option ref
        (* Set by an in-run step, cleared by the next AfterTurn or by
           [settle_in_run_answer] when the run ends. *)
  ; last_history_messages : Agent_core.Types.message list option ref
  ; last_input_limit : int option ref
  ; rollover : Keeper_turn_input_limit.rollover_watch
        (* The provider's count of the request a tool boundary follows, and
           how this turn's opening request was composed and answered (RFC
           turn-rolls-over-when-one-turn-overflows-the-window, R3, R7). *)
  }

val keepers_dir_for_base_path : string -> string option

val note_in_run_answer : attempt_state -> in_run_answer -> unit

val carried_anchor : attempt_state -> Keeper_compaction.compaction_anchor option

val new_attempt_state : Keeper_attempt_context.try_provider_ctx -> attempt_state

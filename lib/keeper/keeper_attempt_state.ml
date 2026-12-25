module Message_indices = Set.Make (Int)

(* What an in-run step moved for a narrower request no AfterTurn has
   accepted yet. A held front is given back with the prepared summary when
   the run ends on a refusal not about size ([settle_in_run_answer]). *)
type in_run_answer =
  | In_run_front_held of { before : Keeper_carried_front.seed option }
  | In_run_rounds_dropped

(* What one candidate carries between its requests and the retry policy
   around it: its working ledger, the range the last request composed, what
   the compositions do with the tool results the range carries, and how to
   ask whether demoting them would shorten the last request. One state serves
   every request to the candidate, the max-tokens continuation among them
   ([run_try_provider_with_truncation_recovery]). A continuation with a state
   of its own would send verbatim the results a size refusal had demoted, and
   the retained results inline after a refusal had switched them to the
   address form. *)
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
        (* Escalated only by [in_run_narrower] past [this_turn_start] after a
           mid-turn size refusal: demotes already-closed current-turn [ToolUse]
           arguments and [ToolResult] bodies, falling back to deterministic
           head+tail previews when blob demotion cannot shrink the payload. *)
  ; dropped_current_turn_atoms : Message_indices.t ref
        (* Atom indices of oldest completed tool-round cycles inside the
           current turn dropped by [in_run_narrower] after mid-turn overflow. *)
  ; last_composed_bytes : int option ref
        (* [transmitted_bytes] of the most recent composition in this attempt,
           used by [in_run_narrower] to skip demotion rungs that do not shrink. *)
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

let keepers_dir_for_base_path base_path =
  if String.equal (String.trim base_path) ""
  then None
  else Some (Config_dir_resolver.keepers_dir_for_base_path ~base_path)
;;

let load_persisted_compaction_anchor ~base_path ~keeper_name =
  match keepers_dir_for_base_path base_path with
  | None -> None
  | Some keepers_dir ->
    (match Keeper_compaction.latest_anchor ~keepers_dir ~keeper_id:keeper_name with
     | Ok anchor -> anchor
     | Error err ->
       Log.Keeper.warn ~keeper_name "compaction anchor load failed: %s"
         (Keeper_compaction.store_error_to_string err);
       None)
;;

(* The earliest front an in-run step held is the one to give back, whichever
   step moves after it. *)
let note_in_run_answer (state : attempt_state) moved =
  match !(state.in_run_answer), moved with
  | Some (In_run_front_held _), (In_run_front_held _ | In_run_rounds_dropped)
  | Some In_run_rounds_dropped, In_run_rounds_dropped -> ()
  | (None | Some In_run_rounds_dropped), In_run_front_held _
  | None, In_run_rounds_dropped -> state.in_run_answer := Some moved
;;

(* The anchor a composition carries: the summary a refusal step prepared for
   the request it sends instead, else the latest committed one. *)
let carried_anchor (state : attempt_state) =
  match !(state.pending_anchor) with
  | Some prepared -> Some (Keeper_compaction.prepared_anchor prepared)
  | None -> !(state.compaction_anchor)
;;

(* The candidate can narrow its requests without turning a refused range
   into the next turn's starting point. AfterTurn records responses in the
   table; its observation also replaces this candidate's working value. *)
let new_attempt_state (ctx : Keeper_attempt_context.try_provider_ctx) =
  { last_request = ref None
  ; request_start = ref None
  ; ledger = ref None
  ; ledger_unread =
      ref
        (match ctx.Keeper_attempt_context.request_input with
         | Keeper_turn_continuity.Sessionless _ -> false
         | Keeper_turn_continuity.Keeper_history _ -> true)
  ; current_turn_results = ref Keeper_carried_range.Current_turn_verbatim
  ; current_turn_demotion = ref None
  ; in_turn_demotion = ref Keeper_carried_range.No_in_turn_demotion
  ; dropped_current_turn_atoms = ref Message_indices.empty
  ; last_composed_bytes = ref None
  ; retained_results =
      (* Read from [ctx.tools], the tools the candidate's agent starts with,
         as [reader_available] is for the model input references. A request
         can offer less: one whose tool choice is [None_] lets the model call
         no tool, and the address text then names a reader that request
         cannot call. *)
      Keeper_client_tool_outbox.run_carrier ~base_path:ctx.Keeper_attempt_context.turn.base_path
        ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name
        ~artifact_reader_available:
          (Result.is_ok (Keeper_recovery_transmission.require_reader ctx.Keeper_attempt_context.tools))
        ~viewer:ctx.Keeper_attempt_context.turn.outbox_viewer ~read_media:ctx.Keeper_attempt_context.turn.read_retained_media
  ; compaction_anchor =
      ref
        (match ctx.Keeper_attempt_context.request_input with
         | Keeper_turn_continuity.Sessionless _ -> None
         | Keeper_turn_continuity.Keeper_history _ ->
           load_persisted_compaction_anchor
             ~base_path:ctx.Keeper_attempt_context.turn.base_path ~keeper_name:ctx.Keeper_attempt_context.turn.keeper_name)
  ; pending_anchor = ref None
  ; in_run_answer = ref None
  ; last_history_messages = ref None
  ; last_input_limit = ref None
  ; rollover = Keeper_turn_input_limit.rollover_watch ()
  }
;;

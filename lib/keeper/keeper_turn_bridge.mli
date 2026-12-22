(** Turns carried across a runtime switch on one trace (RFC
    librarian-call-only-proposes §11.8): Agent Core taking over after official
    client turns, and an official client resuming its own session after turns
    on another runtime.

    The order of turns, where a history was saved, and where it restarted are
    read from the Keeper's turn log. Which turns an official client answered
    is not in the turn log: [Opened.runtime] is the first runtime a turn
    chose, and an empty [Closed.own] also fits an Agent Core turn that ended
    before its closing save. Those turns are kept in a ledger of their own,
    one line per turn, which an official-client turn appends when it ends. The
    last ledger line of a session is that session's cursor.

    The turn log is read from its end back to the turn that settles the
    answer: the last one with an Agent Core save of the head or a counted
    reset, or the resumed session's cursor. A log with no such turn is read
    whole. The history files are read from where they ended when the first
    turn to carry opened. The lines before change nothing and are not read, so
    of these files a turn's start reads what the turns since then left. The
    ledger is read whole: one short line for each turn an official client
    ever answered.

    A turn log line that is read and does not decode or breaks the order, a
    ledger line that does not decode, and a history line that cannot be read
    are refused, never passed over. *)

(** Metadata key stamped on bridged [Agent_core.Types.message] values so
    stage-saved checkpoints never duplicate an already bridged turn. *)
val bridged_turn_ref_metadata_key : string

(** Extract the bridged turn reference stamped on [msg], if any. Pure. *)
val bridged_turn_ref_of_message : Agent_core.Types.message -> Ids.Turn_ref.t option

(** The session that settled a turn. *)
type session_key =
  { client_kind : Keeper_semantic_execution.official_client_kind
  ; runtime_id : string
  ; session_id : string
  }

(** One ledger line: a turn an official client answered. [session] is [None]
    for a turn that ended with an error or settled no session. *)
type client_turn =
  { turn_ref : Ids.Turn_ref.t
  ; session : session_key option
  }

(** Why the turn log gave no answer. *)
type turn_log_refusal =
  | Log_unread of Private_jsonl_scan.error
  | Line_undecodable of
      { offset : int
      ; reason : Keeper_turn_log_store.undecodable
      }
  | Line_out_of_order of
      { offset : int
      ; error : Keeper_turn_log.order_error
      }

type bridge_load_error =
  | Turn_log_refused of turn_log_refusal
  | Ledger_unreadable of string
  | Ledger_line_unreadable of
      { line : int (** Numbered from 1. *)
      ; detail : string
      }
  | Cursor_turn_not_in_log of Ids.Turn_ref.t
      (** The resumed session's last turn has no [Opened] in the turn log, so
          where the turns after it start is not known. *)
  | Fragment_store_unreadable of
      { trace_id : string
      ; file : Keeper_turn_fragments.file
      ; detail : string
      }
  | Fragment_line_unreadable of
      { trace_id : string
      ; file : Keeper_turn_fragments.file
      ; offset : int (** Where the line starts. *)
      ; error : Keeper_turn_fragments.read_error
      }

val bridge_load_error_to_string : bridge_load_error -> string

(** The history lines of the closed turns of [trace_id] an official client
    answered since the last Agent Core save of the head or the last counted
    reset, excluding turns already stamped on [existing_messages]. An Agent
    Core save is a closed turn the ledger does not name that completed,
    rolled over or whose [own] names messages. Read-only. *)
val uncheckpointed_official_turns
  :  base_path:string
  -> keeper_name:string
  -> trace_id:string
  -> session_dir:string
  -> existing_messages:Agent_core.Types.message list
  -> (Agent_core.Types.message list, bridge_load_error) result

(** Why the turns a tail holds do not tell which pending turns the whole
    history holds. *)
type whole_history_required =
  | Closed_before_base of
      { turn_ref : Ids.Turn_ref.t
      ; closed_messages : int
      (** The closed messages its [Closed] line marked: fewer than the
          tail's first message, so its lines may be before the tail. *)
      }
  | Closed_on_another_trace of
      { turn_ref : Ids.Turn_ref.t
      ; trace : string (** The trace its [Closed] line marked. *)
      }
  | Recovered_since_close of { turn_ref : Ids.Turn_ref.t }
  (** A recovering purge of the trace, which cuts the history without
      counting as a reset, came after it closed: the head may have fallen
      below its mark and a later turn bridged it again below. *)
  | Head_replaced_since_last_line of { last_mark : Keeper_turn_log.mark }
  (** The head is on another trace than [last_mark], the mark the turn log's
      last line left, or holds fewer closed messages: a reset the log writes
      only with its next line. *)

val whole_history_required_to_string : whole_history_required -> string

type tail_bridge =
  | Bridged of Agent_core.Types.message list
  | Whole_history_required of whole_history_required

(** {!uncheckpointed_official_turns} for a tail of the history whose first
    message is message [first_message] of the whole history. A turn's lines
    are bridged after the whole history a later turn loads, which holds at
    least the closed messages its [Closed] line marked, and a history that
    falls below a mark is a counted reset. So a pending turn that marked
    [first_message] or more closed messages of [trace_id] is bridged when
    [tail_messages] does not stamp it, as it would be from the whole history.
    A pending turn that is not stamped there and marked fewer, or another
    trace, or closed before a recovering purge, gives
    [Whole_history_required]. So does a head replaced since the turn log's
    last line, with [head_closed_messages] the closed messages the head
    holds, as the turn log counts them, when a pending turn is not stamped
    in the tail. With [first_message] 0 it answers as
    {!uncheckpointed_official_turns}. Read-only.

    A head replaced by one that already holds as many closed messages is not
    told apart, as the turn log does not tell it apart. *)
val uncheckpointed_official_turns_after
  :  base_path:string
  -> keeper_name:string
  -> trace_id:string
  -> session_dir:string
  -> first_message:int
  -> head_closed_messages:int
  -> tail_messages:Agent_core.Types.message list
  -> (tail_bridge, bridge_load_error) result

(** Append the ledger line of a turn an official client answered. Called once
    when the turn ends. A blank runtime or session id is refused and nothing
    is written. *)
val record_client_turn
  :  base_path:string
  -> keeper_name:string
  -> client_turn
  -> (unit, string) result

(** The turns of [trace_id] closed after the last turn the session
    [(client_kind, runtime_id, session_id)] settled, rendered for that
    session. A turn is carried when an official client answered it, when it
    closed [Completed], [Stale_save] or [Rolled_over], or when its [own] names
    messages: an Agent Core turn that ended before its closing save is not. A
    counted reset drops what came before it. [Ok None] when the session
    settled no turn in the ledger or nothing follows its turn. Read-only. *)
val intervening_context_for_official_resume
  :  base_path:string
  -> keeper_name:string
  -> trace_id:string
  -> client_kind:Keeper_semantic_execution.official_client_kind
  -> runtime_id:string
  -> session_id:string
  -> (string option, bridge_load_error) result

(** Convenience wrapper for official-client adapters entering [Resume]:
    when [input_source] carries a [trace_id], prepends any intervening context
    returned by {!intervening_context_for_official_resume} ahead of [goal];
    logs a warning and returns [goal] unchanged if the bridge refuses. *)
val prepend_resume_handoff
  :  input_source:Keeper_request_source.t
  -> base_path:string
  -> keeper_name:string
  -> client_kind:Keeper_semantic_execution.official_client_kind
  -> runtime_id:string
  -> session_id:string
  -> goal:string
  -> string

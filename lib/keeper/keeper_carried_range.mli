(** Which part of the history a request carries: where the range opens, when its window moves or holds, and what stands in for the atoms left out. *)

(** Where a request's carried range opens (RFC keeper-context-window-in-tokens
    §13.4, §13.6; RFC librarian-lifecycle §4.10). *)
type range_start =
  | From_covered of Keeper_turn_continuity.covered
      (** The writer's read end: the atoms before [end_atom] are not sent,
          and the working state, when there is one, rides in their place. *)
  | Past_librarian_point of
      { point : Keeper_turn_continuity.covered
      ; accepted : Keeper_carried_front.seed
      }
      (** A Librarian point, and a start the provider accepted on this
          history, at most this turn's boundary: the range opens at
          [accepted]. It lies past the point, or, while the window stays
          ({!held_window}), anywhere. The point's working state still rides
          ahead of it ({!carried_working_state}). The atoms from the read
          end that working state was committed with up to a later [accepted]
          are not sent; a compaction anchor that covers one of them rides
          after the working state. The
          atoms from an earlier [accepted] up to the point are in memory and
          in the request both. *)
  | From_seed of Keeper_carried_front.seed
      (** No Librarian point, and a seed this history opens with the same
          message ({!Keeper_carried_front.for_history}). *)
  | From_turn_boundary of Keeper_carried_front.turn_start
      (** No Librarian point and no seed that holds: this turn's own atoms,
          or the newest atom alone when the boundary is unknown. *)

type start_choice =
  { start : range_start
  ; outlived_seed : (Keeper_carried_front.seed * Keeper_carried_front.dropped_front) option
        (** A seed this history does not hold, dropped with the reason. *)
  ; moved_at_max_context : Keeper_carried_front.seed option
        (** The front [past_max_context] moved the window to, which the caller
            holds for the rest of the turn; [None] when it moved nothing. *)
  }

(** The size signal: at a turn's first request, the window the pair's ledger
    last carried passes the binding's input-token budget
    ({!Llm_provider.Input_budget.t}) once the next turn grows as much as the
    largest turn grew since the ledger started
    ({!Keeper_model_input_ledger.next_turn_peak}, {!past_max_context}). A
    turn that grows past it later closes at a tool boundary
    ({!closing_at_input_limit}). *)
type past_max_context =
  { window_first_atom : int
        (** Where the ledger's last request opened its range. *)
  ; moved_to : Keeper_carried_front.seed
        (** Where the window moves: the end of what the Librarian read when
            that lies past [window_first_atom]
            ({!Keeper_carried_front.Librarian_point_at_max_context}), so the
            atoms the move drops are in memory; else the turn boundary
            ({!Keeper_carried_front.Turn_start_at_max_context}). *)
  ; peak_tokens : int
        (** The input the window was taken to reach: the next turn's peak,
            or the provider's own count of the last request when the ledger
            cannot say one. *)
  ; input_limit : Llm_provider.Input_budget.t
  }

val turn_boundary_for_ledger : Keeper_carried_front.turn_start -> int option
(** The turn boundary as the ledger records it with a request
    ({!Keeper_model_input_ledger.request}): the atom the dispatch names,
    [None] when it names none. *)

val opens_turn_for_request :
  continues:Keeper_turn_log_store.continuation ->
  first_composition_in_attempt:bool ->
  turn_context:bool ->
  turn_boundary:int option ->
  Keeper_model_input_ledger.t option ->
  bool
(** Whether the request being composed opens a turn for the size signal
    ({!past_max_context}), {!held_window}, and the rollover opening watch
    ({!watch_composed}).

    Delegates to {!Keeper_model_input_ledger.opens_turn}, and also returns
    [true] on an attempt's first composition carrying turn context when the
    turn continues a rolled-over turn
    ({!Keeper_turn_log_store.Continues_a_rolled_over_turn}): a message
    operation resuming a closed checkpoint that rolled over on its first tool
    round keeps the same [turn_boundary] on the continuation turn, yet still
    opens a new turn whose carried window must shrink before sending. Pure. *)

val past_max_context :
  input_limit:Llm_provider.Input_budget.t option ->
  finished_turn:Keeper_model_input_ledger.finished_turn ->
  continuity:Keeper_turn_continuity.continuity option ->
  history_digest_at:(int -> Agent_core_sha256.t option) ->
  turn_boundary:Keeper_carried_front.turn_start ->
  Keeper_model_input_ledger.t option ->
  past_max_context option
(** [Some] when the ledger's next-turn peak — or, while the ledger cannot say
    one (no turn's growth measured yet, or no first count for a turn left as
    markers), the provider-counted
    {!Keeper_model_input_ledger.last_input_tokens} itself — passes
    [input_limit], the ledger still holds its positions in this history, and a
    known [turn_boundary] lies past the window's first atom at an atom this
    history has. [None] for no ledger, an unknown count, no [input_limit], an
    unknown boundary, or a boundary at or before the window: the signal moves a
    window early, and never moves it back or by a guess. [continuity] names the
    Librarian point the move may go to. [finished_turn] says what this turn's
    first request does with the turn before it; the ledger reads its peak
    under it. Pure. *)

(** What a window that stays keeps where it last sent it. *)
type held_window =
  { window_opened_at : int
        (** Where the ledger's last request opened its range. *)
  ; markers_before : int
        (** The atom below which that request sent finished results as
            markers. While the range opens where that request opened it, the
            next request sends markers below the same atom, and below the
            turn boundary when that lies past it. The boundary is all that is
            kept: results under the marker threshold go whole below it, and
            a range that opens elsewhere reads the turn boundary alone. *)
  ; working_state : Keeper_model_input_ledger.working_state option
        (** The working state that request carried, with the read end it
            stands in for the atoms before; [None] when it carried none. *)
  }

val held_window :
  opens_turn:bool ->
  input_limit:Llm_provider.Input_budget.t option ->
  finished_turn:Keeper_model_input_ledger.finished_turn ->
  history_digest_at:(int -> Agent_core_sha256.t option) ->
  Keeper_model_input_ledger.t option ->
  held_window option
(** [Some] when the ledger still holds its positions in this history and,
    at a turn's first request ([opens_turn],
    {!Keeper_model_input_ledger.opens_turn}), the size signal watches the
    window: [input_limit] is resolved and the ledger can say the next turn's
    peak ({!Keeper_model_input_ledger.next_turn_peak}, read under
    [finished_turn]): it has measured one turn's growth and, when the turn in
    hand is left as markers, that turn's first count. Without the signal,
    a window whose start never moves grows until the provider refuses it.
    Later in the turn the window holds where the turn's last request opened
    it, which the ledger records. Pure. *)

val choose_range_start :
  past_max_context:past_max_context option ->
  held_window:held_window option ->
  continuity:Keeper_turn_continuity.continuity option ->
  front:Keeper_carried_front.seed option ->
  accepted:Keeper_carried_front.seed option ->
  history_digest_at:(int -> Agent_core_sha256.t option) ->
  turn_boundary:Keeper_carried_front.turn_start ->
  this_turn_start:int option ->
  start_choice
(** The one rule for where a request starts: the writer's read end
    ({!Covered}), else [front] when [history_digest_at] opens
    its index with the same message, else [turn_boundary]. A Librarian point
    yields to [accepted] when this history opens its index with the same
    message and it lies after the point ({!Past_librarian_point}): the start
    the provider last accepted, read from the newest response-observed turn
    record, or a front this turn held after a size refusal or the size
    signal (RFC librarian-lifecycle §4.10, rules 1, 2 and 5). It yields to
    an [accepted] at or behind the point too when [held_window] opened
    there: a window that stays holds where it opened, and the point moves it
    only when it moves. With a known
    [turn_boundary], an [accepted] past it is moved back to it (rule 7). A
    front rule 8 moved to where this turn began
    ({!Keeper_carried_front.This_turn_start_after_refusal}) is
    bounded instead by the later of [turn_boundary] and where this turn
    began ([this_turn_start], {!turn_starts}), and by [turn_boundary] when
    that start is not known.
    [accepted] is not read
    without a Librarian point, and [front] is not read with one.
    [past_max_context] moves only a window that stays: when the start these
    rules choose opens at its [window_first_atom], the rules run again with
    its [moved_to] as both [front] and [accepted], and the choice names it
    in [moved_at_max_context]. Without a Librarian point the range then
    opens there ({!From_seed}); with one, at the point or past it, so the
    point's working state still rides. A start that opens anywhere else
    has moved the window already: to a Librarian point past it, or to a
    front a refusal held.
    [continuity] is [None] for a request with no trace or one composed from
    a recovery view, and is then read as {!No_read_end}. Pure: the
    caller reads the view. The turn's composition and
    {!Keeper_next_request_forecast} both call it, so the forecast shows the
    start the request will have. *)

val range_start_origin : range_start -> Keeper_carried_front.origin
(** The origin a request that opens at this start reports. A seed and a
    start past the Librarian point both report
    {!Keeper_carried_front.Carried} with the source of the seed the range
    opens at: the origin names where the start came from, and whether a read
    end stands with it is the start's own constructor. *)

val carried_working_state :
  held_window:held_window option ->
  range_start ->
  Keeper_model_input_ledger.working_state option
(** The working state a range opened at [start] carries ahead of its atoms.
    A start with no Librarian point never carries a summary, even when
    it reuses a previous opening atom. With a valid point, a window
    that stays, opened where [held_window] says, carries the one it
    carried when it opened, or none when it opened with none: that text
    changes only when the window moves. A compaction anchor is not held with
    it. Every run reads the newest one again, so an epoch another producer
    commits changes what rides after the working state while the window
    stays. Any
    other start carries the working state of the read end it stands on
    ({!working_state_text}), and none without one. Either way it stands in
    for the atoms before the read end it was committed with, which a window
    that stays keeps with the text. *)

val range_first_atom : atom_count:int -> range_start -> int
(** The oldest atom {!project_range_start} keeps for the same start, without
    the messages: [dropped_atoms] of its projection. *)

val project_range_start :
  ?compaction_anchor:Keeper_compaction.compaction_anchor ->
  first_message:int ->
  working_state:Keeper_model_input_ledger.working_state option ->
  measure_message_bytes:(Agent_core.Types.message -> int) ->
  atom_count:int ->
  range_start ->
  Agent_core.Types.message list ->
  Runtime_model_input_tail_window.projection * int
(** The range [start] opens over [messages] of [atom_count] atoms and its
    bytes as [measure_message_bytes] counts them. Ahead of it ride what
    stands in for the atoms it leaves out: [working_state]
    ({!carried_working_state}) for the atoms before its read end, then
    [compaction_anchor] when the range leaves out an atom the working state
    does not stand in for. Without a working state that is any atom left
    out. With one it is an atom at or past its read end that the anchor
    covers ({!Keeper_compaction_atom.covered_end}); an anchor whose boundary
    [messages] does not hold covers none. The anchor rides whole, as its
    epoch was committed: it is not cut again to the sending candidate's
    window. Only the newest epoch's leading boundary is read: its [beyond]
    atoms and the other frame's boundary are not. [first_message] is the
    message number of [messages]' first message
    ({!Runtime_model_input_tail_window.project_from_atom}). *)

type current_turn_results =
  | Current_turn_verbatim
      (** No size refusal yet: this turn's results keep their ordinary form. Completed
          turns may carry result markers and verified argument references
          under {!finished_turn_results}. *)
  | Current_turn_demoted of { refused_atom_count : int }
      (** A request carrying [refused_atom_count] atoms was refused for size:
          every tool result below [refused_atom_count], and every completed
          argument the attempt bound, goes as its externalized marker
          (#28845). Atoms appended after the refused ones, the results a
          resent attempt produces, go as they are. *)

(** What a composition under {!Current_turn_verbatim} does with the tool
    results of turns that already ended, the atoms before the turn boundary.
    Marker projection also archives the supplied, independently bound completed
    arguments below the same boundary. Unbound or signed-prefix-protected arguments stay verbatim.
    The resend that answers a size refusal ignores it:
    {!Current_turn_demoted} covers every result of the refused request. *)
type finished_turn_results =
  | Finished_turns_verbatim
      (** Every result goes as the range first sent it (RFC-0363 §3.4.1). *)
  | Finished_turns_as_markers
      (** A result of turns that ended, in an atom before the boundary and
          never the newest atom, goes as its externalized marker when its
          body is at least {!aged_result_min_bytes} bytes. The boundary is
          the turn boundary, whether the window stayed or moved.
          The same result is the same marker on every later request, so it
          changes once, on the first request after its turn ended
          (RFC-tool-results-age-out-of-context). An unknown turn boundary
          demotes nothing more: a window that stays keeps what its last
          request sent as markers, and nothing else is demoted. *)

val finished_turn_results_for : reader_available:bool -> finished_turn_results
(** {!Finished_turns_as_markers} for a Keeper that can read markers back
    ([reader_available]); {!Finished_turns_verbatim} for a Keeper without the
    reader. *)

val finished_turn_for_ledger :
  finished_turn_results:finished_turn_results ->
  base_path:string ->
  turn_boundary:Keeper_carried_front.turn_start ->
  Keeper_model_input_ledger.finished_turn
(** What a turn's first request does with the turn before it, as the ledger
    reads it. [Left_as_markers] when the caller asks for markers, the dispatch
    names the turn boundary and [base_path] is a store the markers are
    written to; [Carried_whole] otherwise. *)

val aged_result_min_bytes : int
(** The least text, in bytes, of a result of an ended turn that goes as its
    marker; a smaller result stays readable in the prompt. A retained
    official-client receipt is a result of an ended vendor turn and uses the
    same floor ([Keeper_client_tool_outbox.host_response]). *)

(** What the demotion plans behind one composed view cost: their wall time,
    the messages below the demotion boundary they measured, the ones below it
    they skipped because they lie before the request's first atom, and how
    many compositions ran them. A request composes up to three times. *)
type plan_cost =
  { plan_ms : float
  ; planned_messages : int
  ; skipped_messages : int
  ; compositions : int
  }

type composed =
  { planned : Keeper_model_input_demotion.plan_result
  ; plan_cost : plan_cost
  ; projection : Runtime_model_input_tail_window.projection
  ; transmitted_bytes : int
        (** Pinned messages, the carried atoms and the preamble, as the
            durable encoder counts them, reasoning the wire deletes included;
            excludes the reservation. *)
  ; history_atom_count : int  (** Atoms in the whole history. *)
  ; origin : Keeper_carried_front.origin
  ; outlived_seed : (Keeper_carried_front.seed * Keeper_carried_front.dropped_front) option
        (** A front this history does not open with the same message, dropped
            by {!Keeper_carried_front.for_history} with the reason; the
            request started over. *)
  ; demote_before : int
        (** The boundary the demotion applied: 0 under {!Current_turn_verbatim}
            with {!Finished_turns_verbatim} or with no store; under
            {!Finished_turns_as_markers} the last ended turn's end; the
            refused request's atom count under {!Current_turn_demoted}. *)
  ; working_state : Keeper_model_input_ledger.working_state option
        (** The working state the range carried ahead of its atoms
            ({!carried_working_state}). *)
  ; anchor_ahead : bool
        (** Whether a compaction anchor rode ahead of the range's atoms
            ({!project_range_start}). An anchor message the history itself
            holds is an atom of the range and is not this. *)
  ; moved_at_max_context : Keeper_carried_front.seed option
        (** The front the size signal moved this range to
            ({!start_choice}), which the rest of the turn holds. *)
  }
(** One request as {!For_testing.compose_carried_model_input} composes it
    (RFC keeper-context-window-in-tokens §10.4): under {!Current_turn_demoted}
    RFC-0363 demotion over every atom up to the refused request's end, then
    the carried range from where {!choose_range_start} opens it (§13.4,
    §13.6). Under {!Current_turn_verbatim} nothing the range already sent is
    rewritten but the results and verified arguments {!Finished_turns_as_markers} asks for. Nothing
    here measures the request against a limit. *)

val current_turn_results_to_string : current_turn_results -> string

val finished_turn_results_to_string : finished_turn_results -> string

val no_plan_cost : plan_cost

val add_plan_cost : plan_cost -> plan_cost -> plan_cost

type sent_request =
  { request : Keeper_model_input_ledger.request
  ; openings : Runtime_model_input_tail_window.openings
  ; origin : Keeper_carried_front.origin
        (* Where the range the request carried started: a refusal of a
           range a seed or a Librarian point opened ahead of the turn
           boundary is answered from that boundary
           ([turn_boundary_resend_sequence]). *)
  ; opens_turn : bool
        (* Composition's turn-opening decision for this request, including
           equal-boundary continuations after a rollover and narrowed retries
           of an unanswered opening request. *)
  }

type in_turn_overflow_demotion =
  | No_in_turn_demotion
  | Demote_closed_current_turn_tools of { refused_atom_count : int }
  | Demote_and_preview_closed_current_turn_tools of { refused_atom_count : int }

val droppable_current_turn_tool_atoms : first_atom:int -> already_dropped:Set.Make(Int).elt list -> Agent_core.Types.message list -> Set.Make(Int).elt list

val leaves_out_past_working_state : working_state:Keeper_model_input_ledger.working_state option -> first_message:int -> first_atom:int -> bool

val compose_carried_model_input_internal : ?continuity:Keeper_turn_continuity.continuity -> ?compaction_anchor:Keeper_compaction.compaction_anchor -> ?completed_arguments:Keeper_model_input_demotion.completed_arguments -> ?past_max_context:past_max_context -> ?held_window:held_window -> ?finished_turn_results:finished_turn_results -> ?images:Keeper_model_input_image_handle.policy -> ?this_turn_start:int -> ?same_turn_result_as_pointer:(string -> bool) -> ?in_turn_demotion:in_turn_overflow_demotion -> ?dropped_current_turn_atoms:Set.Make(Int).elt list -> ?auto_bind_closed_arguments:bool -> measure_message_bytes:(Agent_core.Types.message -> int) -> measure_wire_bytes:(Agent_core.Types.message -> int option) -> front:Keeper_carried_front.seed option -> accepted:Keeper_carried_front.seed option -> history_digest_at:(int -> Agent_core_sha256.t option) -> first_message:int -> current_turn_results:current_turn_results -> base_path:String.t -> turn_boundary:Keeper_carried_front.turn_start -> Agent_core.Types.message list -> composed

val compose_carried_model_input : ?continuity:Keeper_turn_continuity.continuity -> ?compaction_anchor:Keeper_compaction.compaction_anchor -> ?completed_arguments:Keeper_model_input_demotion.completed_arguments -> ?past_max_context:past_max_context -> ?held_window:held_window -> ?finished_turn_results:finished_turn_results -> ?images:Keeper_model_input_image_handle.policy -> ?this_turn_start:int -> ?same_turn_result_as_pointer:(string -> bool) -> ?in_turn_demotion:in_turn_overflow_demotion -> ?dropped_current_turn_atoms:Set.Make(Int).elt list -> measure_message_bytes:(Agent_core.Types.message -> int) -> measure_wire_bytes:(Agent_core.Types.message -> int option) -> front:Keeper_carried_front.seed option -> accepted:Keeper_carried_front.seed option -> history_digest_at:(int -> Agent_core_sha256.t option) -> first_message:int -> current_turn_results:current_turn_results -> base_path:String.t -> turn_boundary:Keeper_carried_front.turn_start -> Agent_core.Types.message list -> composed

val current_turn_demotion : refused:composed -> demoted:composed -> int option

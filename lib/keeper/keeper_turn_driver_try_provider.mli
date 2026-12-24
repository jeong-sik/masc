(** Extracted provider-attempt runner for keeper runtime turns. *)

(** A reading of the keeper's live in-turn progress signal (#28417).

    What the stall decision needs, read by the caller so this module decides
    without depending on [Keeper_registry] or on the approval registry. *)
type provider_progress_sample =
  { last_progress_at : float
        (** Unix timestamp of the most recent in-turn progress signal. *)
  ; active_tool_count : int
        (** Tools issued but not yet completed; non-zero means work in
            flight, not a stall. *)
  ; awaiting_approval : bool
        (** Whether a call from this keeper is parked at the approval gate.

            Held calls raise neither signal above: the gate runs at
            [pre_tool_use] and the event that raises [active_tool_count] is
            published after it. So a keeper waiting on a person reads as a
            provider that stopped answering, and the attempt is cancelled and
            filed against the provider. The wait carries its own bound, so
            excluding it here leaves nothing unbounded. *)
  }

(** Where the Keeper's Memory writer has read to, as a place in the history
    a request is cut from (RFC librarian-call-only-proposes §11.1, §11.2). *)
type covered =
  { end_atom : int
        (** The atoms before it are in Memory and are not sent again. *)
  ; working_state : string option
        (** What the writer last committed the Keeper was doing. It rides in
            place of the atoms before [end_atom] ({!working_state_text}). *)
  }

(** What a turn's requests start from. The turn reads it once
    ({!read_keeper_continuity}) and every lane takes the same value. *)
type continuity =
  | No_read_end
      (** The writer names no place in this history ({!continuity_note}).
          The request starts at the seed -- the working ledger's front, or
          the range the newest turn record joined to a response -- when one
          is valid for this history ({!Keeper_carried_front.for_history}),
          and otherwise at the turn's own boundary
          ({!Keeper_carried_front.Turn_start}). A size refusal of the seed
          range is answered once from that boundary
          ({!turn_boundary_resend_sequence}). No working state goes. *)
  | Covered of covered

(** Whether the [Opened] this run wrote comes before this turn's input
    (RFC librarian-lifecycle §4.10, rules 7 and 8). The driver reads where
    this turn began from that line's baseline only for
    [Opened_before_its_input]. *)
type this_turn_opening =
  | Opened_before_its_input
      (** This run put the turn's input into the history after its
          [Opened]: the line's baseline is where the turn began. *)
  | Opened_after_its_input
      (** A resumed checkpoint (native resume, direct resume, HITL) already
          holds this turn's input and maybe its progress, and an earlier run
          closed them. This run's [Opened] is written after them, so its
          baseline names no start: resending from it would leave the turn's
          own request out. *)

type turn_starts =
  { boundary : Keeper_carried_front.turn_start
        (** Where a request with no absorbed point starts (RFC
            keeper-context-window-in-tokens §13.4): the end of the last unit
            of the Keeper's turn log (RFC librarian-call-only-proposes
            §11.2). A log with no line is [Turn_boundary 0]. A log this
            process cannot read, a mark of another trace, or a history shorter
            than the mark is [Turn_boundary_unknown]: a request it decides
            then opens on the newest atom alone and its origin says so,
            rather than on the whole history. *)
  ; boundary_before_history : int option
        (** [Some n] when the last unit of the log on this trace ends after
            [n] closed messages and the history in hand is a tail that starts
            past message [n] ([Some 0] when no unit has ended): [boundary] is
            then [Turn_boundary_unknown], where the whole history names a
            boundary. [None] otherwise. The driver does not read it; a
            reader that answers for the whole history from a tail does. *)
  ; this_turn : int option
        (** Where this turn began: the baseline of the log's open [Opened],
            for a run that wrote it before the turn's input
            ({!this_turn_opening}; the driver decides). Rule 8 resends from
            it, and rule 7 bounds the front rule 8 held by it (RFC
            librarian-lifecycle §4.10). When this run's admission line was
            not written, the open [Opened] is the unclosed one of an earlier
            run: its baseline is earlier, so the start comes out earlier,
            never past this turn's input. [None] with no open turn,
            a [Reset] after its [Opened], a baseline of another trace, or a
            history shorter than the baseline. *)
  ; continues : Keeper_turn_log_store.continuation
        (** Whether the last unit on this trace ended with a turn that
            rolled over (RFC turn-rolls-over-when-one-turn-overflows-the-window,
            D4). An [Opened] ends no unit, so the answer is the same before
            and after this turn's admission. A log this process cannot read
            says [No_rolled_over_turn]. *)
  }

val turn_starts :
  config:Workspace.config -> keeper_name:string -> trace_id:string ->
  openings:Runtime_model_input_tail_window.openings -> turn_starts
(** Both starts from one read of the turn log's tail, each a count of closed
    messages turned into an atom of the list [openings] were taken of
    ({!Runtime_model_input_tail_window.atom_at_or_after}). A count off that
    list gives no start.
    No digest is compared: a purge that rewrites a closed message keeps its
    number (RFC librarian-call-only-proposes §5.6). Reading it logs nothing;
    the request whose range it opens warns
    ({!Keeper_carried_front.warn_range_opens_on_newest_atom}). *)

val working_state_text : string -> string
(** The text a request carries in place of the atoms before a read end: the
    writer's working state under a label saying it is a summary to use as
    context, not new instructions. Every lane that carries a working state
    sends this text. *)

(** Why a turn has no read end. The turn goes out either way. *)
type continuity_note =
  | No_view of
      [ `Writers_not_started | `Booting | `Stopped of Librarian_store.stop | `No_writer ]
      (** {!Keeper_covered_point.read} found no view. A stopped store is a
          warning; the others are information. *)
  | Nothing_read  (** The writer has read no unit of the Keeper's turn log. *)
  | Read_end_unresolved of Keeper_covered_point.unresolved
      (** The view's read end is no place in this history. *)

val continuity_of_read :
  (Keeper_covered_point.t,
   [ `Writers_not_started | `Booting | `Stopped of Librarian_store.stop | `No_writer ])
  result ->
  continuity * continuity_note option
(** The turn's continuity from what {!Keeper_covered_point.read} returned:
    [Covered] for a read end that is a place in this history, with the
    view's working state, and [No_read_end] with the reason otherwise. A view
    with no place carries no working state: the working state stands in for
    the atoms before a place (§11.1). Pure. *)

val log_continuity_note : keeper_name:string -> continuity_note -> unit

val read_keeper_continuity :
  config:Workspace.config ->
  keeper_name:string ->
  trace_id:string ->
  openings:Runtime_model_input_tail_window.openings ->
  continuity * continuity_note option
(** {!continuity_of_read} over [keeper_name]'s view
    ({!Keeper_covered_point.read}). It does not wait for the writer. The turn
    driver logs the note; the next-request forecast, which only looks, does
    not. *)

(** Where a request's carried range opens (RFC keeper-context-window-in-tokens
    §13.4, §13.6; RFC librarian-lifecycle §4.10). *)
type range_start =
  | From_covered of covered
      (** The writer's read end: the atoms before [end_atom] are not sent,
          and the working state, when there is one, rides in their place. *)
  | Past_librarian_point of
      { point : covered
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

val input_limit_of_provider_config :
  Llm_provider.Provider_config.t -> Llm_provider.Input_budget.t option
(** [Some limit] when {!Llm_provider.Input_budget.of_provider_config} resolves a
    positive input budget; [None] when it cannot be derived, keeping the
    window-move signal off rather than guessing a limit. Pure. *)

val input_limit_of_runtime :
  Runtime_instance.t option -> Llm_provider.Input_budget.t option
(** Derive {!Llm_provider.Input_budget.t} from an [Agent_core] runtime's
    non-secret declaration, or from an ACP runtime's declared [max-context]
    ({!Llm_provider.Input_budget.of_agent_window}); [None] when absent, for
    the other official clients, or when the budget does not resolve. Pure. *)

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
  continuity:continuity option ->
  history_digest_at:(int -> string option) ->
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
  history_digest_at:(int -> string option) ->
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
  continuity:continuity option ->
  front:Keeper_carried_front.seed option ->
  accepted:Keeper_carried_front.seed option ->
  history_digest_at:(int -> string option) ->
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

type request_input =
  | Keeper_history of { trace_id : string; continuity : continuity }
  | Sessionless of Keeper_request_source.sessionless
(** A prepared Keeper input always contains the turn's continuity. A sessionless
    input carries its seed whole, without a fabricated trace or read end and
    without history eviction or result-marker retries. *)

(** What a turn does once a request it sent passes the input limit (RFC
    turn-rolls-over-when-one-turn-overflows-the-window, D8; #58097). *)
type past_input_limit =
  | Rolls_over
      (** A lane whose next turn takes the work up: a heartbeat cycle
          ([Restart_cycle]) or a message operation whose continuation
          checkpoint is retained and requeued under the same operation
          ([Resume_operation_checkpoint]). *)
  | Runs_to_size_refusal
      (** A run with no lane continuation. The provider's size refusal moves
          its window. *)

(** What one attempt has seen for the rollover (R2, R3, R7): the provider's
    count of the request the next tool boundary follows, and how this turn's
    opening request was composed and answered. *)
type rollover_watch

val rollover_watch : unit -> rollover_watch

val watch_invocation_started : rollover_watch -> unit
(** A new Agent Core invocation of the attempt. Until its own first answer, a
    tool boundary follows a restored response and closes nothing. *)

val watch_composed : rollover_watch -> opens_turn:bool -> on_ledger:bool -> unit
(** The attempt composed a request. The first that opens the turn says
    whether it read a ledger ([on_ledger]). *)

val watch_answered : rollover_watch -> input_tokens:int option -> unit
(** The provider answered the request last composed, with its count when it
    reported one. The first answer after the opening request is that
    request's. Said by the AfterTurn hook, before the answer's tools run. *)

val closing_at_input_limit :
  keeper_name:string ->
  runtime_id:string ->
  ?active_runtime_id:(unit -> string) ->
  request_input:request_input ->
  past_input_limit:past_input_limit ->
  continues:Keeper_turn_log_store.continuation ->
  input_limit:(unit -> Llm_provider.Input_budget.t option) ->
  watch:rollover_watch ->
  Runtime_agent.cooperative_yield_probe option ->
  Runtime_agent.cooperative_yield_probe option
(** The rollover (RFC turn-rolls-over-when-one-turn-overflows-the-window, R1-R3,
    R7, D1, D8; #58097). The returned probe asks [probe] first; any yield or
    error it gives stands. When it continues, the turn closes with
    {!Runtime_agent.Input_limit_passed} if the count [watch] holds for this
    invocation passes [input_limit ()], and logs [turn rolled over at input
    limit]. Reading [input_limit] and [active_runtime_id] (defaulting to
    [runtime_id]) at the tool boundary tracks mid-attempt provider failover so
    crossing a smaller switched binding's declared limit rolls over rather than
    comparing against the initial candidate's limit or letting the initial
    candidate's ledger suppress rollover via R7. A count equal to the limit,
    no count, or no limit continues: nothing is guessed. A turn that
    [continues] a rolled-over one on the same runtime and whose opening request
    read a ledger and passed the limit does not roll over again; it logs
    [turn did not roll over again at input limit] once. A [Sessionless] input,
    [Runs_to_size_refusal], and a run with no probe are returned unwrapped. *)

type try_provider_ctx =
  { runtime_id : string
  ; request_runtime_id : unit -> string
    (** The admitted model for per-request wire and response evidence.
        [runtime_id] owns the whole invocation and its journal. *)
  ; input_runtime : Runtime_instance.t option
        (** Materialized dispatch's selected model/execution snapshot, carried
            unchanged to Runtime_agent preflight. [None] retains runtime-ID
            lookup for callers without a materialized selection. *)
  ; error_runtime_id : string
  ; carried_front_seed : Keeper_carried_front.seed_reader
        (** The durable seed: with no Librarian point, read only when
            neither the pair's ledger nor a refusal in this turn supplies the
            front; with one, the accepted start {!choose_range_start} weighs
            against the point, read unless a refusal in this turn supplies
            it. *)
  ; request_input : request_input
  ; turn_boundary : Keeper_carried_front.turn_start
  ; this_turn_start : int option
        (** Where this turn began, read once per turn from the turn log
            ({!turn_starts}). Rule 8 resends from it, and rule 7 bounds the
            front rule 8 held by it (RFC librarian-lifecycle §4.10). [None]
            when the log names no start for this history. *)
  ; history_front : Keeper_turn_history.front
        (** Where the list a request is built from starts in the stored
            history: message 0 for a whole history, a checkpoint tail's base
            for a tail ({!Keeper_turn_history.front_first_message}). The list
            only grows at its end during a turn. A compaction producer reads
            the messages before it and commits over the whole history's list
            ({!Keeper_turn_history.whole_for_eviction}). *)
  ; carried_front_after_refusal : unit -> Keeper_carried_front.seed option
        (** The latest refusal's front, shared by every Agent Core candidate
            of this turn. A valid later front takes precedence over the
            candidate's ledger, including when that ledger predates it. *)
  ; hold_carried_front : Keeper_carried_front.seed -> unit
        (** Keeps a front moved by either halving or block eviction after a
            refusal. It names an atom of the shared checkpoint history. *)
  ; restore_carried_front : Keeper_carried_front.seed option -> unit
        (** Puts back the front held before a boundary resend that the
            provider refused for a reason other than size. *)
  ; base_path : string
  ; outbox_viewer : Keeper_client_tool_outbox.viewer
      (** Which retained receipts this attempt's run may carry. *)
  ; media_store : Agent_core.History.media_store
      (** The media of this Keeper's history; the attempt's agent and its
          request projection read and write it. *)
  ; keeper_name : string
  ; name : string
  ; goal : string
  ; goal_blocks : Agent_core.Types.content_block list option
  ; goal_metadata : Agent_core.Types.metadata
  ; system_prompt : string
  ; tools : Agent_core.Tool.t list
  ; deferred_tools : Agent_core.Tool.t list
        (** Deferrable catalog only when the current view has a deferred loader;
            eager schemas are excluded. This is a breaking field addition for
            direct [try_provider_ctx] constructors; use the turn driver's
            record update. *)
  ; image_reader : Keeper_model_input_image_handle.image_reader
        (** Whether the tools this turn can run, the ones behind a listing
            included, offer [keeper_image_read]. With it, and a runtime that
            takes the request's images as pixels
            ({!Keeper_turn_media.takes_images_directly}), the images of turns
            that ended go as handles
            ({!Keeper_model_input_image_handle.Images_as_handles}). *)
  ; initial_messages : Agent_core.Types.message list
  ; argument_demotion_seed : Agent_core.Types.message list option
  ; argument_replay_prefix : Keeper_replay_prefix.projection
  ; prepare_request_media : Keeper_history_projection.preparation
        (** Prepare the selected runtime's request-only media view for
            [Keeper_history], using the lane walk's shared readers.
            A [Sessionless] input retains its separate admitted-input contract
            and does not call this. Runs once on the owning fiber after the
            first canonical range selection and materialization. The returned
            projection reuses frozen results for every dialect/prefix check,
            including argument-protection fallback. It preserves message order,
            roles, origins, metadata and ToolResult identity/outcome/JSON,
            changing only media blocks. Reader failures remain typed errors or
            explicit unavailable readings; canonical history is unchanged. *)
  ; read_retained_media : Keeper_client_tool_outbox.media_reader option
      (** Shared attachment reader for the retained Text carrier. This does not
          change native history projection. A sessionless input passes [None]. *)
  ; model_input_projection : Keeper_history_projection.t option
  ; stream_idle_timeout_s : float
  ; first_event_timeout_s : float
  ; body_timeout_s : float option
  ; provider_call_deadline_sec : float
        (** Seconds a provider attempt may go WITHOUT a progress signal
            before it is cancelled and rotated (#28417 changed this from a
            total-elapsed ceiling). Always set: the operator's value or the
            resolved layer's failsafe floor. *)
  ; provider_progress_probe : (unit -> provider_progress_sample option) option
        (** Reads the keeper's live progress signal. Must not raise; return
            [None] when unavailable, which degrades the deadline to the
            pre-#28417 elapsed ceiling. *)
  ; temperature : float option
  ; accept : Agent_core.Types.api_response -> bool
  ; hooks : Agent_core.Hooks.hooks option
  ; approval_gate : Keeper_tool_approval_gate.t option
        (** Holds a tool call for an operator before it runs. Absent means no
            call is held, which is what an autonomous turn wants: nobody is
            watching it to answer. *)
  ; raw_trace : Agent_core.Raw_trace.t option
  ; trace_link : (string * string) option
  ; checkpoint_sidecar : Yojson.Safe.t option
  ; cache_system_prompt : bool
  ; checkpoint_sink : Agent_core.Agent.checkpoint_sink option
  ; checkpoint_progress : Keeper_checkpoint_progress.t
  ; saved_tool_boundary_is_current : (turn:int -> bool) option
  ; model_retry_failover : Agent_core.Agent.Advanced.model_retry_failover option
  ; on_model_retry_attempt : unit -> unit
  ; context_injector : Agent_core.Hooks.context_injector option
  ; context : Agent_core.Context.t option
  ; enable_thinking : bool option
  ; preserve_thinking : bool option
  ; cooperative_yield_probe : Runtime_agent.cooperative_yield_probe option
  ; past_input_limit : past_input_limit
        (** Whether this run closes at the input limit
            ({!closing_at_input_limit}). *)
  ; continues : Keeper_turn_log_store.continuation
        (** Read with the turn's starts ({!turn_starts}). *)
  ; agent_core_checkpoint : Agent_core.Checkpoint.t option
  ; provider_returned_at : float option ref
        (** Only the winning attempt or watchdog supplies the observation time. *)
  ; on_request_evidence : (Request_observation.evidence -> unit) option
  ; on_request_execution_ready : (runtime_id:string -> execution:Types_core.verifier_execution_reference -> (unit, string) result) option
  ; native_binding : Keeper_direct_native_continuation.binding option
  ; native_retired_history_cut : Keeper_direct_native_continuation.retired_history_cut option
  ; sw : Eio.Switch.t
  ; net : [ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  ; on_event : (Agent_core.Types.sse_event -> unit) option
  ; effect_reading : unit -> Keeper_provider_attempt_effect.t
        (** What this attempt has reported so far. The caller reports text that
            it showed a reader. What only the binding's store knows is not
            here. *)
  ; on_yield : (unit -> unit) option
  ; on_resume : (unit -> unit) option
  ; agent_ref : Agent_core.Agent.t option ref option
  ; on_runtime_observation :
      (Runtime_observation.runtime_observation -> unit) option
  ; on_request_wire_observation :
      (runtime_id:string ->
       body_bytes:int ->
       serialized:Llm_provider.Request_wire_observer.observation option ->
       projected_messages:Agent_core.Types.message list option ->
       unit)
        option
  ; on_reply_request :
      (node_id:string ->
       provider_turn:int ->
       wire:Llm_provider.Request_wire_observer.observation ->
       unit) option
  ; on_model_input_window_observation :
      (measurement:Turn_record.model_input_measurement
       -> Runtime_model_input_tail_window.window_observation
       -> unit)
        option
        (** Called with the cut the window stage selected over the keeper's
            conversation history, as that stage saw it, and which shape it was
            measured against.

            Two kinds of material in the same request are outside these counts,
            for two different reasons. Pinned extra-system context and the
            synthetic preamble are excluded by rule: {!annotate} classifies
            them [Pinned] every turn because they are re-assembled rather than
            conversed. Anything [ctx.model_input_projection] appends afterwards
            — a pending Gate approval replay, for instance — is excluded only
            because it arrives after this stage has run. That one is ordinary
            conversation, it is persisted, and from the next turn it is counted
            like any other atom; the turn it is appended on undercounts by
            exactly that message and then self-corrects.

            So this is not a decomposition of {!on_request_wire_observation}:
            that one measures the bytes the provider admitted, and those bytes
            cover material these atoms do not.

            Invoked per provider request, and one keeper turn issues many —
            62 and 83 on the two turns this module's window comment measures —
            so the retained value is the last request of the turn, not a
            summary of it. Never invoked when the projection refuses: the turn
            carries a typed budget error instead, and reporting a cut that was
            never dispatched would fabricate evidence. *)
  ; on_response_observed_model_input :
      (Turn_record.response_observed_model_input -> unit) option
        (** Called only when [AfterTurn] joins a typed provider response to the
            exact Agent Core request range that produced it. Later unanswered
            attempts do not replace this fact. *)
  ; on_request_composed : transmitted_bytes:int -> unit
        (** Called on every Keeper composition with its
            [composed.transmitted_bytes]: the [measure_message_bytes] sum of
            the carried messages, system prompt and tools left out, the value
            the carried range line prints for the first request. An in-run
            candidate that is composed and then not offered also calls it, so
            the last call is the attempt's last composition (RFC-0521 §4.3).
            A sessionless input composes no Keeper request and never calls
            it. *)
  ; event_bus : Agent_core.Event_bus.t option
  ; runtime_manifest_context : Keeper_runtime_manifest.turn_context option
  ; runtime_manifest_append : (Keeper_runtime_manifest.t -> unit) option
  ; turn_start : Mtime.t
  ; seq_ref : int ref
  }

val apply_accept :
  runtime_id:string ->
  accept:(Agent_core.Types.api_response -> bool) ->
  Runtime_agent.run_result ->
  (Runtime_agent.run_result, Agent_core.Error.t) result
(** Cooperative yields retain their continuation. A repetition stop instead
    ends this invocation with its typed host cause; it must not enter the
    ordinary checkpoint/requeue path. This does not authorize replay or
    provider rotation after effects. *)

val is_end_turn_empty_completion : Agent_core.Error.t -> bool
(** Whether the error is a provider turn that ended with [EndTurn] and no
    content ({!Llm_provider.Error.is_end_turn_empty_completion}). The SDK
    reports that turn as a failure; a caller that knows a tool of its own ran
    before it may read it as a turn that ended. *)

val complete_saved_tool_terminal :
  tool_results_saved_in_attempt:bool ->
  observed_provider_turn_ordinal:int option ->
  checkpoint:Agent_core.Checkpoint.t option ->
  (Runtime_agent.run_result, Agent_core.Error.t) result ->
  (Runtime_agent.run_result, Agent_core.Error.t) result
(** Keeper-owned normalization of a typed empty [EndTurn] failure after this
    attempt saved tool results. A checkpoint and an actual provider ordinal
    observed during this SDK invocation are required; the latter is never
    inferred from checkpoint counts or another attempt. An invocation without
    that witness (including a restored tool turn without a fresh AfterTurn)
    retains its original error. All other outcomes
    retain their original classification. The synthetic terminal has no
    provider response identity, usage, telemetry or cooperative-yield witness. *)

type provider_lease_phase =
  | Provider_active_since of float
  | Provider_yielded
(** Invocation-local main-provider lease observation, not tool completion or
    a persisted lifecycle state. *)

val provider_lease_stalled :
  lease_phase:provider_lease_phase
  -> now:float
  -> threshold_sec:float
  -> attempt_started_at:float
  -> permit_wait:Llm_provider.Provider_admission.permit_wait
  -> sample:provider_progress_sample option
  -> bool
(** A yielded main-provider lease cannot be stalled. On reacquisition, the
    no-progress window starts no earlier than that reacquisition, including
    when the asynchronous registry sample is absent or stale. *)

val attempt_stalled :
  now:float
  -> threshold_sec:float
  -> attempt_started_at:float
  -> permit_wait:Llm_provider.Provider_admission.permit_wait
  -> sample:provider_progress_sample option
  -> bool
(** The stall verdict for a running provider attempt (#28417), pure in its
    inputs so it is testable without Eio or a registry.

    Never stalled while [permit_wait] is [Waiting_for_permit]: a bounded wait
    for the binding's admission permit is queueing with a deadline of its
    own, and Agent Core writes the cell for no other kind of wait, so
    standing down for it leaves nothing unbounded and lets the admission
    bound alone end it, as [Queue]. [Wait_settled_at] is the instant that
    wait ended, and the verdict counts from it: the attempt's own budgets
    start there, so the silence that is a stall is the silence after it.

    With a [sample], the attempt is stalled when no tool is in flight AND the
    last progress signal is older than [threshold_sec]. A tool call that runs
    for minutes refreshes no progress signal while it runs, so tools in
    flight count as work.

    With [sample = None] (probe absent, or no live turn observation), the
    verdict falls back to elapsed time since [attempt_started_at] — the
    pre-#28417 behaviour, so a lost progress signal cannot silently disable
    enforcement. *)

val is_size_refusal : Agent_core.Error.t -> bool
(** See {!Keeper_context_overflow.is_size_refusal}. *)

val boundary_resend_on : Agent_core.Error.t -> bool
(** The refusals {!turn_boundary_resend_sequence} answers: a typed size
    refusal ([ContextOverflow], [Request_body_refused_by_provider]) and a
    refusal whose reason agent core does not model
    ([Unknown_invalid_request]), which is how live size refusals arrive.
    [is_size_refusal] names only the typed two (#38286). A refusal that was
    not about size is refused again from the boundary, the front held before
    it is given back, and no accepted start at the boundary is recorded; one
    that was leaves atoms the Librarian still reads. *)

(** What the answer to a request sent instead of a refused one says about
    the front the refusal moved: it stays when that request was accepted or
    refused for a size {!is_size_refusal} names, and goes back for any other
    refusal. The summary of what the moved front leaves out commits with a
    front that stays and is dropped with one that goes back (RFC
    a-refused-request-commits-no-summary-until-its-resend-is-accepted). *)
type held_front_answer =
  | Front_stays
  | Front_given_back

val turn_boundary_resend_sequence :
  same_run_retry_authorized:(unit -> bool) ->
  refused_range:(unit -> (Keeper_carried_front.origin * int) option) ->
  turn_start_front:(unit -> Keeper_carried_front.seed option) ->
  held_front:(unit -> Keeper_carried_front.seed option) ->
  restore_front:(Keeper_carried_front.seed option -> unit) ->
  settle_anchor:(held_front_answer -> unit) ->
  hold_front:(Keeper_carried_front.seed -> unit) ->
  on_turn_start:(Agent_core.Error.t -> Keeper_carried_front.seed -> unit) ->
  attempt:(unit -> ('ok, Agent_core.Error.t) result) ->
  unit ->
  ('ok, Agent_core.Error.t) result
(** The retry policy of a turn with a continuity choice, over an injected
    [attempt] (RFC keeper-context-window-in-tokens §13.4; RFC
    librarian-lifecycle §4.10, rule 1). When [attempt] fails with a refusal
    {!boundary_resend_on} names, [refused_range] reports that the refused range opened on a seed
    ({!Keeper_carried_front.Carried}), the Memory writer's read end
    ({!Keeper_carried_front.Covered}), or an accepted start past it, at its
    first atom, [turn_start_front] names the turn boundary strictly after
    that atom ({!Keeper_carried_front.Turn_start_after_refusal}), and
    [same_run_retry_authorized] holds, the boundary is given to [hold_front]
    as the turn's front, [on_turn_start] is told, and [attempt] runs once
    more; its result is returned as it is. When that second attempt is
    refused for a reason {!is_size_refusal} does not name, [restore_front]
    gets back what [held_front] reported before the hold, so a refusal that
    was not about size leaves the turn's front where it was. [settle_anchor]
    hears the second attempt's {!held_front_answer}, so the summary
    [on_turn_start] prepared commits only when the front stays (#57364).
    Every other failure is returned
    at once, so a candidate that already opens at the held boundary is not
    asked twice. The range is never halved: an accepted boundary request is
    what the ledger records, so the next turn's seed is that boundary. *)

val this_turn_start_resend_sequence :
  same_run_retry_authorized:(unit -> bool) ->
  refused_first_atom:(unit -> int option) ->
  this_turn_front:(unit -> Keeper_carried_front.seed option) ->
  held_front:(unit -> Keeper_carried_front.seed option) ->
  restore_front:(Keeper_carried_front.seed option -> unit) ->
  settle_anchor:(held_front_answer -> unit) ->
  hold_front:(Keeper_carried_front.seed -> unit) ->
  on_this_turn_start:(Agent_core.Error.t -> Keeper_carried_front.seed -> unit) ->
  first:(unit -> ('ok, Agent_core.Error.t) result) ->
  attempt:(unit -> ('ok, Agent_core.Error.t) result) ->
  unit ->
  ('ok, Agent_core.Error.t) result
(** The last rung of a size refusal (RFC librarian-lifecycle §4.10, rule 8),
    over an injected [first] (the rungs before it) and [attempt]. When
    [first] fails with a refusal {!is_size_refusal} names,
    [same_run_retry_authorized] holds, and [this_turn_front] names where this
    turn began strictly after [refused_first_atom]
    ({!Keeper_carried_front.This_turn_start_after_refusal}), that
    front goes to [hold_front], [on_this_turn_start] is told, and [attempt]
    runs once more;
    its result is returned as it is. When that attempt is refused for a reason
    {!is_size_refusal} does not name, [restore_front] gets back what
    [held_front] reported before the hold. [settle_anchor] hears that
    attempt's {!held_front_answer}. Every other failure of [first] is
    returned at once. *)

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

val current_turn_demotion_sequence :
  same_run_retry_authorized:(unit -> bool) ->
  demotable:(unit -> int option) ->
  demote:(Agent_core.Error.t -> refused_atom_count:int -> unit) ->
  first:(unit -> ('ok, Agent_core.Error.t) result) ->
  resend:(unit -> ('ok, Agent_core.Error.t) result) ->
  unit ->
  ('ok, Agent_core.Error.t) result
(** An answer to a size refusal, on every continuity (RFC
    keeper-context-window-in-tokens §10.4, §13.9), before
    {!this_turn_start_resend_sequence}. When [first] fails with a
    typed size refusal {!is_size_refusal} names,
    [same_run_retry_authorized] holds, and [demotable] names the refused
    request's atom count because demoting the tool results and bound
    arguments in it would carry fewer bytes, [demote] is told and [resend]
    runs once; its
    result is returned as it is. The range is not narrowed. With nothing to
    demote, and on every other failure, the failure is returned at once. *)

val memory_capacity_retry_sequence :
  same_run_retry_authorized:(unit -> bool) ->
  on_memory_capacity_refusal:Keeper_memory_delivery_reprojection.t ->
  on_projection_failure:(unit -> unit) ->
  attempt:(unit -> ('ok, Agent_core.Error.t) result) -> unit ->
  ('ok, Agent_core.Error.t) result
(** Agent Core memory feedback before any carried-range mutation. Only typed
    window/body capacity refusals and current checkpoint/effect authority permit
    retry. Receipt failure calls [on_projection_failure] so enclosing history
    recovery cannot bypass it. Unchanged memory returns the original refusal. *)

val connection_recovery_sequence :
  same_run_retry_authorized:(unit -> bool) ->
  on_reconnect:(Llm_provider.Http_error.network_error_kind -> unit) ->
  reconnect:(unit -> (('ok, Agent_core.Error.t) result * 'checkpoint * 'sample)) ->
  attempt:(unit -> (('ok, Agent_core.Error.t) result * 'checkpoint * 'sample)) ->
  unit -> (('ok, Agent_core.Error.t) result * 'checkpoint * 'sample)
(** A connection lost ([Http_error.network_error_kind_loses_connection])
    before the answer began ([Agent_core.Types.sse_event_starts_answer]) and
    before checkpoint or effect progress may be answered by rebuilding the same
    HTTP attempt on new connections ([Http_connection.with_new_connections]). The
    reconnect result is returned directly, including its checkpoint and failure;
    it does not enter another reconnect loop. Other failures remain unchanged.

    The connection must have opened ([Http_error.NetworkError]). For one that
    never opened ([Http_error.Connect_failed]) the walk moves to the next
    candidate, whatever its kind: a reset or EOF during the TLS handshake of a
    new connection is not rebuilt (RFC #52028 §3.5). *)

val run_try_provider_with_truncation_recovery :
  ?on_reconnect_admission:(unit -> (unit, Agent_core.Error.t) result) ->
  ?on_memory_capacity_refusal:Keeper_memory_delivery_reprojection.t ->
  ?continuation_checkpoint:Agent_core.Checkpoint.t ->
  try_provider_ctx ->
  Llm_provider.Provider_config.t ->
  (Runtime_agent.run_result, Agent_core.Error.t) result
  * Agent_core.Checkpoint.t option
  * (string * Obj.t) option
(** One run: every provider attempt to this candidate. The history recovery
    sends a sessionless input once with its seed whole; the
    continuation below may follow it. A Keeper input retains memory
    reprojection, verified boundary resend, current-tool demotion and the
    resend from where this turn began, under the existing checkpoint/effect
    retry authority; on a typed size refusal
    the retained-result carrier is offered before [on_memory_capacity_refusal]
    ({!Keeper_client_tool_outbox.run_carrier_reprojection}).
    Those rungs send the attempt again, so they answer only a request before
    the run's checkpoint stage. A Keeper request after it carries every rung
    but memory as its next candidates, which Agent Core measures in the same
    run after the size check refuses the request before it is sent: the
    carrier, the turn boundary, the demotion and where this turn began, in
    that order. What a candidate narrowed stays for the run's later requests.

    A materialized Agent Core HTTP lane whose connection is lost before its
    answer began, and before checkpoint or effect progress, reconnects on new
    connections. Official clients retain their own recovery. HTTP itself never
    replays a POST.

    Run the carried-range eviction first. When the accepted
    boundary instead reports a typed [MaxTokens] truncation, remove only that
    incomplete Assistant message from the post-run checkpoint and continue the
    same candidate once with thinking disabled. No new User message is added,
    so already-recorded tool results remain the continuation authority.

    The continuation is the run's next attempt, not a fresh one. It carries
    the tool results a size refusal demoted as markers, and the
    retained-result carrier in the form a size refusal left it. The first
    attempt loads the outbox, and the attempt that completes acknowledges that
    snapshot (RFC retained-results-carrier-shrinks-to-an-address §1, §5.1,
    §6.1). *)

val accept_rejected_error :
  runtime_id:string ->
  response:Agent_core.Types.api_response ->
  Agent_core.Error.t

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

type request_view =
  { composed : composed
  ; completed_arguments : Keeper_model_input_demotion.completed_arguments option
        (** Frozen eligibility, narrowed when exact signed reasoning replay
            requires an earlier argument prefix to remain verbatim. *)
  ; argument_prefix_protected : bool
  ; carried : Agent_core.Types.message list
        (** The composed messages with their demotions materialized: what the
            ledger and the turn record count, in atoms of the checkpoint
            history. *)
  ; projected_carried : Agent_core.Types.message list
        (** [carried] after the request-only media projection. Message
            occurrence coordinates are unchanged. Both wire resolution and
            dialect/prefix inspection consume this same view. *)
  ; carried_wire : Agent_core.Llm_provider.Types.message list
        (** [projected_carried] with its remaining media read back from the
            store, and nothing else of the history. *)
  ; transmitted :
      ( Agent_core.Types.message list
        , Agent_core.Llm_provider.Reasoning_history_projection.error )
        result
        (** The dialect's reasoning projection over [projected_carried], still
            in history form, or why it declined; [projected_carried] itself is
            then handed over, and the backend, running the same projection,
            refuses the request with its typed error. *)
  }
(** One request as {!For_testing.request_view} views it: composed in the
    durable vocabulary first, projected for the wire afterwards. The order
    keeps atom positions a property of the history rather than of the
    dialect, so a front measured on one runtime names the same atom on every
    runtime whatever reasoning each replays or deletes. *)

module For_testing : sig
  val observe_provider_lease :
    now:(unit -> float) -> on_yield:(unit -> unit) option ->
    on_resume:(unit -> unit) option ->
    provider_lease_phase Atomic.t * (unit -> unit) * (unit -> unit)

  val checkpoint_before_incomplete_response :
    Agent_core.Checkpoint.t -> Agent_core.Checkpoint.t option

  val max_tokens_truncation_error : Agent_core.Error.t -> bool

  (** What a max-tokens rejection owes the checkpoint. Retrying without
      thinking is a remedy for a budget spent thinking and applies only when
      thinking was on and the candidate's wire can be told to stop; dropping
      the rejected response is owed either way, because accept judged it
      unusable and a checkpoint that keeps it feeds it back as input on every
      later turn. *)
  type truncation_recovery =
    | Recovery_not_applicable
    | Retry_without_thinking of Agent_core.Checkpoint.t
    | Drop_rejected_response of Agent_core.Checkpoint.t

  val truncation_recovery :
    enable_thinking:bool option ->
    thinking_can_be_disabled:bool ->
    result:(Runtime_agent.run_result, Agent_core.Error.t) result ->
    checkpoint:Agent_core.Checkpoint.t option ->
    truncation_recovery

  (** Write the cut checkpoint through the keeper's sink under
      [After_rejected_response_dropped]; [Ok ()] with no sink. *)
  val persist_dropped_response
    :  checkpoint_sink:Agent_core.Agent.checkpoint_sink option
    -> now:float
    -> Agent_core.Checkpoint.t
    -> (unit, string) result

  (** The candidate a no-thinking truncation retry dispatches to: identical
      but for [reasoning_effort = None], because the wires that admit effort
      reject it with thinking disabled. *)
  val candidate_without_reasoning_effort : Llm_provider.Provider_config.t -> Llm_provider.Provider_config.t

  (** Whether the no-thinking retry would be admitted on this candidate, asked
      of the request it would send and answered by the admission every request
      meets ([Complete_common.validate_all]). This is what
      {!truncation_recovery} reads as [thinking_can_be_disabled]. *)
  val retry_without_thinking_admitted : Llm_provider.Provider_config.t -> bool

  val apply_accept :
    runtime_id:string ->
    accept:(Agent_core.Types.api_response -> bool) ->
    Runtime_agent.run_result ->
    (Runtime_agent.run_result, Agent_core.Error.t) result

  val memoize_message_measurement :
    (Agent_core.Types.message -> int) -> Agent_core.Types.message -> int

  val memoize_wire_message :
    Agent_core.History.media_store ->
    Agent_core.Types.message ->
    (Agent_core.Llm_provider.Types.message, Agent_core.History.media_error) result
  (** The production attempt's wire conversion cache, keyed by the projected
      message value. Reusing a canonical message in a different request media
      view must not reuse its earlier wire body. *)

  val message_measurement_hash : Agent_core.Types.message -> int

  val aged_result_min_bytes : int
  (** The least body, in bytes, of a result {!Finished_turns_as_markers}
      sends as a marker. *)

  (** [same_turn_result_as_pointer], asked with the name in a history
      [ToolUse] block, says whether that tool's repeated results leave as a
      pointer to the turn's first one ({!Keeper_same_turn_result_stub},
      RFC-0510). Omitted, no tool does. The pointer is placed before the
      demotion plan, on the range the checkpoint history chose.
      [past_max_context] goes to {!choose_range_start}; omitted, no window
      moves for size. The turn driver passes it at a turn's first request.
      With a Librarian point, [held_window] keeps the working state of a
      window that stays as it was last sent. Independently, it keeps as
      markers what its last request sent as
      markers; omitted, the working state is the snapshot's and the markers
      follow the turn boundary alone. The arguments follow the turn
      boundary either way. *)

  type in_turn_overflow_demotion =
    | No_in_turn_demotion
    | Demote_closed_current_turn_tools of { refused_atom_count : int }
    | Demote_and_preview_closed_current_turn_tools of { refused_atom_count : int }

  val compaction_bytes_of_tokens : int -> int

  (** What a refusal step does with the summary of what its move leaves
      out: fold it into [pending] without writing the store. A later fold
      for the same request replaces it. The list is a whole history. *)
  val prepare_refusal_anchor :
    ?max_anchor_bytes:int ->
    base_path:string ->
    keeper_name:string ->
    trigger:Keeper_compaction.compaction_trigger ->
    pending:Keeper_compaction.prepared_anchor option ref ->
    eviction:Keeper_compaction_atom.eviction ->
    Agent_core.Types.message list ->
    unit

  (** What the answer to the request sent instead does with it: on
      {!Front_stays} the summary in [pending] commits and becomes
      [committed] if a tail's base is still readable and unchanged. On
      {!Front_given_back} it is dropped and the store keeps its epoch.
      [pending] is empty afterwards either way. *)
  val settle_refusal_anchor :
    history_front:Keeper_turn_history.front ->
    keeper_name:string ->
    committed:Keeper_compaction.compaction_anchor option ref ->
    pending:Keeper_compaction.prepared_anchor option ref ->
    held_front_answer ->
    unit

  val droppable_current_turn_tool_atoms :
    first_atom:int ->
    already_dropped:int list ->
    Agent_core.Types.message list ->
    int list

  val compose_carried_model_input :
    ?continuity:continuity ->
    ?compaction_anchor:Keeper_compaction.compaction_anchor ->
    ?completed_arguments:Keeper_model_input_demotion.completed_arguments ->
    ?past_max_context:past_max_context ->
    ?held_window:held_window ->
    ?finished_turn_results:finished_turn_results ->
    ?images:Keeper_model_input_image_handle.policy ->
    ?this_turn_start:int ->
    ?same_turn_result_as_pointer:(string -> bool) ->
    ?in_turn_demotion:in_turn_overflow_demotion ->
    ?dropped_current_turn_atoms:int list ->
    measure_message_bytes:(Agent_core.Types.message -> int) ->
    measure_wire_bytes:(Agent_core.Types.message -> int option) ->
    front:Keeper_carried_front.seed option ->
    accepted:Keeper_carried_front.seed option ->
    history_digest_at:(int -> string option) ->
    current_turn_results:current_turn_results ->
    base_path:string ->
    turn_boundary:Keeper_carried_front.turn_start ->
    Agent_core.Types.message list ->
    composed

  val request_view :
    ?continuity:continuity ->
    ?compaction_anchor:Keeper_compaction.compaction_anchor ->
    ?completed_arguments:Keeper_model_input_demotion.completed_arguments ->
    ?past_max_context:past_max_context ->
    ?held_window:held_window ->
    ?finished_turn_results:finished_turn_results ->
    ?images:Keeper_model_input_image_handle.policy ->
    ?this_turn_start:int ->
    ?same_turn_result_as_pointer:(string -> bool) ->
    ?in_turn_demotion:in_turn_overflow_demotion ->
    ?dropped_current_turn_atoms:int list ->
    ?tools:Yojson.Safe.t list ->
    provider_config:Agent_core.Llm_provider.Provider_config.t ->
    measure_message_bytes:(Agent_core.Types.message -> int) ->
    measure_wire_bytes:(Agent_core.Types.message -> int option) ->
    front:Keeper_carried_front.seed option ->
    accepted:Keeper_carried_front.seed option ->
    history_digest_at:(int -> string option) ->
    current_turn_results:current_turn_results ->
    base_path:string ->
    turn_boundary:Keeper_carried_front.turn_start ->
    materialize:
      (pending:Keeper_model_input_demotion.pending list ->
       Agent_core.Types.message list ->
       Agent_core.Types.message list) ->
    prepare_request_media:Keeper_history_projection.preparation ->
    to_wire:
      (Agent_core.Types.message ->
       (Agent_core.Llm_provider.Types.message, Agent_core.History.media_error) result) ->
    Agent_core.Types.message list ->
    (request_view, Agent_core.Error.t) result
  (** Media preparation and projection failures retain their original typed
      error. Only Stored-to-wire failures become [Agent_core.Error.Media].
      Prepare once from the first selected materialization on the owning fiber,
      outside CPU projection work. Every argument-prefix comparison and fallback
      reuses its returned projection; a custom materializer cannot authorize
      another preparation. *)

  val current_turn_demotion : refused:composed -> demoted:composed -> int option
  (** Whether [demoted], the refused range composed under
      {!Current_turn_demoted}, carries fewer bytes than [refused], both
      measured with the plan's placeholders: the refused request's atom count
      when it does, [None] when there is nothing to demote in it. A body the
      lane's encoder does not send is never demoted, so fewer bytes here are
      fewer on that lane's wire. *)

  val offload_model_input_cpu : (unit -> 'a) -> 'a

end

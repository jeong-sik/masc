(** Where a turn stands in its history: what the Memory writer has read, where the last completed turn ended, and where this one began. *)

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

val not_after_turn :
  openings:Runtime_model_input_tail_window.openings -> message:int -> turn_starts -> turn_starts
(** The starts of a turn whose first message is number [message] of a history
    that already holds part of it. The process start closes the turn a dead
    process left open, so the log's last unit can end inside this turn. Starting
    there would leave what the turn was asked and what it did out of its next
    request, so the boundary is at the latest where the turn begins. *)

val holding_turn : turn_start:int option -> covered -> covered
(** The read end moved back to where the turn in hand began, when it lies past
    it: the turn's own input is always in its request. The working state stays
    and then also tells of atoms the request carries. *)

val continuity_holding_turn :
  openings:Runtime_model_input_tail_window.openings -> message:int -> continuity -> continuity
(** {!holding_turn} for a turn whose first message is number [message], as in
    {!not_after_turn}: the writer may have read what a dead process wrote of
    the turn. *)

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

type request_input =
  | Keeper_history of { trace_id : string; continuity : continuity }
  | Sessionless of Keeper_request_source.sessionless
(** A prepared Keeper input always contains the turn's continuity. A sessionless
    input carries its seed whole, without a fabricated trace or read end and
    without history eviction or result-marker retries. *)

val input_trace_id : request_input -> string option

val input_continuity : request_input -> continuity option

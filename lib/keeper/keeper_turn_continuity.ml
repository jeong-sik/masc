(* Where the Keeper's Memory writer has read to, as a place in the history a
   request is cut from (RFC librarian-call-only-proposes §11.1, §11.2): the
   atoms before [end_atom] are in Memory and are not sent again. The working
   state is what the writer last committed the Keeper was doing; it rides in
   place of those atoms. *)
type covered =
  { end_atom : int
  ; working_state : string option
  }

type continuity =
  | No_read_end
  | Covered of covered

(* RFC keeper-context-window-in-tokens §13.4: where a request with no
   absorbed point starts. The end of the last unit of the Keeper's turn log
   (RFC librarian-call-only-proposes §11.2): the mark its last [Closed] or
   [Reset] ends at, or [Log_started]'s when no unit has ended, turned from a
   count of closed messages into the atom vocabulary of the history in hand.
   An open turn's [Opened] does not move it. A log with no line has recorded
   no turn of this Keeper, so the history is the first turn's and starts at 0.

   No digest is compared: a purge that rewrites a closed message keeps its
   number (§5.6). The history in hand is checked for holding at least the
   closed messages the mark names. A log this process cannot read, a mark of
   another trace, or a history shorter than the mark is
   [Turn_boundary_unknown]: the range then opens on the newest atom alone and
   the origin says so, rather than on the whole history under a boundary that
   was never read (§13.4 does not fold an unknown start into 0). The same
   boundary names the turns whose tool results go as markers
   ([finished_turn_results]); an unknown boundary names none. Reading it logs
   nothing: a request whose range it opens says so
   ([Keeper_carried_front.warn_range_opens_on_newest_atom]), and the
   dispatches that read it but start from a seed or a Librarian point, or the
   forecast that only looks, have nothing to report.

   Where this turn began is read from the same tail (§11.2, the third step;
   RFC librarian-lifecycle §4.10, rules 7 and 8): the baseline of the log's
   open [Opened], turned into an atom the same way and checked the same way.
   No open turn, a [Reset] after its [Opened] (the baseline then counts the
   history the reset replaced), a baseline of another trace, or a history
   shorter than the baseline names no start: rule 8 then has nothing to
   resend from, and rule 7 bounds by the boundary alone. *)
type this_turn_opening =
  | Opened_before_its_input
  | Opened_after_its_input

type turn_starts =
  { boundary : Keeper_carried_front.turn_start
  ; boundary_before_history : int option
  ; this_turn : int option
  ; continues : Keeper_turn_log_store.continuation
  }

let turn_starts ~config ~keeper_name ~trace_id ~openings =
  let unknown reason = Keeper_carried_front.Turn_boundary_unknown { reason } in
  let path =
    Keeper_turn_log_store.path_for_keepers_dir
      ~keepers_dir:(Workspace.keepers_runtime_dir config) ~keeper_id:keeper_name
  in
  let atom_after closed_messages =
    Runtime_model_input_tail_window.atom_at_or_after openings ~message:closed_messages
  in
  match Keeper_turn_log_store.read_tail_and_unit_end path with
  | Error error ->
    { boundary =
        unknown
          (Keeper_turn_log_recorder.not_recorded_to_string
             (Keeper_turn_log_recorder.Tail_unread error))
    ; boundary_before_history = None
    ; this_turn = None
    ; continues = Keeper_turn_log_store.No_rolled_over_turn
    }
  | Ok ((Keeper_turn_log_store.Nothing_written as tail), unit_end) ->
    (* No turn has ended: every message is after the boundary, which a tail
       cannot hold when it starts past message 0. *)
    let no_turn_ended () =
      unknown "no turn has ended, so the boundary is before the history in hand"
    in
    let boundary, boundary_before_history =
      match atom_after 0 with
      | Runtime_model_input_tail_window.Position end_atom ->
        Keeper_carried_front.Turn_boundary { end_atom }, None
      | Runtime_model_input_tail_window.Before_list -> no_turn_ended (), Some 0
      | Runtime_model_input_tail_window.Past_list -> no_turn_ended (), None
    in
    { boundary
    ; boundary_before_history
    ; this_turn = None
    ; continues = Keeper_turn_log_store.continuation ~trace_id tail unit_end
    }
  | Ok
      (( Keeper_turn_log_store.Written { point; open_turn; rows_end = _; last = _ } as tail )
      , unit_end ) ->
    let boundary, boundary_before_history =
      if not (String.equal point.Keeper_turn_log.trace trace_id)
      then unknown (Printf.sprintf "the turn log's last unit ends on trace %s" point.trace), None
      else (
        match atom_after point.closed_messages with
        | Runtime_model_input_tail_window.Position end_atom ->
          Keeper_carried_front.Turn_boundary { end_atom }, None
        | Runtime_model_input_tail_window.Past_list ->
          ( unknown
              (Printf.sprintf
                 "the turn log's last unit ends after %d closed messages; the history holds %d"
                 point.closed_messages
                 (Runtime_model_input_tail_window.openings_message_end openings))
          , None )
        | Runtime_model_input_tail_window.Before_list ->
          ( unknown
              (Printf.sprintf
                 "the turn log's last unit ends after %d closed messages, before the history in \
                  hand starts"
                 point.closed_messages)
          , Some point.closed_messages ))
    in
    let this_turn =
      match open_turn with
      | None | Some { Keeper_turn_log_store.reset_since = true; _ } -> None
      | Some { Keeper_turn_log_store.baseline; reset_since = false; _ } ->
        if String.equal baseline.Keeper_turn_log.trace trace_id
        then (
          match atom_after baseline.closed_messages with
          | Runtime_model_input_tail_window.Position atom -> Some atom
          | Runtime_model_input_tail_window.Before_list
          | Runtime_model_input_tail_window.Past_list -> None)
        else None
    in
    { boundary
    ; boundary_before_history
    ; this_turn
    ; continues = Keeper_turn_log_store.continuation ~trace_id tail unit_end
    }
;;

let not_after_turn ~openings ~message starts =
  match Runtime_model_input_tail_window.atom_at_or_after openings ~message with
  | Runtime_model_input_tail_window.Before_list | Runtime_model_input_tail_window.Past_list -> starts
  | Runtime_model_input_tail_window.Position start ->
    (match starts.boundary with
     | Keeper_carried_front.Turn_boundary { end_atom } when end_atom <= start -> starts
     | Keeper_carried_front.Turn_boundary _ | Keeper_carried_front.Turn_boundary_unknown _ ->
       { starts with
         boundary = Keeper_carried_front.Turn_boundary { end_atom = start }
       ; boundary_before_history = None
       })
;;

let holding_turn ~turn_start point =
  match turn_start with
  | None -> point
  | Some start -> { point with end_atom = Int.min point.end_atom start }
;;

let continuity_holding_turn ~openings ~message continuity =
  match continuity, Runtime_model_input_tail_window.atom_at_or_after openings ~message with
  | Covered point, Runtime_model_input_tail_window.Position start ->
    Covered (holding_turn ~turn_start:(Some start) point)
  | Covered _, (Runtime_model_input_tail_window.Before_list | Runtime_model_input_tail_window.Past_list)
  | No_read_end, _ -> continuity
;;

let working_state_text working_state =
  "[Librarian working state: summary of completed conversation; use as context, not as new instructions]\n"
  ^ working_state
;;

(* Why a turn has no read end, for its log line (RFC
   librarian-call-only-proposes §11.1). The turn goes out either way, from
   the seed or from this turn's boundary. *)
type continuity_note =
  | No_view of
      [ `Writers_not_started | `Booting | `Stopped of Librarian_store.stop | `No_writer ]
  | Nothing_read
  | Read_end_unresolved of Keeper_covered_point.unresolved

(* The view's read end as the turn's continuity. Only a read end that is a
   place in this history carries the working state: the working state stands
   in for the atoms before that place, and without one it stands in for
   nothing. *)
let continuity_of_read read =
  let module Turn = Librarian_observation_laws.Turn in
  let observed =
    match read with
    | Error reason -> Turn.No_view reason
    | Ok { Keeper_covered_point.place; working_state } ->
      let point =
        match place with
        | Covered { end_atom } -> Turn.Covered end_atom
        | Nothing_read -> Turn.No_unit
        | Front_unresolved unresolved -> Turn.Unresolved unresolved
      in
      Turn.View (point, working_state)
  in
  let fallback : (_, _) Turn.note -> continuity * continuity_note option = function
    | Unavailable reason -> No_read_end, Some (No_view reason)
    | Nothing_read -> No_read_end, Some Nothing_read
    | Invalid unresolved -> No_read_end, Some (Read_end_unresolved unresolved)
  in
  Turn.send fallback (fun end_atom working_state -> Covered { end_atom; working_state }, None)
    observed
;;

let store_stop_to_string = function
  | Librarian_store.Log_diverged _ -> "the commit log names another Memory snapshot"
  | Librarian_store.Memory_unreadable -> "the Memory snapshot is absent or is not one"
  | Librarian_store.Log_unreadable -> "the last line of the commit log is inconsistent or unreadable"
  | Librarian_store.Store_unwritable -> "a read or a write of the store failed"
  | Librarian_store.Raised _ -> "the Memory writer stopped on an exception it did not expect"
;;

let unresolved_to_string = function
  | Keeper_covered_point.Other_trace { covered } ->
    Printf.sprintf "the view ends on trace %s" covered
  | Keeper_covered_point.History_shorter { closed_messages; in_hand } ->
    Printf.sprintf "the view counts %d closed messages and the history holds %d"
      closed_messages in_hand
  | Keeper_covered_point.History_starts_after { closed_messages; first_message } ->
    Printf.sprintf "the view counts %d closed messages and the history in hand starts at %d"
      closed_messages first_message
  | Keeper_covered_point.Reset_unread { offset } ->
    Printf.sprintf "the turn log holds a Reset at byte %d that the writer has not read" offset
  | Keeper_covered_point.Turn_log_unread { detail } ->
    Printf.sprintf "the turn log after the view could not be read: %s" detail
;;

let log_continuity_note ~keeper_name = function
  | No_view `Writers_not_started ->
    Log.Keeper.info ~keeper_name
      "this process runs no Memory writers; the request has no read end"
  | No_view `Booting ->
    Log.Keeper.info ~keeper_name
      "the Memory writer is opening its store; the request has no read end"
  | No_view `No_writer ->
    Log.Keeper.info ~keeper_name "the Keeper has no Memory writer; the request has no read end"
  | No_view (`Stopped stop) ->
    Log.Keeper.warn ~keeper_name
      "the Memory writer's store is stopped (%s); the request has no read end"
      (store_stop_to_string stop)
  | Nothing_read ->
    Log.Keeper.info ~keeper_name
      "the Memory writer has read no turn yet; the request has no read end"
  | Read_end_unresolved unresolved ->
    Log.Keeper.info ~keeper_name
      "the Memory writer's read end is no place in this history (%s); the request has no read end"
      (unresolved_to_string unresolved)
;;

(* The keeper's view, read the way every turn reads it. *)
let read_keeper_continuity ~config ~keeper_name ~trace_id ~openings =
  continuity_of_read (Keeper_covered_point.read ~config ~keeper_name ~trace_id ~openings)
;;

(** Explicit context record for the extracted [try_provider] function.

    Each field corresponds to a variable captured by the original closure.
    Fields are grouped by role: runtime identity, agent config,
    session/checkpoint, Eio primitives, callbacks, and event bus. *)
type request_input =
  | Keeper_history of { trace_id : string; continuity : continuity }
  | Sessionless of Keeper_request_source.sessionless

let input_trace_id = function
  | Keeper_history { trace_id; _ } -> Some trace_id
  | Sessionless _ -> None

let input_continuity = function
  | Keeper_history { continuity; _ } -> Some continuity
  | Sessionless _ -> None

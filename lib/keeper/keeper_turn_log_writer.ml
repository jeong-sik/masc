module Laws = Keeper_turn_log_laws
module Log = Keeper_turn_log
module Marks = Keeper_turn_log_marks
module Store = Keeper_turn_log_store

type ending = Keeper_turn_log_laws.Settlement.Label.outcome =
  | Completed
  | Errored
  | Cancelled
  | Save_failed
  | Stale_save
  | Rolled_over

type admitted =
  | Recorded of { log_id : Log.Log_id.t; opened : int; turn_ref : Ids.Turn_ref.t }
  | Not_recorded

type event =
  | Admit of
      { turn_ref : Ids.Turn_ref.t
      ; runtime : string
      ; task : Log.task_evidence
      ; stimuli : Log.stimulus list
      }
  | Finish of
      { admitted : admitted
      ; ending : ending
      }
  | Process_start
  | Reset of
      { cause : Log.announced
      ; after : Log.mark -> Log.mark
      }

let outcome_of_ending : ending -> Log.outcome = function
  | Completed -> Completed
  | Errored -> Errored
  | Cancelled -> Cancelled
  | Save_failed -> Save_failed
  | Stale_save -> Stale_save
  | Rolled_over -> Rolled_over
;;

(* The tail bridge has a unit boundary but no pending opening. *)
let head_was_replaced ~(point : Log.mark) ~trace ~closed_messages =
  Laws.replacement (String.equal point.trace trace) point.closed_messages None closed_messages
;;

(* Opened observes the head without moving the unit boundary. Once a
   reset intervenes the opening belongs to a different history. The
   planner and the purge must use the same evidence. *)
let opening ~trace (turn : Store.open_turn option) =
  match turn with
  | Some { baseline; reset_since = false; _ } ->
    Some (String.equal baseline.trace trace, baseline.closed_messages)
  | Some { reset_since = true; _ } | None -> None
;;

(* Where the next unit starts once a replaced head's reset is in: the empty
   mark of the new head. Only the history's part of the mark moves: the
   other stores are read on from where the last line left them. From the
   empty mark the head cannot be lower again, so the reset is not written
   twice. *)
let replaced_start ~(point : Log.mark) ~trace = { point with trace; closed_messages = 0 }
;;

let ( let* ) = Result.bind

let closed ~at ~covered ~(point : Log.mark) ~(now : Log.mark) ~(open_turn : Store.open_turn)
  ~reset_since outcome
  =
  let from = point.closed_messages in
  let through = now.closed_messages in
  (* After any reset none of the current messages belong to this turn. *)
  let split = Laws.split_at reset_since from open_turn.baseline.closed_messages through in
  let* unattributed = Marks.slices covered ~from ~through:split in
  let* own = Marks.slices covered ~from:split ~through in
  Ok (Log.Closed { turn = open_turn.opened; at; outcome; after = now; unattributed; own })
;;

let file (tail : Store.tail) =
  match tail with
  | Nothing_written -> Laws.Empty
  | Written { open_turn; _ } -> Written open_turn
;;

let plan ~at ~log_id ~(tail : Store.tail) ~(now : Log.mark) ~covered event =
  let before, replaced =
    match tail with
    | Nothing_written -> now, false
    | Written { point; open_turn; _ } ->
      ( point
      , Laws.replacement (String.equal point.trace now.trace) point.closed_messages
          (opening ~trace:now.trace open_turn) now.closed_messages )
  in
  let point = if replaced then replaced_start ~point:before ~trace:now.trace else before in
  let action =
    match event with
    | Admit { turn_ref; runtime; task; stimuli } ->
      Laws.Admit (Log.Opened { at; turn_ref; runtime; task; stimuli; baseline = now })
    | Finish { admitted; ending } ->
      let opened =
        match admitted, tail with
        | Recorded { log_id = original; opened; turn_ref }, Written { open_turn = Some t; _ } ->
          let same (id, turn) (other, ref_) =
            Log.Log_id.equal id other && Ids.Turn_ref.equal turn ref_
          in
          Laws.admitted_offset same (log_id, t.turn_ref) (original, turn_ref) opened
        | Not_recorded, _
        | Recorded _, (Nothing_written | Written { open_turn = None; _ }) -> None
      in
      Finish (opened, outcome_of_ending ending)
    | Process_start -> Process_start
    | Reset { cause; after } -> Announce (cause, after)
  in
  let line = function
    | Laws.Begin -> Ok (Log.Log_started { id = log_id; at; mark = now })
    | Gap ->
      Ok (Log.Reset { at; cause = Unannounced; before; after = point; closed_before = [] })
    | Open row -> Ok row
    | Close ((open_turn : Store.open_turn), outcome) ->
      closed ~at ~covered ~point ~now ~open_turn
        ~reset_since:(open_turn.reset_since || replaced)
        outcome
    | Announced (cause, after) ->
      let* closed_before =
        match tail with
        | Nothing_written -> Ok []
        | Written _ ->
          Marks.slices covered ~from:point.closed_messages ~through:now.closed_messages
      in
      Ok (Log.Reset { at; cause = Announced cause; before = now; after = after now; closed_before })
  in
  (* Materialize every range before offering any part to the append. *)
  let rec lines = function
    | [] -> Ok []
    | instruction :: rest ->
      let* row = line instruction in
      let* rows = lines rest in
      Ok (row :: rows)
  in
  Laws.schedule (fun (turn : Store.open_turn) -> turn.opened) Log.Close_missing Log.Process_exited
    (file tail) replaced action
  |> lines
;;

type named =
  | No_log
  | Named_below of int

let named ~(tail : Store.tail) ~trace ~closed_messages =
  match tail with
  | Nothing_written -> Ok No_log
  | Written { point; open_turn; _ } ->
    let* closed_messages = closed_messages () in
    let count =
      Laws.named_below (String.equal point.trace trace) point.closed_messages
        (opening ~trace open_turn) closed_messages
    in
    Ok (Named_below count)
;;

let drop ~at ~new_log_id ~(tail : Store.tail) ~(now : Log.mark) ~after ~ends_conversation =
  let left, dropped =
    match tail with
    | Nothing_written ->
      let mark = after now in
      mark, Log.Log_started { id = new_log_id; at; mark }
    | Written { point; open_turn = (_ : Store.open_turn option); rows_end = (_ : int); last = (_ : Log.line) }
      ->
      let left = after point in
      left, Log.Reset { at; cause = Unannounced; before = point; after = left; closed_before = [] }
  in
  if ends_conversation
  then
    [ dropped
    ; Log.Reset { at; cause = Announced Cleared; before = left; after = left; closed_before = [] }
    ]
  else [ dropped ]
;;

let start ~at ~new_log_id ~(tail : Store.tail) ~now =
  if Laws.empty_file (file tail)
  then (
    let* mark = now () in
    Ok [ Log.Log_started { id = new_log_id; at; mark } ])
  else Ok []
;;

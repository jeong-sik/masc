type row =
  { keeper_name : string
  ; at : float
  ; trace_id : string option
  ; turn_id : int option
  ; cause : Keeper_turn_failure_cause.t
  ; executed_runtime_id : string option
  ; error : string option
  }

type reading =
  { known_since : float
  ; rows : row list
  ; unreadable_rows : int
  ; failed_rows_without_cause : int
  }

(* What one line of the tail adds to the reading. *)
type line =
  | Failed_row of row
  | Failed_without_cause
  | Unreadable

let window_start ~now = float_of_int (Keeper_turn_pulse.window_first_slot ~now)

(* The cause as written: absent before causes were written, otherwise the
   value the row holds. *)
let failure_cause_field = function
  | `Assoc fields -> List.assoc_opt "failure_cause" fields
  | _ -> None
;;

let failed_line ~keeper_name json at =
  match failure_cause_field json, at with
  | None, _ -> Failed_without_cause
  | Some (`String label), Some at ->
    (match Keeper_turn_failure_cause.of_wire label with
     | Some cause ->
       Failed_row
         { keeper_name
         ; at
         ; trace_id = Json_util.get_string json "trace_id"
         ; turn_id = Json_util.get_int json "turn_id"
         ; cause
         ; executed_runtime_id =
             Option.bind (Json_util.get_object json "provider_context") (fun context ->
               Json_util.get_string context "executed_runtime_id")
         ; error = Json_util.get_string json "error"
         }
     | None -> Unreadable)
  | Some (`String _), None -> Unreadable
  | Some _, _ -> Unreadable
;;

(* Only turn rows can be failed turns; every other event in the log is read
   past, as the seed reads past it. *)
let line_of ~keeper_name : Keeper_turn_pulse.tail_line -> line option = function
  | Keeper_turn_pulse.Unparsable_line -> Some Unreadable
  | Keeper_turn_pulse.Row { json; at } ->
    (match Json_util.get_string json "event" with
     | Some "turn" ->
       (match Option.map Keeper_decision_outcome.of_string (Json_util.get_string json "outcome") with
        | Some (Some Keeper_decision_outcome.Failed) -> Some (failed_line ~keeper_name json at)
        | Some
            (Some
               Keeper_decision_outcome.(Success | Checkpoint | Input_required | Rested)) ->
          None
        | Some None | None -> Some Unreadable)
     | Some _ | None -> None)
;;

let read ~config ~now ~keeper_name =
  match
    Keeper_turn_pulse.read_decision_logs
      ~site:"keeper_failed_turns"
      ~item:(line_of ~keeper_name)
      ~now
      ~window_start:(window_start ~now)
      ~config
      ~keeper_name
  with
  | Error exn_class -> Error exn_class
  | Ok (known_since, lines) ->
    let rows, unreadable_rows, failed_rows_without_cause =
      List.fold_right
        (fun line (rows, unreadable, without_cause) ->
           match line with
           | Failed_row row -> row :: rows, unreadable, without_cause
           | Unreadable -> rows, unreadable + 1, without_cause
           | Failed_without_cause -> rows, unreadable, without_cause + 1)
        lines
        ([], 0, 0)
    in
    Ok { known_since; rows; unreadable_rows; failed_rows_without_cause }
;;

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
  | Failed_without_readable_cause
  | Unreadable

let window_start ~now = float_of_int (Keeper_turn_pulse.window_first_slot ~now)

(* A failed turn row the Pulse seed counts: it has a time and a readable
   execution path. Its cause is read here; one that is missing or that this
   build does not know is counted, not guessed. *)
let failed_line ~keeper_name fields at =
  let json = `Assoc fields in
  match List.assoc_opt "failure_cause" fields with
  | Some (`String label) ->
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
     | None -> Failed_without_readable_cause)
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) | None ->
    Failed_without_readable_cause
;;

(* The seed counts a turn row with a time, a known outcome and a known
   execution path; such a row with another outcome is not a failure. Any
   other turn row is one the seed could not count either. Other events in the
   log are read past, as the seed reads past them. *)
let line_of ~keeper_name : Keeper_turn_pulse.tail_line -> line option = function
  | Keeper_turn_pulse.Unparsable_line -> Some Unreadable
  | Keeper_turn_pulse.Row { fields; at } ->
    let json = `Assoc fields in
    (match Json_util.get_string json "event" with
     | Some "turn" ->
       let outcome = Option.bind (Json_util.get_string json "outcome") Keeper_decision_outcome.of_string in
       let path =
         Option.bind
           (Json_util.get_string json "execution_path")
           Keeper_unified_metrics_decision.execution_path_of_string
       in
       (match at, outcome, path with
        | Some at, Some Keeper_decision_outcome.Failed, Some _ -> Some (failed_line ~keeper_name fields at)
        | ( Some _
          , Some Keeper_decision_outcome.(Success | Checkpoint | Input_required | Rested)
          , Some _ ) -> None
        | None, _, _ | Some _, None, _ | Some _, Some _, None -> Some Unreadable)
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
           | Failed_without_readable_cause -> rows, unreadable, without_cause + 1)
        lines
        ([], 0, 0)
    in
    Ok { known_since; rows; unreadable_rows; failed_rows_without_cause }
;;

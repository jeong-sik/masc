(* What one Keeper's calls in a window add up to (RFC
   a-window-summary-starts-from-counted-facts §4 step 2): repeats against the
   previous turn, also across the window's start; a Keeper made again under
   the same name; an open turn and one the turn log does not hold; and the
   turn log read that starts at the turn open when the window's first call
   was made. *)

open Alcotest
module View = Masc.Keeper_tool_call_view
module Summary = Masc.Keeper_activity_summary
module Turns = Masc.Keeper_activity_turns
module Turn_log = Masc.Keeper_turn_log
module Turn_store = Masc.Keeper_turn_log_store

let turn_ref ?(trace = "trace-1") n = Ids.Turn_ref.make ~trace_id:trace ~absolute_turn:n

let row ?(trace = "trace-1") ?turn ?digest ?(kind = "tool_call") ?failure ~ts tool =
  let fields =
    [ "ts", `Float ts; "tool", `String tool; "record_kind", `String kind; "trace_id", `String trace ]
    @ (match turn with Some n -> [ "keeper_turn_id", `Int n ] | None -> [])
    @ (match digest with Some d -> [ "input_fingerprint", `String d ] | None -> [])
    @
    match failure with
    | Some class_ -> [ "disposition", `String "failed"; "failure_class", class_ ]
    | None -> [ "disposition", `String "completed" ]
  in
  match View.row_of_json (`Assoc fields) with
  | Ok row -> row
  | Error detail -> failf "fixture row refused: %s" detail
;;

let window entries : View.window = { entries; truncated = false; ledger_from = Some 0.0 }

let logged ?(closed = Some Turn_log.Completed) ~opened_at turn : Ids.Turn_ref.t * Turns.logged =
  turn, { opened_at; closed }
;;

let count ?(before = []) ?(logged = []) entries =
  Summary.count ~keeper:"alpha" ~from_:100.0 ~until:200.0 ~window:(window entries) ~before ~logged
;;

let turn_numbers (summary : Summary.t) =
  List.map (fun (turn : Summary.turn) -> Ids.Turn_ref.absolute_turn turn.turn_ref) summary.turns
;;

let repeated_of (turn : Summary.turn) tool =
  match List.find_opt (fun (count : Summary.tool_count) -> String.equal count.tool tool) turn.tools with
  | Some count -> count.repeated
  | None -> failf "turn has no %s" tool
;;

let nth_turn (summary : Summary.t) n =
  match List.nth_opt summary.turns n with
  | Some turn -> turn
  | None -> failf "no turn %d" n
;;

let test_a_call_the_previous_turn_sent_is_repeated () =
  let summary =
    count
      [ row ~turn:1 ~digest:"a" ~ts:110.0 "jira_search"
      ; row ~turn:2 ~digest:"a" ~ts:120.0 "jira_search"
      ; row ~turn:2 ~digest:"b" ~ts:121.0 "jira_search"
      ; row ~turn:2 ~ts:122.0 "gmail_label"
      ]
  in
  check (list int) "turns by first call" [ 1; 2 ] (turn_numbers summary);
  check int "the first turn has nothing before it" 0 (repeated_of (nth_turn summary 0) "jira_search");
  check int "same tool and digest as turn 1" 1 (repeated_of (nth_turn summary 1) "jira_search");
  check int "a call with no digest is not counted" 0 (repeated_of (nth_turn summary 1) "gmail_label")
;;

let test_the_first_turn_is_compared_with_the_turn_before_the_window () =
  let before =
    [ row ~turn:4 ~digest:"old" ~ts:50.0 "jira_search"
    ; row ~turn:5 ~digest:"a" ~ts:80.0 "jira_search"
    ; row ~ts:85.0 "no_turn_call"
    ; (* Turn 6 began before the window and has calls in it: it is not its
         own previous turn. *)
      row ~turn:6 ~digest:"x" ~ts:95.0 "jira_search"
    ]
  in
  let summary =
    count ~before
      [ row ~turn:6 ~digest:"a" ~ts:110.0 "jira_search"; row ~turn:7 ~digest:"a" ~ts:130.0 "jira_search" ]
  in
  check int "turn 6 repeats turn 5" 1 (repeated_of (nth_turn summary 0) "jira_search");
  check int "turn 7 repeats turn 6" 1 (repeated_of (nth_turn summary 1) "jira_search")
;;

let test_a_keeper_made_again_keeps_its_turns_apart () =
  let summary =
    count
      ~logged:[ logged ~opened_at:105.0 (turn_ref ~trace:"trace-2" 1) ]
      [ row ~trace:"trace-1" ~turn:1 ~ts:110.0 "read"; row ~trace:"trace-2" ~turn:1 ~ts:150.0 "read" ]
  in
  check int "two turns numbered 1" 2 (List.length summary.turns);
  match summary.turns with
  | [ old; again ] ->
    check bool "the old trace is not in the log" true
      (match old.ended with Summary.Not_in_log -> true | Summary.Closed _ | Summary.Open -> false);
    check (option (float 0.0)) "the new trace's turn opened" (Some 105.0) again.opened_at
  | _ -> fail "expected two turns"
;;

let test_how_a_turn_ended_comes_from_the_log () =
  let summary =
    count
      ~logged:
        [ logged ~opened_at:101.0 (turn_ref 1)
        ; logged ~closed:(Some Turn_log.Errored) ~opened_at:111.0 (turn_ref 2)
        ; logged ~closed:(Some Turn_log.Rolled_over) ~opened_at:121.0 (turn_ref 3)
        ; logged ~closed:None ~opened_at:131.0 (turn_ref 4)
        ]
      [ row ~turn:1 ~ts:102.0 "read"
      ; row ~turn:2 ~ts:112.0 "read"
      ; row ~turn:2 ~ts:113.0 "edit"
      ; row ~turn:3 ~ts:122.0 "read"
      ; row ~turn:4 ~ts:132.0 "read"
      ]
  in
  let ended = function
    | Summary.Closed outcome -> Masc.Keeper_turn_log_codec.outcome_token outcome
    | Summary.Open -> "open"
    | Summary.Not_in_log -> "not_in_log"
  in
  check (list string) "each turn's end"
    [ "completed"; "errored"; "rolled_over"; "open" ]
    (List.map (fun (turn : Summary.turn) -> ended turn.ended) summary.turns);
  match summary.attention with
  | [ Summary.Ended_not_completed { turn_ref; calls; _ } ] ->
    check int "the errored turn" 2 (Ids.Turn_ref.absolute_turn turn_ref);
    check int "with its calls" 2 calls
  | _ -> fail "only the errored turn ended short"
;;

let test_failed_calls_are_counted_by_class () =
  let summary =
    count
      [ row ~turn:1 ~failure:(`String "dependency_unavailable") ~ts:110.0 "jira_search"
      ; row ~turn:1 ~failure:(`String "dependency_unavailable") ~ts:111.0 "jira_search"
      ; row ~turn:1 ~failure:`Null ~ts:112.0 "gmail_label"
      ; row ~turn:1 ~ts:113.0 "read"
      ]
  in
  let classes =
    List.filter_map
      (function
        | Summary.Failed_calls { failure_class; calls } ->
          Some
            ( (match failure_class with
               | Some View.Dependency_unavailable -> "dependency_unavailable"
               | Some
                   ( View.Policy_rejection | View.Runtime_failure | View.Workflow_rejection
                   | View.Operator_cancelled ) -> "other"
               | None -> "none")
            , calls )
        | Summary.Ended_not_completed _ | Summary.Repeated_calls _ -> None)
      summary.attention
  in
  check (list (pair string int)) "most calls first; a failure with no class is kept"
    [ "dependency_unavailable", 2; "none", 1 ] classes
;;

let test_only_tool_call_rows_are_calls () =
  let summary =
    count
      [ row ~turn:1 ~ts:110.0 "read"
      ; row ~turn:1 ~kind:"lifecycle_event" ~ts:111.0 "vision_candidate"
      ; row ~turn:1 ~kind:"composition_run" ~ts:112.0 "skill_run"
      ; row ~ts:113.0 "outside_a_turn"
      ]
  in
  check int "calls" 2 summary.calls;
  check int "one call names no turn" 1 summary.calls_outside_turns;
  check (list string) "the turn's tools" [ "read" ]
    (List.map (fun (count : Summary.tool_count) -> count.tool) (nth_turn summary 0).tools)
;;

(* The turn log on disk: two closed turns and an open one. A read from a time
   inside the second turn starts at its [Opened] line. *)
let test_the_turn_log_read_starts_at_the_turn_open_then () =
  let dir = Filename.temp_dir "activity-turns" "" in
  let path = Turn_store.path_for_keepers_dir ~keepers_dir:dir ~keeper_id:"alpha" in
  let mark : Turn_log.mark =
    { trace = "trace-1"
    ; closed_messages = 0
    ; session = ""
    ; history_bytes = 0
    ; internal_bytes = 0
    ; chat_bytes = 0
    ; external_rows = 0
    }
  in
  let at_end () = match Fs_compat.file_size path with Some n -> n | None -> 0 in
  let append line =
    match Turn_store.append ~path ~at_end:(at_end ()) (line, []) with
    | Ok { last_at; _ } -> last_at
    | Error (_ : Turn_store.append_error) -> fail "the fixture turn log was not written"
  in
  let log_id =
    match Turn_log.Log_id.of_string (String.make 32 'b') with
    | Some id -> id
    | None -> fail "the fixture log id"
  in
  let opened at n =
    append
      (Turn_log.Opened
         { at; turn_ref = turn_ref n; runtime = "test"; task = No_task; stimuli = []; baseline = mark })
  in
  let closed at turn outcome =
    let (_ : int) =
      append (Turn_log.Closed { turn; at; outcome; after = mark; unattributed = []; own = [] })
    in
    ()
  in
  let (_ : int) = append (Turn_log.Log_started { id = log_id; at = 1.0; mark }) in
  closed 20.0 (opened 10.0 1) Turn_log.Completed;
  closed 40.0 (opened 30.0 2) Turn_log.Errored;
  let (_ : int) = opened 50.0 3 in
  let read since =
    match Turns.read ~path ~since with
    | Ok turns ->
      List.map
        (fun (turn_ref, (logged : Turns.logged)) ->
          ( Ids.Turn_ref.absolute_turn turn_ref
          , match logged.closed with
            | Some outcome -> Masc.Keeper_turn_log_codec.outcome_token outcome
            | None -> "open" ))
        turns
    | Error error -> fail (Turns.error_to_string error)
  in
  check (list (pair int string)) "from inside turn 2"
    [ 2, "errored"; 3, "open" ] (read 35.0);
  check (list (pair int string)) "before every turn reads from the start"
    [ 1, "completed"; 2, "errored"; 3, "open" ] (read 5.0);
  check (list (pair int string)) "no log is no turns" []
    (match Turns.read ~path:(Filename.concat dir "missing.jsonl") ~since:1.0 with
     | Ok turns -> List.map (fun (turn_ref, (_ : Turns.logged)) -> Ids.Turn_ref.absolute_turn turn_ref, "") turns
     | Error error -> fail (Turns.error_to_string error))
;;

let () =
  run
    "keeper_activity_summary"
    [ ( "count"
      , [ test_case "a call the previous turn sent is repeated" `Quick
            test_a_call_the_previous_turn_sent_is_repeated
        ; test_case "the window's first turn is compared with the turn before it" `Quick
            test_the_first_turn_is_compared_with_the_turn_before_the_window
        ; test_case "a Keeper made again keeps its turns apart" `Quick
            test_a_keeper_made_again_keeps_its_turns_apart
        ; test_case "how a turn ended comes from the log" `Quick
            test_how_a_turn_ended_comes_from_the_log
        ; test_case "failed calls are counted by class" `Quick test_failed_calls_are_counted_by_class
        ; test_case "only Tool_call rows are calls" `Quick test_only_tool_call_rows_are_calls
        ] )
    ; ( "turn log"
      , [ test_case "the read starts at the turn open then" `Quick
            test_the_turn_log_read_starts_at_the_turn_open_then
        ] )
    ]
;;

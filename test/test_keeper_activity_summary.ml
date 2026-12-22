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

(* The ledger stamps a call when it ends: a late row of turn 4 is newer than
   turn 5's rows. Turn 6 is still compared with turn 5. *)
let test_rows_out_of_turn_order_do_not_change_the_previous_turn () =
  let before =
    [ row ~turn:4 ~digest:"x" ~ts:80.0 "jira_search"
    ; row ~turn:5 ~digest:"a" ~ts:85.0 "jira_search"
    ; row ~turn:4 ~digest:"y" ~ts:90.0 "jira_search"
    ]
  in
  let summary = count ~before [ row ~turn:6 ~digest:"a" ~ts:110.0 "jira_search" ] in
  check int "turn 6 repeats turn 5" 1 (repeated_of (nth_turn summary 0) "jira_search")
;;

(* Turn 11 only answered: turn 12 is compared with turn 10, the nearest
   lower turn that called. *)
let test_a_turn_without_calls_does_not_break_a_loop () =
  let summary =
    count
      [ row ~turn:10 ~digest:"a" ~ts:110.0 "jira_search"
      ; row ~turn:12 ~digest:"a" ~ts:130.0 "jira_search"
      ]
  in
  check int "turn 12 repeats turn 10" 1 (repeated_of (nth_turn summary 1) "jira_search")
;;

let test_a_keeper_made_again_keeps_its_turns_apart () =
  let summary =
    count
      ~logged:[ logged ~opened_at:105.0 (turn_ref ~trace:"trace-2" 1) ]
      [ row ~trace:"trace-1" ~turn:1 ~digest:"a" ~ts:110.0 "read"
      ; row ~trace:"trace-2" ~turn:1 ~digest:"a" ~ts:150.0 "read"
      ]
  in
  check int "two turns numbered 1" 2 (List.length summary.turns);
  check int "a trace's first turn repeats nothing" 0 (repeated_of (nth_turn summary 1) "read");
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

(* What the summary reads around a window. *)
let assemble ?(truncated = false) ?(ledger_from = Some 0.0) entries =
  let before_until = ref None in
  let log_read = ref None in
  let result =
    Summary.assemble ~keeper:"alpha" ~from_:100.0 ~until:200.0
      ~window:{ entries; truncated; ledger_from }
      ~read_before:(fun ~until ->
        before_until := Some until;
        Ok [ row ~turn:1 ~digest:"a" ~ts:90.0 "jira_search" ])
      ~read_log:(fun ~since ~turns ->
        log_read := Some (since, List.map Ids.Turn_ref.absolute_turn turns);
        Ok [])
  in
  match result with
  | Ok summary -> summary, !before_until, !log_read
  | Error (_ : unit) -> fail "the fixture readers do not fail"
;;

let test_a_window_without_calls_reads_nothing_more () =
  let (_ : Summary.t), before, log = assemble [] in
  check (option (float 0.0)) "no rows before" None before;
  check bool "no turn log" true (Option.is_none log);
  let (_ : Summary.t), before, log =
    assemble [ row ~turn:1 ~kind:"lifecycle_event" ~ts:150.0 "vision_candidate" ]
  in
  check (option (float 0.0)) "a lifecycle row is no call" None before;
  check bool "still no turn log" true (Option.is_none log)
;;

(* The window is [100, 200). The counts are of [counted_from, until). *)
let test_the_counted_period_starts_where_counting_could () =
  let counted ?truncated ?ledger_from entries =
    let summary, _, _ = assemble ?truncated ?ledger_from entries in
    summary.Summary.counted_from
  in
  let calls = [ row ~turn:1 ~ts:140.0 "jira_search"; row ~turn:1 ~ts:150.0 "jira_get" ] in
  check (float 0.0) "a whole window counts from its start" 100.0 (counted calls);
  check (float 0.0) "a cut window counts from its oldest row read" 140.0 (counted ~truncated:true calls);
  check (float 0.0) "nothing before the ledger's oldest row" 120.0 (counted ~ledger_from:(Some 120.0) calls);
  check (float 0.0) "an older ledger does not move the start" 100.0 (counted ~ledger_from:(Some 50.0) calls);
  check (float 0.0) "a ledger newer than the window ends at until" 200.0 (counted ~ledger_from:(Some 300.0) []);
  check (float 0.0) "an empty ledger counts from the start" 100.0 (counted ~ledger_from:None [])
;;

(* The limit cut the window's oldest rows: what came before is read up to the
   oldest call that is left, not up to from. *)
let test_a_cut_window_reads_before_its_oldest_call () =
  let summary, before, log =
    assemble ~truncated:true
      [ row ~turn:1 ~kind:"lifecycle_event" ~ts:140.0 "vision_candidate"
      ; row ~turn:2 ~digest:"a" ~ts:150.0 "jira_search"
      ; row ~turn:3 ~digest:"a" ~ts:160.0 "jira_search"
      ]
  in
  check (option (float 0.0)) "up to the oldest call" (Some 150.0) before;
  check bool "the turn log from that call, for the turns the calls name" true
    (log = Some (150.0, [ 2; 3 ]));
  check int "turn 2 repeats turn 1 read before it" 1 (repeated_of (nth_turn summary 0) "jira_search")
;;

(* A turn log on disk, removed after [f]. *)
let with_turn_log f =
  let dir = Filename.temp_dir "activity-turns" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () ->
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
    let (_ : int) = append (Turn_log.Log_started { id = log_id; at = 1.0; mark }) in
    let opened ?trace at n =
      append
        (Turn_log.Opened
           { at; turn_ref = turn_ref ?trace n; runtime = "test"; task = No_task; stimuli = []; baseline = mark })
    in
    let closed at turn outcome =
      let (_ : int) =
        append (Turn_log.Closed { turn; at; outcome; after = mark; unattributed = []; own = [] })
      in
      ()
    in
    let read ?(until = 1000.0) ?(turns = []) since =
      match Turns.read ~path ~since ~until ~turns with
      | Ok logged ->
        List.map
          (fun (turn_ref, (logged : Turns.logged)) ->
            ( Ids.Turn_ref.absolute_turn turn_ref
            , match logged.closed with
              | Some outcome -> Masc.Keeper_turn_log_codec.outcome_token outcome
              | None -> "open" ))
          logged
      | Error error -> fail (Turns.error_to_string error)
    in
    f ~dir ~opened ~closed ~read)
;;

let turns_read = list (pair int string)

(* Two closed turns and an open one. A read from a time inside the second
   turn starts at its [Opened] line. *)
let test_the_turn_log_read_starts_at_the_turn_open_then () =
  with_turn_log (fun ~dir ~opened ~closed ~read ->
    closed 20.0 (opened 10.0 1) Turn_log.Completed;
    closed 40.0 (opened 30.0 2) Turn_log.Errored;
    let (_ : int) = opened 50.0 3 in
    let turns = [ turn_ref 2; turn_ref 3 ] in
    check turns_read "from inside turn 2" [ 2, "errored"; 3, "open" ] (read ~turns 35.0);
    check turns_read "before every turn reads from the start"
      [ 1, "completed"; 2, "errored"; 3, "open" ] (read ~turns 5.0);
    check turns_read "before the log started reads from the start"
      [ 1, "completed"; 2, "errored"; 3, "open" ] (read ~turns 0.5);
    check turns_read "a turn opened at until is past the window"
      [ 1, "completed"; 2, "errored" ] (read ~turns ~until:50.0 5.0);
    match
      Turns.read ~path:(Filename.concat dir "missing.jsonl") ~since:1.0 ~until:1000.0
        ~turns:[ turn_ref 1 ]
    with
    | Ok [] -> ()
    | Ok (_ :: _) -> fail "no log is no turns"
    | Error error -> fail (Turns.error_to_string error))
;;

(* The Keeper was made again under the same name and kept its log. Turn 1 of
   trace-1 was cancelled and its call stamped after trace-2's turn opened:
   the line of trace-2, which the window does not name, is not the start. *)
let test_a_line_of_another_trace_is_not_the_start () =
  with_turn_log (fun ~dir:_ ~opened ~closed ~read ->
    closed 20.0 (opened 10.0 1) Turn_log.Cancelled;
    let (_ : int) = opened ~trace:"trace-2" 30.0 1 in
    check turns_read "the cancelled turn is read"
      [ 1, "cancelled"; 1, "open" ] (read ~turns:[ turn_ref 1 ] 35.0);
    check turns_read "no turns read nothing" [] (read 35.0))
;;

(* Turn 1 was cancelled while a call ran; the call ended and was stamped
   after turn 2 opened. The window's oldest call is that late one, so the
   read walks back past turn 2 to turn 1's line by its number. *)
let test_a_late_call_takes_the_read_back_to_its_turn () =
  with_turn_log (fun ~dir:_ ~opened ~closed ~read ->
    closed 20.0 (opened 10.0 1) Turn_log.Cancelled;
    let (_ : int) = opened 30.0 2 in
    check turns_read "the cancelled turn is read"
      [ 1, "cancelled"; 2, "open" ] (read ~turns:[ turn_ref 1; turn_ref 2 ] 35.0);
    check turns_read "without its number the read starts at the turn open then"
      [ 2, "open" ] (read ~turns:[ turn_ref 2 ] 35.0))
;;

(* A line that does not decode refuses the read when the window holds it, by
   where the first such line starts. One before the turn the window starts in
   is not read, and one of a turn opened at or after until is past it. *)
let test_only_a_line_the_window_holds_refuses () =
  let read_with_broken broken =
    with_turn_log (fun ~dir ~opened ~closed ~read:_ ->
      let path = Turn_store.path_for_keepers_dir ~keepers_dir:dir ~keeper_id:"alpha" in
      let closed_at =
        List.map
          (fun n ->
             let start = float_of_int (20 * n) in
             let turn = opened start n in
             let at = Option.get (Fs_compat.file_size path) in
             closed (start +. 10.0) turn Turn_log.Completed;
             n, at)
          [ 1; 2; 3; 4 ]
      in
      List.iter
        (fun n ->
           Out_channel.with_open_gen [ Open_wronly; Open_binary ] 0o600 path (fun channel ->
             Out_channel.seek channel (Int64.of_int (List.assoc n closed_at));
             Out_channel.output_char channel 'x'))
        broken;
      match Turns.read ~path ~since:45.0 ~until:80.0 ~turns:[ turn_ref 2; turn_ref 3 ] with
      | Ok logged ->
        Ok (List.map (fun (turn_ref, (_ : Turns.logged)) -> Ids.Turn_ref.absolute_turn turn_ref) logged)
      | Error (Turns.Line_undecodable { offset }) ->
        Error (List.find_map (fun (n, at) -> if at = offset then Some n else None) closed_at)
      | Error ((Turns.Log_unread _ | Turns.Log_moved) as error) -> fail (Turns.error_to_string error))
  in
  List.iter
    (fun (what, broken, expected) ->
       check (result (list int) (option int)) what expected (read_with_broken broken))
    [ "no broken line", [], Ok [ 2; 3 ]
    ; "turn 1's end, before the window", [ 1 ], Ok [ 2; 3 ]
    ; "turn 4's end, past the window", [ 4 ], Ok [ 2; 3 ]
    ; "turn 2's end", [ 2 ], Error (Some 2)
    ; "turn 3's end", [ 3 ], Error (Some 3)
    ; "the first of two", [ 2; 3 ], Error (Some 2)
    ]
;;

(* More lines than one locked read takes lie between the end and the line the
   read starts at: the read carries on from where the last one stopped. The
   turns opened at or after until are not of the window. *)
let test_the_walk_back_goes_past_one_locked_read () =
  with_turn_log (fun ~dir:_ ~opened ~closed ~read ->
    closed 20.0 (opened 10.0 1) Turn_log.Completed;
    let later = Turn_store.scan_window_rows in
    for n = 2 to later + 1 do
      let at = 100.0 +. float_of_int n in
      closed (at +. 0.5) (opened at n) Turn_log.Completed
    done;
    check turns_read "only the turn that held the window"
      [ 1, "completed" ] (read ~until:60.0 ~turns:[ turn_ref 1 ] 15.0))
;;

let () =
  run
    "keeper_activity_summary"
    [ ( "count"
      , [ test_case "a call the previous turn sent is repeated" `Quick
            test_a_call_the_previous_turn_sent_is_repeated
        ; test_case "the window's first turn is compared with the turn before it" `Quick
            test_the_first_turn_is_compared_with_the_turn_before_the_window
        ; test_case "rows out of turn order do not change the previous turn" `Quick
            test_rows_out_of_turn_order_do_not_change_the_previous_turn
        ; test_case "a turn without calls does not break a loop" `Quick
            test_a_turn_without_calls_does_not_break_a_loop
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
        ; test_case "a late call takes the read back to its turn" `Quick
            test_a_late_call_takes_the_read_back_to_its_turn
        ; test_case "only a line the window holds refuses" `Quick
            test_only_a_line_the_window_holds_refuses
        ; test_case "the walk back goes past one locked read" `Quick
            test_the_walk_back_goes_past_one_locked_read
        ; test_case "a line of another trace is not the start" `Quick
            test_a_line_of_another_trace_is_not_the_start
        ] )
    ; ( "assemble"
      , [ test_case "a window without calls reads nothing more" `Quick
            test_a_window_without_calls_reads_nothing_more
        ; test_case "a cut window reads before its oldest call" `Quick
            test_a_cut_window_reads_before_its_oldest_call
        ; test_case "the counted period starts where counting could" `Quick
            test_the_counted_period_starts_where_counting_could
        ] )
    ]
;;

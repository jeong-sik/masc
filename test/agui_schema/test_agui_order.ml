(* The order checker accepts the streams AG-UI 1.0 allows and names the rule
   each other stream breaks first. *)

open Agui_order

let frame kind fields = `Assoc (("type", `String kind) :: fields)
let started = frame "RUN_STARTED" []
let finished = frame "RUN_FINISHED" []
let failed = frame "RUN_ERROR" []
let custom = frame "CUSTOM" []
let message kind id = frame ("TEXT_MESSAGE_" ^ kind) [ "messageId", `String id ]
let reasoning kind id = frame ("REASONING_" ^ kind) [ "messageId", `String id ]
let reasoning_message kind id = frame ("REASONING_MESSAGE_" ^ kind) [ "messageId", `String id ]
let tool kind id = frame ("TOOL_CALL_" ^ kind) [ "toolCallId", `String id ]
let item family id = { family; id }

let violation =
  Alcotest.testable
    (fun ppf { index; rule } -> Format.fprintf ppf "frame %d: %s" index (rule_to_string rule))
    ( = )

let accepts name frames =
  Alcotest.test_case name `Quick (fun () ->
    Alcotest.(check (result unit violation)) name (Ok ()) (check frames))

let refuses name ~index rule frames =
  Alcotest.test_case name `Quick (fun () ->
    Alcotest.(check (result unit violation)) name (Error { index; rule }) (check frames))

let accepted =
  [ accepts "a run with every item opened and closed"
      [ started; custom; message "START" "m1"; message "CONTENT" "m1"; message "END" "m1"
      ; reasoning "START" "r1"; reasoning_message "START" "rm1"
      ; reasoning_message "CONTENT" "rm1"; reasoning_message "END" "rm1"; reasoning "END" "r1"
      ; tool "START" "t1"; tool "ARGS" "t1"; tool "END" "t1"; finished ]
  ; accepts "RUN_ERROR first: a run that failed before it began" [ failed ]
  ; accepts "RUN_ERROR after RUN_FINISHED" [ started; finished; failed ]
  ; accepts "a new run after a closed one" [ started; finished; started; failed; started; finished ]
  ; accepts "a failed run may leave items open" [ started; tool "START" "t1"; failed ]
  ; accepts "a MESSAGES_SNAPSHOT inside a run, before and after live items"
      [ started; frame "MESSAGES_SNAPSHOT" []; message "START" "m1"; message "END" "m1"
      ; frame "MESSAGES_SNAPSHOT" []; finished ]
  ; accepts "ids are per family" [ started; message "START" "x"; tool "START" "x"
                                   ; tool "END" "x"; message "END" "x"; finished ]
  ]

let refused =
  [ refuses "a CUSTOM first" ~index:0 Starts_with_another_event [ custom; started; finished ]
  ; refuses "RUN_STARTED inside a run" ~index:1 Run_started_while_active [ started; started ]
  ; refuses "an open id opened" ~index:2 (Opened_while_open (item Tool_call "t1"))
      [ started; tool "START" "t1"; tool "START" "t1" ]
  ; refuses "a closed id opened again" ~index:3 (Opened_again (item Text_message "m1"))
      [ started; message "START" "m1"; message "END" "m1"; message "START" "m1" ]
  ; refuses "content for an id never opened" ~index:1 (Not_open (item Text_message "m1"))
      [ started; message "CONTENT" "m1" ]
  ; refuses "an end for a closed id" ~index:3 (Not_open (item Tool_call "t1"))
      [ started; tool "START" "t1"; tool "END" "t1"; tool "END" "t1" ]
  ; refuses "a span ended that never opened" ~index:1 (Not_open (item Reasoning_span "r1"))
      [ started; reasoning "END" "r1" ]
  ; refuses "RUN_FINISHED with items open" ~index:3
      (Open_at_run_finished [ item Reasoning_span "r1"; item Tool_call "t1" ])
      [ started; reasoning "START" "r1"; tool "START" "t1"; finished ]
  ; refuses "a CUSTOM after RUN_FINISHED" ~index:2 After_run_finished [ started; finished; custom ]
  ; refuses "RUN_FINISHED twice" ~index:2 After_run_finished [ started; finished; finished ]
  ; refuses "RUN_FINISHED after RUN_ERROR" ~index:2 After_run_error [ started; failed; finished ]
  ; refuses "a response cut before its end" ~index:2 Ends_with_run_open [ started; custom ]
  ; refuses "an empty response" ~index:0 Ends_with_run_open []
  ; refuses "a MESSAGES_SNAPSHOT first" ~index:0 Starts_with_another_event
      [ frame "MESSAGES_SNAPSHOT" []; started; finished ]
  ; refuses "a MESSAGES_SNAPSHOT after RUN_FINISHED" ~index:2 After_run_finished
      [ started; finished; frame "MESSAGES_SNAPSHOT" [] ]
  ; refuses "a type with no order rule" ~index:1 (Unknown_type "STATE_SNAPSHOT")
      [ started; frame "STATE_SNAPSHOT" []; finished ]
  ; refuses "an item frame without its id" ~index:1 Missing_id
      [ started; frame "TOOL_CALL_START" []; finished ]
  ; refuses "a JSON value that is not a frame" ~index:0 Not_a_frame [ `List [] ]
  ]

let sse_events =
  Alcotest.(result (list (pair (option string) string)) string)

let read text =
  Result.map (List.map (fun (id, json) -> id, Yojson.Safe.to_string json)) (frames_of_sse text)

let sse =
  [ Alcotest.test_case "events, ids, comments and multi-line data" `Quick (fun () ->
      Alcotest.check sse_events "events"
        (Ok [ Some "1:0", {|{"a":1}|}; None, {|{"b":[1,2]}|} ])
        (read ": keepalive\n\nid: 1:0\ndata: {\"a\":1}\n\ndata:{\"b\":\r\ndata: [1,2]}\r\n\n: tail\n"))
  ; Alcotest.test_case "EOF discards data without a blank line" `Quick (fun () ->
      let started = "data: {\"type\":\"RUN_STARTED\"}\n\n" in
      let finished = "data: {\"type\":\"RUN_FINISHED\"}" in
      let check_response name suffix expected =
        match frames_of_sse (started ^ finished ^ suffix) with
        | Ok frames ->
          Alcotest.(check (result unit violation)) name expected (check (List.map snd frames))
        | Error detail -> Alcotest.fail detail
      in
      List.iter (fun suffix ->
        check_response "truncated run end" suffix (Error { index = 1; rule = Ends_with_run_open }))
        [ ""; "\n" ];
      check_response "complete run end" "\n\n" (Ok ()))
  ; Alcotest.test_case "data that is not JSON" `Quick (fun () ->
      match frames_of_sse "id: 4:0\ndata: {\n\n" with
      | Ok _ -> Alcotest.fail "read broken data"
      | Error detail ->
        Alcotest.(check bool) "names the event" true
          (String.starts_with ~prefix:"event 4:0:" detail))
  ]

let () =
  Alcotest.run "agui_order"
    [ "accepted streams", accepted; "refused streams", refused; "SSE", sse ]

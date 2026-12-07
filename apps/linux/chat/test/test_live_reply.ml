(* Live_reply against the recorded responses and hand-made frames; the same
   cases as apps/apple/MascClient/Tests/LiveReplyTests.swift. *)

open Masc_desktop_chat

let decoded json =
  match Keeper_chat_wire_j.frame_of_string json with
  | frame -> frame
  | exception Atdgen_runtime.Oj_run.Error message -> Alcotest.failf "%s: %s" json message

let apply_all frames = List.fold_left Live_reply.apply Live_reply.empty frames

let reply name =
  Fixtures.frames ~name (Fixtures.response name)
  |> List.map (fun (received : Received_frame.t) -> received.frame)
  |> apply_all

let masc = {|"threadId":"keeper:imp","runId":"r"|}

let text delta ~generation ~scope =
  decoded
    (Printf.sprintf
       {|{"type":"TEXT_MESSAGE_CONTENT","timestamp":1,"messageId":"m","delta":%S,"metadata":{"masc":{%s,"textResponse":{"content_generation":%d,"stream_scope":%d}}}}|}
       delta masc generation scope)

(* Text the server writes itself: no response. *)
let server delta =
  decoded
    (Printf.sprintf
       {|{"type":"TEXT_MESSAGE_CONTENT","timestamp":1,"messageId":"m","delta":%S,"metadata":{"masc":{%s}}}|}
       delta masc)

(* A delta that names only its provider scope: the older format. *)
let scope_only delta ~scope =
  decoded
    (Printf.sprintf
       {|{"type":"TEXT_MESSAGE_CONTENT","timestamp":1,"messageId":"m","delta":%S,"metadata":{"masc":{%s,"textStreamScope":%d}}}|}
       delta masc scope)

let custom ?(value = "{}") name =
  decoded
    (Printf.sprintf
       {|{"type":"CUSTOM","timestamp":1,"name":"masc.%s","value":%s,"metadata":{"masc":{%s}}}|}
       name value masc)

let tool kind ~scope ~block ?(extra = "") () =
  decoded
    (Printf.sprintf
       {|{"type":"%s","timestamp":1,"toolCallId":"t%d-%d"%s,"metadata":{"masc":{%s,"toolStreamScope":%d,"toolCallBlockIndex":%d}}}|}
       kind scope block extra masc scope block)

let finished =
  {|{"type":"RUN_FINISHED","timestamp":1,"threadId":"keeper:imp","runId":"r","outcome":{"type":"success"}}|}

let run_end =
  Alcotest.testable
    (fun ppf -> function
      | Live_reply.Finished -> Format.pp_print_string ppf "Finished"
      | Cancelled -> Format.pp_print_string ppf "Cancelled"
      | Failed message -> Format.fprintf ppf "Failed %S" message)
    ( = )

let tool_state =
  Alcotest.testable
    (fun ppf -> function
      | Live_reply.Running -> Format.pp_print_string ppf "Running"
      | Awaiting_result -> Format.pp_print_string ppf "Awaiting_result"
      | Unfinished -> Format.pp_print_string ppf "Unfinished")
    ( = )

let states live = List.map (fun (tool : Live_reply.tool) -> tool.state) (Live_reply.tools live)
let check_states name expected live = Alcotest.(check (list tool_state)) name expected (states live)

let a_whole_turn () =
  let name = "one_turn.sse" in
  let deltas =
    Fixtures.frames ~name (Fixtures.response name)
    |> List.filter_map (fun (received : Received_frame.t) ->
           match received.frame with
           | Keeper_chat_wire_t.Text_message_content content -> Some content.delta
           | Run_started _ | Run_finished _ | Run_error _ | Text_message_start _
           | Text_message_end _ | Reasoning_start _ | Reasoning_message_start _
           | Reasoning_message_content _ | Reasoning_message_end _ | Reasoning_end _
           | Tool_call_start _ | Tool_call_args _ | Tool_call_end _ | Messages_snapshot _
           | Custom _ ->
             None)
  in
  let live = reply name in
  Alcotest.(check bool) "has deltas" true (deltas <> []);
  Alcotest.(check string) "text is every delta" (String.concat "" deltas) (Live_reply.text live);
  Alcotest.(check (option run_end)) "finished" (Some Finished) (Live_reply.run_end live)

(* The TUI's rules for the recorded fixtures (fleet_store.ml): a provider
   retry keeps only the answer after it, and a second turn of the run
   replaces what the first streamed. *)
let retry_and_second_turn () =
  let retried = reply "provider_retry.sse" in
  Alcotest.(check string) "retry keeps the last answer" "Two files." (Live_reply.text retried);
  check_states "the retried attempt's tool is unfinished" [ Unfinished ] retried;
  let two_turns = reply "continuation_two_turns.sse" in
  Alcotest.(check string) "second turn's text" "Build passed." (Live_reply.text two_turns);
  Alcotest.(check string) "second turn's thinking" "The build finished."
    (Live_reply.thinking two_turns)

(* Every recorded response ends the live reply, and the ends match the
   file names. *)
let every_response_ends () =
  List.iter
    (fun (name, expected) ->
      Alcotest.(check bool) (name ^ " ends") true
        (match Live_reply.run_end (reply name) with
         | Some end_ -> expected end_
         | None -> false))
    [
      ("one_turn.sse", ( = ) Live_reply.Finished);
      ("continuation_two_turns.sse", ( = ) Live_reply.Finished);
      ("provider_retry.sse", ( = ) Live_reply.Finished);
      ("cancelled_in_queue.sse", ( = ) Live_reply.Cancelled);
      ("cancelled_after_gate_turn.sse", ( = ) Live_reply.Cancelled);
      ("cancelled_after_cut_turn.sse", ( = ) Live_reply.Cancelled);
      ( "failed_in_turn.sse",
        function
        | Live_reply.Failed _ -> true
        | Finished | Cancelled -> false );
    ]

let earlier_response_dropped () =
  let live =
    apply_all
      [ text "a" ~generation:1 ~scope:0; text "b" ~generation:1 ~scope:1;
        text "late" ~generation:1 ~scope:0 ]
  in
  Alcotest.(check string) "late bytes of an earlier response go" "ab" (Live_reply.text live)

(* Server text is kept and leaves the admitted response in place. A bare
   textStreamScope is the older format: its bytes are not server text, so
   the frame is unreadable and its bytes go. *)
let server_text_and_bare_scope () =
  let live =
    apply_all
      [ text "a" ~generation:1 ~scope:1; server "b"; text "late" ~generation:1 ~scope:0 ]
  in
  Alcotest.(check string) "server text is kept; an earlier response still goes" "ab"
    (Live_reply.text live);
  let live = Live_reply.apply live (scope_only "c" ~scope:3) in
  Alcotest.(check string) "a bare scope adds no bytes" "ab" (Live_reply.text live);
  Alcotest.(check int) "a bare scope is unreadable" 1 (List.length (Live_reply.unreadable live))

let new_attempt () =
  let live =
    apply_all
      [ text "failed try" ~generation:1 ~scope:1;
        custom "KEEPER_RUNTIME_ATTEMPT_STARTED" ~value:{|{"attempt_index":2}|} ]
  in
  Alcotest.(check string) "a new attempt clears the text" "" (Live_reply.text live);
  let live =
    List.fold_left Live_reply.apply live
      [ text "late byte" ~generation:1 ~scope:1; text "answer" ~generation:2 ~scope:0 ]
  in
  Alcotest.(check string) "the retired attempt's response stays closed" "answer"
    (Live_reply.text live)

let tools_by_occurrence () =
  let live =
    apply_all
      [ tool "TOOL_CALL_START" ~scope:1 ~block:0 ~extra:{|,"toolCallName":"shell"|} ();
        tool "TOOL_CALL_ARGS" ~scope:1 ~block:0 ~extra:{|,"delta":"{\"cmd\":"|} ();
        tool "TOOL_CALL_ARGS" ~scope:1 ~block:0 ~extra:{|,"delta":"\"l\"}"|} () ]
  in
  let arguments live =
    List.map (fun (tool : Live_reply.tool) -> tool.arguments) (Live_reply.tools live)
  in
  Alcotest.(check (list string)) "arguments append" [ {|{"cmd":"l"}|} ] (arguments live);
  let live =
    List.fold_left Live_reply.apply live
      [ custom "KEEPER_TOOL_CALL_ARGS_REPLACED"
          ~value:
            (Printf.sprintf
               {|{%s,"toolStreamScope":1,"toolCallBlockIndex":0,"toolCallId":"t1-0","snapshot":"{\"cmd\":\"ls\"}"}|}
               masc);
        tool "TOOL_CALL_END" ~scope:1 ~block:0 () ]
  in
  Alcotest.(check (list string)) "a snapshot replaces them" [ {|{"cmd":"ls"}|} ] (arguments live);
  check_states "ended, waiting for its result" [ Awaiting_result ] live;
  let live =
    Live_reply.apply live (tool "TOOL_CALL_START" ~scope:2 ~block:0 ~extra:{|,"toolCallName":"read"|} ())
  in
  check_states "a later scope retires the earlier pending call" [ Unfinished; Running ] live;
  let live = Live_reply.apply live (decoded finished) in
  check_states "the run's end retires the rest" [ Unfinished; Unfinished ] live;
  let live = Live_reply.apply live (text "after the end" ~generation:9 ~scope:0) in
  Alcotest.(check string) "frames after the end change nothing" "" (Live_reply.text live)

let second_start_moves_to_end () =
  let live =
    apply_all
      [ tool "TOOL_CALL_START" ~scope:1 ~block:0 ~extra:{|,"toolCallName":"a"|} ();
        tool "TOOL_CALL_ARGS" ~scope:1 ~block:0 ~extra:{|,"delta":"x"|} ();
        tool "TOOL_CALL_START" ~scope:1 ~block:1 ~extra:{|,"toolCallName":"b"|} ();
        tool "TOOL_CALL_START" ~scope:1 ~block:0 ~extra:{|,"toolCallName":"a"|} () ]
  in
  check_states "calls of one scope are one batch: none retires another" [ Running; Running ] live;
  Alcotest.(check (list string)) "order" [ "b"; "a" ]
    (List.map (fun (tool : Live_reply.tool) -> tool.name) (Live_reply.tools live));
  Alcotest.(check (list string)) "started again from nothing" [ ""; "" ]
    (List.map (fun (tool : Live_reply.tool) -> tool.arguments) (Live_reply.tools live))

let unreadable_value_kept () =
  let live = apply_all [ custom "KEEPER_TOOL_CALL_ARGS_REPLACED" ~value:{|{"snapshot":1}|} ] in
  Alcotest.(check int) "kept, not dropped" 1 (List.length (Live_reply.unreadable live))

let cancelled_is_no_error () =
  let cancelled =
    apply_all
      [ decoded
          {|{"type":"RUN_FINISHED","timestamp":1,"threadId":"keeper:imp","runId":"r","outcome":{"type":"cancelled"}}|} ]
  in
  Alcotest.(check (option run_end)) "cancelled" (Some Cancelled) (Live_reply.run_end cancelled);
  let failed =
    apply_all [ decoded {|{"type":"RUN_ERROR","timestamp":1,"message":"boom","code":"x"}|} ]
  in
  Alcotest.(check (option run_end)) "failed" (Some (Failed "boom")) (Live_reply.run_end failed)

(* A new turn starts from nothing: unlike a new attempt it closes no
   response, so the next turn's first response is kept whatever its number. *)
let new_turn () =
  let live = apply_all [ text "first turn" ~generation:5 ~scope:1; custom "KEEPER_TURN_STARTED" ] in
  Alcotest.(check string) "cleared" "" (Live_reply.text live);
  let live = Live_reply.apply live (text "second turn" ~generation:1 ~scope:0) in
  Alcotest.(check string) "kept" "second turn" (Live_reply.text live)

let () =
  Alcotest.run "live_reply"
    [
      ( "fixtures",
        [
          Alcotest.test_case "a whole turn" `Quick a_whole_turn;
          Alcotest.test_case "retry and second turn" `Quick retry_and_second_turn;
          Alcotest.test_case "every response ends" `Quick every_response_ends;
        ] );
      ( "rules",
        [
          Alcotest.test_case "earlier response" `Quick earlier_response_dropped;
          Alcotest.test_case "server text and bare scope" `Quick server_text_and_bare_scope;
          Alcotest.test_case "new attempt" `Quick new_attempt;
          Alcotest.test_case "tools by occurrence" `Quick tools_by_occurrence;
          Alcotest.test_case "second start" `Quick second_start_moves_to_end;
          Alcotest.test_case "unreadable value" `Quick unreadable_value_kept;
          Alcotest.test_case "cancelled" `Quick cancelled_is_no_error;
          Alcotest.test_case "new turn" `Quick new_turn;
        ] );
    ]

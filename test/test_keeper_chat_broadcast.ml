module B = Masc.Keeper_chat_broadcast
module E = Masc.Keeper_chat_events
module P = Server_keeper_chat_agui_projection

let yojson_testable =
  Alcotest.testable
    (fun fmt json -> Format.fprintf fmt "%s" (Yojson.Safe.to_string json))
    ( = )

let fields_without_ts_unix json =
  match json with
  | `Assoc fields ->
      (match List.assoc_opt "ts_unix" fields with
       | Some (`Float _) -> ()
       | _ -> Alcotest.fail "ts_unix missing or not a float");
      List.remove_assoc "ts_unix" fields
  | _ -> Alcotest.fail "expected assoc payload"

let test_operation_event_has_singular_identity () =
  let event =
    Ag_ui.text_message_content
      ~timestamp:13.0
      ~thread_id:"keeper:fixture-keeper"
      ~message_id:"keeper-message-run-1-1-server"
      ~delta:"live" ()
  in
  let fields =
    B.operation_event_to_json
      ~keeper_name:"fixture-keeper"
      ~operation_id:"kmsg-operation-1"
      ~position:None
      ~event
    |> fields_without_ts_unix
  in
  Alcotest.(check (option yojson_testable))
    "operation id"
    (Some (`String "kmsg-operation-1"))
    (List.assoc_opt "operation_id" fields);
  Alcotest.(check (list string))
    "closed envelope keys"
    [ "ag_ui_event"; "name"; "operation_id"; "type" ]
    (fields |> List.map fst |> List.sort String.compare)
;;

let project ~seq state event =
  P.project ~seq ~timestamp:12.0 ~redact_text:Fun.id state event

let projected_exn = function
  | _, [ (_, event) ] -> event
  | _, frames -> Alcotest.failf "expected one AG-UI frame, got %d" (List.length frames)

let test_projection_positions_frames_by_seq () =
  let positions (_, frames) =
    List.map (fun (position, _) -> Chat_frame_position.to_sse_id position) frames in
  let state, started =
    project ~seq:5 P.initial (E.Run_started { run_id = "run-p"; thread_id = "keeper:p" }) in
  Alcotest.(check (list string)) "the event's seq, index 0" [ "5:0" ]
    (positions (state, started));
  Alcotest.(check (list string)) "an event with no frame has no position" []
    (positions (project ~seq:6 state (E.Link_block
       { url = "https://example.invalid"; title = "t"; description = None; image = None })))

let frame_json (_, event) = Ag_ui.event_to_json event
let str key json = Yojson.Safe.Util.(member key json |> to_string_option)
let masc_str key json = Yojson.Safe.Util.(json |> member "metadata" |> member "masc" |> member key |> to_string_option)

(* What a projected event shows on the wire: each frame's position, type
   (a CUSTOM's name) and messageId. *)
let frame_summary (_, frames) =
  List.map
    (fun ((position, _) as frame) ->
      let json = frame_json frame in
      let kind =
        match str "type" json with
        | Some "CUSTOM" -> Option.value ~default:"CUSTOM ?" (str "name" json)
        | Some kind -> kind
        | None -> "?"
      in
      Printf.sprintf "%s %s %s" (Chat_frame_position.to_sse_id position) kind
        (Option.value ~default:"-" (str "messageId" json)))
    frames

(* One provider response is one message, opened by its first text and
   closed by the next response's text, the journal's Text_message_end or the
   turn's end (RFC-agui-1-0-conformance D2). *)
let test_projection_opens_a_message_per_response () =
  let state, _ =
    project ~seq:0 P.initial
      (E.Run_started
         { run_id = "run-1"; thread_id = "keeper-consumer:fixture-keeper" })
  in
  let state, message_started =
    project ~seq:1 state
      (E.Text_message_start
         { message_id = "message-1"; role = E.Assistant })
  in
  Alcotest.(check (list string)) "the route's per-turn message has no frame" []
    (frame_summary (state, message_started));
  let server = "keeper-message-run-1-0-server" in
  let state, first = project ~seq:2 state (E.Text_delta {text="hello"; response=Unobserved_scope (None)}) in
  Alcotest.(check (list string)) "the first text opens the message"
    [ "2:0 TEXT_MESSAGE_START " ^ server; "2:1 TEXT_MESSAGE_CONTENT " ^ server ]
    (frame_summary (state, first));
  let content = frame_json (List.nth first 1) in
  Alcotest.(check (option string)) "run identity in metadata.masc" (Some "run-1")
    (masc_str "runId" content);
  Alcotest.(check (option string)) "no runId at the top" None (str "runId" content);
  Alcotest.(check (option string)) "text delta" (Some "hello") (str "delta" content);
  let state, more = project ~seq:3 state (E.Text_delta {text=" again"; response=Unobserved_scope (None)}) in
  Alcotest.(check (list string)) "more text of the open message"
    [ "3:0 TEXT_MESSAGE_CONTENT " ^ server ] (frame_summary (state, more));
  let observed : Ag_ui.text_response =
    Observed_response { response_generation = 0; response_scope = 4 } in
  let scoped = "keeper-message-run-1-0-4" in
  let state, next = project ~seq:4 state (E.Text_delta {text="hi"; response=observed}) in
  Alcotest.(check (list string)) "another response closes the open message first"
    [ "4:0 TEXT_MESSAGE_END " ^ server; "4:1 TEXT_MESSAGE_START " ^ scoped
    ; "4:2 TEXT_MESSAGE_CONTENT " ^ scoped ]
    (frame_summary (state, next));
  let _, unobserved = project ~seq:5 state (E.Text_delta {text="!"; response=Unobserved_scope (Some 4)}) in
  Alcotest.(check (list string)) "a journal line with the scope alone names the same response"
    [ "5:0 TEXT_MESSAGE_CONTENT " ^ scoped ] (frame_summary (state, unobserved));
  let _, ended = project ~seq:5 state E.Text_message_end in
  Alcotest.(check (list string)) "the journal's message end closes the open message"
    [ "5:0 TEXT_MESSAGE_END " ^ scoped ] (frame_summary (state, ended));
  let _, finished = project ~seq:6 state (E.Run_finished { run_id = "run-1" }) in
  Alcotest.(check (list string)) "the turn's end closes the open message"
    [ "6:0 TEXT_MESSAGE_END " ^ scoped; "6:1 masc.KEEPER_TURN_FINISHED -" ]
    (frame_summary (state, finished));
  let closed, _ = project ~seq:6 state (E.Event_error { message = "failed" }) in
  Alcotest.(check (list string)) "text after the turn closed has no frame" []
    (frame_summary (project ~seq:7 closed (E.Text_delta {text="late"; response=observed})))

let thinking_response : Ag_ui.response_identity = { response_generation = 0; response_scope = 5 }

let thinking ?(response = Some thinking_response) ?(index = 0) delta =
  E.Agent_core_thinking_delta { response; index; delta }

(* One provider thinking block is one reasoning: its first delta opens it,
   its content block stop closes it. *)
let test_projection_opens_a_reasoning_per_thinking_block () =
  let state, _ =
    project ~seq:0 P.initial
      (E.Run_started
         { run_id = "run-2"; thread_id = "keeper-consumer:fixture-keeper" })
  in
  let block = "keeper-reasoning-run-2-0-5-0" in
  let state, first = project ~seq:1 state (thinking "inspect") in
  Alcotest.(check (list string)) "the first delta opens the reasoning"
    [ "1:0 REASONING_START " ^ block; "1:1 REASONING_MESSAGE_START " ^ block
    ; "1:2 REASONING_MESSAGE_CONTENT " ^ block ]
    (frame_summary (state, first));
  let content = frame_json (List.nth first 2) in
  Alcotest.(check (option string)) "reasoning delta" (Some "inspect") (str "delta" content);
  Alcotest.(check yojson_testable) "the block in metadata.masc"
    (`Assoc [ "content_generation", `Int 0; "stream_scope", `Int 5 ])
    Yojson.Safe.Util.(content |> member "metadata" |> member "masc" |> member "reasoningResponse");
  Alcotest.(check (option string)) "role on the message start" (Some "reasoning")
    (str "role" (frame_json (List.nth first 1)));
  let state, more = project ~seq:2 state (thinking " more") in
  Alcotest.(check (list string)) "more of the same block"
    [ "2:0 REASONING_MESSAGE_CONTENT " ^ block ] (frame_summary (state, more));
  let _, other_block = project ~seq:3 state (thinking ~index:2 "next") in
  let next = "keeper-reasoning-run-2-0-5-2" in
  Alcotest.(check (list string)) "another block closes the open reasoning first"
    [ "3:0 REASONING_MESSAGE_END " ^ block; "3:1 REASONING_END " ^ block
    ; "3:2 REASONING_START " ^ next; "3:3 REASONING_MESSAGE_START " ^ next
    ; "3:4 REASONING_MESSAGE_CONTENT " ^ next ]
    (frame_summary (state, other_block));
  let _, stopped = project ~seq:3 state (E.Agent_core_content_block_stop { index = 0 }) in
  Alcotest.(check (list string)) "its content block stop closes the reasoning"
    [ "3:0 REASONING_MESSAGE_END " ^ block; "3:1 REASONING_END " ^ block; "3:2 masc.KEEPER_CONTENT_BLOCK_STOP -" ]
    (frame_summary (state, stopped));
  let _, other_stop = project ~seq:3 state (E.Agent_core_content_block_stop { index = 1 }) in
  Alcotest.(check (list string)) "another block's stop leaves it open" [ "3:0 masc.KEEPER_CONTENT_BLOCK_STOP -" ]
    (frame_summary (state, other_stop));
  Alcotest.(check (list string)) "a delta without a response has no frame" []
    (frame_summary (project ~seq:3 state (thinking ~response:None "old line")));
  (* Text and thinking of one response share the stream scope: neither closes
     the other. *)
  let _, same_response =
    project ~seq:4 state (E.Text_delta
      {text="hi"; response=Observed_response { response_generation = 0; response_scope = 5 }})
  in
  Alcotest.(check (list string)) "text of the same response leaves the reasoning open"
    [ "4:0 TEXT_MESSAGE_START keeper-message-run-2-0-5"
    ; "4:1 TEXT_MESSAGE_CONTENT keeper-message-run-2-0-5" ]
    (frame_summary (state, same_response));
  let _, other_text =
    project ~seq:4 state (E.Text_delta
      {text="hi"; response=Observed_response { response_generation = 0; response_scope = 4 }})
  in
  Alcotest.(check (list string)) "another response's text closes the open reasoning first"
    [ "4:0 REASONING_MESSAGE_END keeper-reasoning-run-2-0-5-0"
    ; "4:1 REASONING_END keeper-reasoning-run-2-0-5-0"
    ; "4:2 TEXT_MESSAGE_START keeper-message-run-2-0-4"
    ; "4:3 TEXT_MESSAGE_CONTENT keeper-message-run-2-0-4" ]
    (frame_summary (state, other_text))

(* A turn's end and a provider retry close every open item, reasoning first,
   then the message, then the tool calls in start order. *)
let test_projection_closes_open_items () =
  let state, _ =
    project ~seq:0 P.initial
      (E.Run_started { run_id = "run-6"; thread_id = "keeper-consumer:fixture-keeper" })
  in
  let call block_index =
    { E.stream_scope = 1; provider_message_id = None; block_index } in
  let state, _ =
    project ~seq:1 state
      (E.Tool_call_start { occurrence = call 0; tool_call_id = None; tool_call_name = "Read" }) in
  let state, _ =
    project ~seq:2 state
      (E.Tool_call_start { occurrence = call 1; tool_call_id = None; tool_call_name = "Grep" }) in
  let state, _ =
    project ~seq:3 state (E.Tool_call_end { occurrence = call 0; tool_call_id = None }) in
  let state, _ = project ~seq:4 state (E.Text_delta {text="hi"; response=Unobserved_scope (None)}) in
  let state, reasoning_opened = project ~seq:5 state (thinking "why") in
  Alcotest.(check (list string)) "another response's thinking closes the open message first"
    [ "5:0 TEXT_MESSAGE_END keeper-message-run-6-0-server"
    ; "5:1 REASONING_START keeper-reasoning-run-6-0-5-0"
    ; "5:2 REASONING_MESSAGE_START keeper-reasoning-run-6-0-5-0"
    ; "5:3 REASONING_MESSAGE_CONTENT keeper-reasoning-run-6-0-5-0" ]
    (frame_summary (state, reasoning_opened));
  let open_items =
    [ "REASONING_MESSAGE_END keeper-reasoning-run-6-0-5-0"; "REASONING_END keeper-reasoning-run-6-0-5-0"
    ; "TOOL_CALL_END -" ] in
  let without_positions summary =
    List.map (fun line -> String.sub line (String.index line ' ' + 1)
      (String.length line - String.index line ' ' - 1)) summary in
  let retry =
    E.Provider_retry_observed
      { attempt =
          { Runtime_native_tasks.routing_run_id = "routing-6"; runtime_id = "claude"
          ; lane_attempt_index = 0 }
      ; retry =
          { Runtime_claude_api_retry.observation_id = "retry-6"; attempt = 1
          ; max_retries = 3; retry_delay_ms = 500; error_status = Some 529 } } in
  Alcotest.(check (list string)) "a provider retry closes them before its notice"
    (open_items @ [ "masc.KEEPER_PROVIDER_RETRY -" ])
    (without_positions (frame_summary (project ~seq:6 state retry)));
  Alcotest.(check (list string)) "a failed turn closes them before masc.KEEPER_TURN_FAILED"
    (open_items @ [ "masc.KEEPER_TURN_FAILED -" ])
    (without_positions (frame_summary (project ~seq:6 state (E.Event_error { message = "failed" }))));
  let finished, frames = project ~seq:6 state (E.Run_finished { run_id = "run-6" }) in
  Alcotest.(check (list string)) "a finished turn closes them before masc.KEEPER_TURN_FINISHED"
    (open_items @ [ "masc.KEEPER_TURN_FINISHED -" ])
    (without_positions (frame_summary (finished, frames)));
  Alcotest.(check (option string)) "the still-open call is the one ended"
    (Some "keeper-tool-run-6-0-1-1") (str "toolCallId" (frame_json (List.nth frames 2)));
  Alcotest.(check (list string))
    "a turn whose end missed the journal has its items closed before the next turn starts"
    (open_items @ [ "masc.KEEPER_TURN_STARTED -" ])
    (without_positions
       (frame_summary
          (project ~seq:6 state
             (E.Run_started { run_id = "run-7"; thread_id = "keeper-consumer:fixture-keeper" }))))

let test_projection_covers_tool_args () =
  let state, _ =
    project ~seq:0 P.initial
      (E.Run_started
         { run_id = "run-2"; thread_id = "keeper-consumer:fixture-keeper" })
  in
  let _, tool_args =
    project ~seq:1 state
      (E.Tool_call_args
         { occurrence =
             { E.stream_scope = 3
             ; provider_message_id = Some "provider-message-3"
             ; block_index = 7
             }
         ; tool_call_id = Some "tc-1"
         ; delta = "{\"path\":"
         })
  in
  let tool_args = Ag_ui.event_to_json (projected_exn (state, tool_args)) in
  Alcotest.(check (option string)) "tool args event"
    (Some "TOOL_CALL_ARGS")
    (Yojson.Safe.Util.member "type" tool_args |> Yojson.Safe.Util.to_string_option);
  let masc = Yojson.Safe.Util.(tool_args |> member "metadata" |> member "masc") in
  Alcotest.(check (option int)) "tool stream scope in metadata.masc"
    (Some 3)
    (Yojson.Safe.Util.member "toolStreamScope" masc |> Yojson.Safe.Util.to_int_option);
  Alcotest.(check (option int)) "tool block index in metadata.masc"
    (Some 7)
    (Yojson.Safe.Util.member "toolCallBlockIndex" masc |> Yojson.Safe.Util.to_int_option);
  Alcotest.(check (option int)) "no stream scope at the top"
    None
    (Yojson.Safe.Util.member "toolStreamScope" tool_args |> Yojson.Safe.Util.to_int_option);
  Alcotest.(check (option string)) "the server id names the call"
    (Some "keeper-tool-run-2-0-3-7")
    (Yojson.Safe.Util.member "toolCallId" tool_args |> Yojson.Safe.Util.to_string_option);
  Alcotest.(check (option string)) "the provider id in metadata.masc"
    (Some "tc-1")
    (Yojson.Safe.Util.member "providerToolCallId" masc |> Yojson.Safe.Util.to_string_option)

let tool_call_end : E.keeper_chat_event =
  E.Tool_call_end
    { occurrence = { E.stream_scope = 0; provider_message_id = None; block_index = 0 }
    ; tool_call_id = Some "toolu_same"
    }

let tool_call_id_of (state, projected) =
  Yojson.Safe.Util.(Ag_ui.event_to_json (projected_exn (state, projected))
                    |> member "toolCallId" |> to_string)

(* A continuation turn restarts its stream scopes at 0, and a provider may
   reuse its call id, so the turn (its Run_started seq) keeps two calls
   apart (RFC-agui-1-0-conformance D2). *)
let test_tool_call_id_names_the_turn () =
  let started ~seq state =
    fst (project ~seq state
           (E.Run_started { run_id = "run-4"; thread_id = "keeper-consumer:fixture-keeper" }))
  in
  let first = started ~seq:10 P.initial in
  let second = started ~seq:20 first in
  Alcotest.(check string) "first turn" "keeper-tool-run-4-10-0-0"
    (tool_call_id_of (project ~seq:11 first tool_call_end));
  Alcotest.(check string) "second turn" "keeper-tool-run-4-20-0-0"
    (tool_call_id_of (project ~seq:21 second tool_call_end))

let drops_tool_event state =
  match project ~seq:99 state tool_call_end with
  | _, [] -> ()
  | _, _ :: _ -> Alcotest.fail "a tool event outside an open turn got a frame"

let test_tool_event_outside_a_turn_gets_no_frame () =
  drops_tool_event P.initial;
  (* A continuation turn whose Run_started missed the journal: replay meets
     its tool events after the previous turn closed. *)
  let started =
    fst (project ~seq:10 P.initial
           (E.Run_started { run_id = "run-5"; thread_id = "keeper-consumer:fixture-keeper" }))
  in
  drops_tool_event (fst (project ~seq:11 started (E.Run_finished { run_id = "run-5" })));
  drops_tool_event (fst (project ~seq:11 started (E.Event_error { message = "failed" })))

let test_tool_result_ready_projection_has_exact_identity () =
  let state, _ =
    project ~seq:0 P.initial
      (E.Run_started
         { run_id = "run-3"; thread_id = "keeper-consumer:fixture-keeper" })
  in
  let _, ready =
    project ~seq:1 state
      (E.Tool_result_ready
         { occurrence =
             { E.stream_scope = 3
             ; provider_message_id = Some "provider-message-3"
             ; block_index = 7
             }
         ; tool_call_id = Some "tool-use-7"
         ; execution_id = Ids.Execution_id.of_string "exec-7"
         ; is_error = Some true
         })
  in
  let ready = Ag_ui.event_to_json (projected_exn (state, ready)) in
  Alcotest.(check (option string)) "result-ready custom event"
    (Some "masc.KEEPER_TOOL_RESULT_READY")
    (Yojson.Safe.Util.member "name" ready |> Yojson.Safe.Util.to_string_option);
  Alcotest.(check (option bool)) "result-ready carries isError when known"
    (Some true)
    (Yojson.Safe.Util.member "value" ready
     |> Yojson.Safe.Util.member "isError"
     |> Yojson.Safe.Util.to_bool_option);
  Alcotest.(check (option string)) "exact tool identity"
    (Some "tool-use-7")
    (Yojson.Safe.Util.member "value" ready
     |> Yojson.Safe.Util.member "toolCallId"
     |> Yojson.Safe.Util.to_string_option);
  Alcotest.(check (option string)) "canonical execution identity"
    (Some "exec-7")
    (Yojson.Safe.Util.member "value" ready
     |> Yojson.Safe.Util.member "executionId"
     |> Yojson.Safe.Util.to_string_option);
  Alcotest.(check (option int)) "result occurrence scope"
    (Some 3)
    (Yojson.Safe.Util.member "value" ready
     |> Yojson.Safe.Util.member "toolStreamScope"
     |> Yojson.Safe.Util.to_int_option)

let test_operation_event_carries_position_when_given () =
  let event =
    Ag_ui.text_message_content
      ~timestamp:13.0
      ~thread_id:"keeper:fixture-keeper"
      ~message_id:"keeper-message-run-1-1-server"
      ~delta:"live" ()
  in
  let fields =
    B.operation_event_to_json
      ~keeper_name:"fixture-keeper"
      ~operation_id:"kmsg-operation-1"
      ~position:(Some { Chat_frame_position.seq = 7; index = 2 })
      ~event
    |> fields_without_ts_unix
  in
  Alcotest.(check (list (option yojson_testable)))
    "the frame position rides the broadcast payload as seq and frame_index"
    [ Some (`Int 7); Some (`Int 2) ]
    [ List.assoc_opt "seq" fields; List.assoc_opt "frame_index" fields ]
;;

let test_projection_redacts_content_without_rewriting_protocol () =
  let secrets = [ "heartbeat_reported"; "elapsed_seconds"; "call-secret"; "private-note" ] in
  let paths =
    List.map (fun _ -> Filename.temp_file "keeper-projection-secrets" ".txt") secrets in
  Fun.protect ~finally:(fun () -> List.iter Sys.remove paths) (fun () ->
    List.iter2 (fun path secret ->
      Out_channel.with_open_bin path (fun output -> output_string output (secret ^ "\n")))
      paths secrets;
    let redaction = Masc.Keeper_secret_redaction.snapshot_with_additional_secret_files
      ~redact_identity_scalars:false ~additional_secret_files:paths
      ~base_path:(Filename.get_temp_dir_name ()) ~keeper_name:"projection-fixture" in
    let redact_text = Masc.Keeper_secret_redaction.redact_text redaction in
    let tool : E.native_tool =
      { occurrence = {stream_scope=2; block_index=3; provider_message_id=Some "call-secret"}
      ; tool_call_id=Some "call-secret"; tool_call_name=Some "Read" } in
    let value event =
      let projected = P.project ~seq:0 ~timestamp:12.0 ~redact_text P.initial event |> projected_exn in
      Ag_ui.event_to_json projected |> Yojson.Safe.Util.member "value" in
    let heartbeat = value (E.Native_tool_progress
      (tool, Runtime_native_tools.Heartbeat_reported {elapsed_seconds=30})) in
    Alcotest.(check yojson_testable) "typed heartbeat remains decodable despite secret collisions"
      (`Assoc ["kind",`String "heartbeat_reported"; "elapsed_seconds",`Int 30])
      (Yojson.Safe.Util.member "progress" heartbeat);
    Alcotest.(check yojson_testable) "correlation identity remains stable"
      (`String "call-secret") (Yojson.Safe.Util.member "toolCallId" heartbeat);
    let message = value (E.Native_tool_progress
      (tool, Runtime_native_tools.Message_reported {message="private-note"})) in
    Alcotest.(check yojson_testable) "human progress remains redacted"
      (`String "[REDACTED]")
      (message |> Yojson.Safe.Util.member "progress" |> Yojson.Safe.Util.member "message");
    let reasoning =
      let started, _ =
        P.project ~seq:0 ~timestamp:12.0 ~redact_text P.initial
          (E.Run_started { run_id = "run-s"; thread_id = "keeper:s" }) in
      match
        P.project ~seq:1 ~timestamp:12.0 ~redact_text started
          (E.Agent_core_thinking_delta
             { response = Some { response_generation = 0; response_scope = 1 }; index = 3
             ; delta = "private-note" })
      with
      | _, [ _; _; (_, content) ] -> Ag_ui.event_to_json content
      | _, frames -> Alcotest.failf "expected the reasoning's three frames, got %d" (List.length frames) in
    Alcotest.(check yojson_testable) "reasoning content remains redacted"
      (`String "[REDACTED]") (Yojson.Safe.Util.member "delta" reasoning);
    let diagnostic = value (E.Agent_core_stream_protocol_error
      {kind=E.Sse_error; quarantined_occurrence=Some tool.occurrence; index=None;
       tool_call_id=tool.tool_call_id; event_type=Some "private-note"; reason=None; raw_bytes=None}) in
    (* The key is absent entirely (json_opt omits it), not present with null. *)
    let fields =
      match diagnostic with
      | `Assoc fields -> fields
      | _ -> Alcotest.fail "the public diagnostic is not a JSON object" in
    Alcotest.(check bool) "the public copy omits the provider diagnostic key entirely"
      false (List.mem_assoc "event_type" fields);
    Alcotest.(check yojson_testable) "closed error kind survives content redaction"
      (`String "sse_error") (Yojson.Safe.Util.member "kind" diagnostic))
;;

let () =
  Alcotest.run "keeper_chat_broadcast"
    [ ( "turn_event"
      , [ Alcotest.test_case "operation event uses singular identity" `Quick
            test_operation_event_has_singular_identity
        ; Alcotest.test_case "operation event carries position when given" `Quick
            test_operation_event_carries_position_when_given
        ; Alcotest.test_case "projection positions frames by seq" `Quick
            test_projection_positions_frames_by_seq
        ; Alcotest.test_case "projection opens a message per response" `Quick
            test_projection_opens_a_message_per_response
        ; Alcotest.test_case "projection opens a reasoning per thinking block" `Quick
            test_projection_opens_a_reasoning_per_thinking_block
        ; Alcotest.test_case "turn end and provider retry close open items" `Quick
            test_projection_closes_open_items
        ; Alcotest.test_case "tool call id names the turn" `Quick
            test_tool_call_id_names_the_turn
        ; Alcotest.test_case "tool event outside an open turn gets no frame" `Quick
            test_tool_event_outside_a_turn_gets_no_frame
        ; Alcotest.test_case "projection covers tool args" `Quick
            test_projection_covers_tool_args
        ; Alcotest.test_case "protocol identity survives exact secret collisions" `Quick
            test_projection_redacts_content_without_rewriting_protocol
        ; Alcotest.test_case "tool result readiness preserves exact identity" `Quick
            test_tool_result_ready_projection_has_exact_identity
        ] )
    ]

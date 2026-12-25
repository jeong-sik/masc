open Alcotest
open Masc
open Test_runtime_codex_app_server_fixture

let test_ended_turn_retains_tool_result ~eof () =
  let retained = ref [] in
  run_undelivered_fixture ~eof
    ~retain:(fun receipt -> retained := receipt :: !retained; Ok ()) ();
  match !retained with
  | [receipt] ->
    check string "original call identity" "call-1" receipt.Runtime_codex_turn.call_id;
    let text = Yojson.Safe.Util.(receipt.response |> member "result" |> member "contentItems"
      |> to_list |> List.hd |> member "text" |> to_string) in
    check string "completed receipt survives the ended turn" "persisted-effect-receipt" text
  | _ -> fail "ended vendor turn lost or duplicated its tool receipt"
;;

let test_buffered_response_observer_interrupt_keeps_typed_cause () =
  let effects = ref 0 and response_writes = ref 0 and worker_settled = ref false in
  let undelivered = ref [] in
  let tool = dispatch_tool
      ~execution_mode:(fun _ -> Agent_core.Tool_contract.Serial)
      ~call_effect:Agent_core.Tool.(Always Effect_possible)
      (fun ~call_id:_ _ ->
        incr effects;
        { (tool_response "ORIGINAL_WRITTEN_RESULT") with
          on_response_sent = Some (fun () ->
            incr response_writes;
            check bool "interrupt observer follows buffered worker settlement" true !worker_settled;
            raise Keeper_registry_types.Operator_interrupt) }) in
  with_fixture [init_result; account_chatgpt; thread_result; turn_result;
    tool_call_request; item_completed; turn_completed] (fun path ->
    let outcome =
      try `Returned (run_fixture ~dynamic_tools:[tool]
        ~on_stream_event:(function
          | Runtime_codex_turn.Dynamic_tool_finished _ ->
            check int "buffered worker has not physically written its response" 0 !response_writes;
            worker_settled := true
          | _ -> ())
        ~on_undelivered_tool_result:(fun receipt -> undelivered := receipt :: !undelivered; Ok ()) path)
      with exn -> `Raised exn in
    (match outcome with
     | `Raised exn -> check bool "operator interrupt remains typed through physical response settlement"
         true (Keeper_registry_types.is_operator_interrupt exn)
     | `Returned (Error error) -> failf "post-write interrupt became a transport failure: %s"
         (Runtime_codex_error.error_to_string error)
     | `Returned (Ok _) -> fail "response observer operator interrupt disappeared");
    check int "the original effect executes once" 1 !effects;
    check int "one complete physical write invokes the interrupting observer" 1 !response_writes;
    check int "the already written original is never retained as undelivered" 0 (List.length !undelivered))
;;

let test_response_observer_requires_original_projection () =
  let image = Llm_provider.Types.Image
    {media_type = "image/tiff"; source = Llm_provider.Types.Base64 "AAAA"} in
  List.iter (fun (content, content_blocks, expected_writes) ->
    test_dynamic_tool_callback ~content ~content_blocks ~expected_writes ())
    ["invalid\255", [Llm_provider.Types.Text "invalid\255"], 0;
     "unsupported image fallback", [image], 0;
     "unused fallback\255", [Llm_provider.Types.Text "authoritative original"], 1]
;;

(* Preparing the answer of a terminal call waits. The wait is held open here, at
   the event between the call's return and its answer, until the second call has
   been admitted and has had its turn to run. *)
let test_a_call_after_a_terminal_one_is_refused_while_its_answer_is_prepared () =
  let stop : Runtime_codex_turn.host_stop =
    Terminal_tool_boundary { tool_name = "masc_probe"; outcome = Terminal_completed }
  in
  let second_admitted, admit_second = Eio.Promise.create () in
  let ran = ref [] in
  let tool =
    dispatch_tool
      ~execution_mode:(fun arguments ->
        if Yojson.Safe.equal arguments (`Assoc [ "step", `Int 2 ])
           && Option.is_none (Eio.Promise.peek second_admitted)
        then Eio.Promise.resolve admit_second ();
        Agent_core.Tool_contract.Concurrent)
      ~call_effect:Agent_core.Tool.(Always Effect_possible)
      (fun ~call_id _ ->
        ran := call_id :: !ran;
        { (tool_response call_id) with abort_turn = Some stop })
  in
  let on_stream_event = function
    | Runtime_codex_turn.Dynamic_tool_finished { call_id = "call-1" } ->
      Eio.Promise.await second_admitted;
      for _ = 1 to 10 do Eio.Fiber.yield () done
    | _ -> ()
  in
  with_fixture ~await_dynamic_tools:false
    [ init_result; account_chatgpt; thread_result; turn_result
    ; dispatch_request 1 1; dispatch_request 2 2; item_completed; turn_completed ]
    (fun path ->
      before_fixture_terminal path 2;
      match run_fixture ~dynamic_tools:[ tool ] ~on_stream_event path with
      | Error (Runtime_codex_error.Stopped_by_host actual) ->
        check bool "the stop the tool returned" true (actual = stop);
        check (list string) "the later call never ran" [ "call-1" ] !ran
      | Error error -> fail (Runtime_codex_error.error_to_string error)
      | Ok _ -> fail "a terminal tool did not stop the turn")
;;

let test_dynamic_tool_abort_stops_the_provider_loop () =
  let response_writes = ref 0 in
  let tool : Runtime_codex_turn.dynamic_tool =
    { name = "masc_probe"
    ; description = "Abort the provider loop"
    ; input_schema = `Assoc [ "type", `String "object" ]
    ; loading = Runtime_official_client_tool.On_demand
    ; result_bound = Runtime_official_client_tool.Unbounded
    ; execution_mode = (fun _ -> Agent_core.Tool_contract.Serial)
    ; call_effect = Agent_core.Tool.(Always Effect_possible)
    ; call =
        (fun ~call_id:_ _ ->
          { success = false
          ; content = "same deterministic failure"
          ; content_blocks = None
          ; on_response_sent = Some (fun () -> incr response_writes)
          ; abort_turn =
              Some
                (Terminal_tool_boundary
                   { tool_name = "masc_probe"; outcome = Terminal_completed })
          })
    }
  in
  with_fixture
    [ init_result; account_chatgpt; thread_result; turn_result; tool_call_request ]
    (fun path ->
      match run_fixture ~dynamic_tools:[ tool ] path with
      | Error
          (Runtime_codex_error.Stopped_by_host
            (Terminal_tool_boundary { tool_name; _ })) ->
        check int "host stop follows complete response write" 1 !response_writes;
        check string "tool" "masc_probe" tool_name
      | Error error -> fail (Runtime_codex_error.error_to_string error)
      | Ok _ -> fail "dynamic tool abort did not stop the Codex turn")
;;

let test_post_accept_writes_are_bounded_by_admission () =
  let response_writes = ref 0 in
  let retained = ref [] in
  let tool : Runtime_codex_turn.dynamic_tool =
    { name = "masc_probe"
    ; description = "Return enough data to fill an unread transport socket"
    ; input_schema = `Assoc [ "type", `String "object" ]
    ; loading = Runtime_official_client_tool.On_demand
    ; result_bound = Runtime_official_client_tool.Unbounded
    ; execution_mode = (fun _ -> Agent_core.Tool_contract.Serial)
    ; call_effect = Agent_core.Tool.(Always Effect_possible)
    ; call =
        (fun ~call_id:_ _ ->
          { success = true
          (* The transport requests a 1 MiB SO_SNDBUF. Linux can double the
             request and accept the former 1 MiB body in full. *)
          ; content = String.make (4 * 1024 * 1024) 'x'
          ; content_blocks = None; abort_turn = None; on_response_sent = Some (fun () -> incr response_writes)
          })
    }
  in
  with_fixture
    ~await_dynamic_tools:false
    ~stall_after_final_line_s:5.0
    [ init_result; account_chatgpt; thread_result; turn_result; tool_call_request ]
    (fun path ->
       match
         run_fixture
           ~dynamic_tools:[ tool ]
           ~on_undelivered_tool_result:(fun receipt ->
             retained := receipt :: !retained;
             Ok ())
           ~admission_timeout_s:0.3
           path
       with
       | Error
           (Runtime_codex_error.Timeout
              { seconds; turn_accepted = Some true; _ }) ->
         check (float 0.001) "post-accept write timeout" 0.3 seconds;
         check int "partial write is not complete delivery" 0 !response_writes;
         check int "the unwritten result has a durable owner" 1 (List.length !retained)
       | Error
           (Runtime_codex_error.Timeout
              { turn_accepted = (Some false | None); _ }) ->
         fail "post-accept write timeout lost dispatch ambiguity"
       | Error error -> fail (Runtime_codex_error.error_to_string error)
       | Ok _ -> fail "a post-accept tool write ran past its admission window")
;;

type result_confirmation = Confirmed | Missing | Mismatched | Wrong_call | Cancelled | Failed_response

let test_delivered_host_result_settlement ~confirmation ~completed () =
  let base_path = temp_workspace "codex-delivered-host-result-" in
  let keeper_name = "delivered-host-result-fixture" in
  let tool =
    Agent_core.Tool.create
      ~name:"masc_probe"
      ~description:"Return the actual result for the delivery fixture"
      ~parameters:
        [ { Agent_core.Types.name = "marker"
          ; description = "Fixture marker"
          ; param_type = String
          ; required = true
          }
        ]
      (fun _ -> match confirmation with
        | Failed_response ->
          Error { Agent_core.Types.message = "dynamic tool request failed"; recoverable = true; error_class = None }
        | Confirmed | Missing | Mismatched | Wrong_call | Cancelled ->
          Ok { Agent_core.Types.content = "delivered result"; content_blocks = None; _meta = None })
  in
  let confirmation_item =
    let success, status, content = match confirmation with
      | Confirmed | Missing | Wrong_call -> true, "completed", "delivered result"
      | Mismatched -> true, "completed", "different result"
      | Cancelled -> false, "failed", ""
      | Failed_response -> false, "failed", "dynamic tool request failed" in
    let content_items = match confirmation with
      | Cancelled -> []
      | Confirmed | Missing | Mismatched | Wrong_call | Failed_response ->
        [`Assoc ["type", `String "inputText"; "text", `String content]] in
    let call_id = match confirmation with Wrong_call -> "another-call" | _ -> "call-1" in
    Yojson.Safe.to_string (`Assoc ["method", `String "item/completed";
      "params", `Assoc ["threadId", `String "thread-1"; "turnId", `String "turn-1";
        "item", `Assoc ["type", `String "dynamicToolCall"; "id", `String call_id;
          "tool", `String "masc_probe"; "arguments", `Assoc ["marker", `String "from-codex"];
          "status", `String status; "success", `Bool success; "contentItems", `List content_items]]])
  in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    (* The fixture reads the tool response before it emits the terminal frame,
       so the result was delivered and no tool remains in flight. *)
    with_fixture
      ([ init_result; account_chatgpt; thread_result; turn_result; tool_call_request ]
       @ (match confirmation with Missing -> [] | _ -> [confirmation_item])
       @ [item_completed; (if completed then turn_completed else turn_failed)])
      (fun cli_path ->
        let result = run_keeper_turn ~tools:[tool] ~base_path ~keeper_name
            ~cli_path ~model:"gpt-fixture" () in
        (match completed, result with
         | true, Ok _ | false, Error _ -> ()
         | true, Error error -> fail (Agent_core.Error.to_string error)
         | false, Ok _ -> fail "a failed vendor turn was accepted");
        let pending = match Keeper_client_tool_outbox.load ~base_path ~keeper_name ~viewer:Keeper_client_tool_outbox.Every_receipt with
          | Ok snapshot -> Keeper_client_tool_outbox.receipt_ids snapshot
          | Error detail -> fail detail in
        check int "only an accepted turn with the exact confirmed result settles it"
          (if completed && confirmation = Confirmed then 0 else 1) (List.length pending)))
;;

let test_cancelled_item_before_tool_write_remains_retained () =
  let base_path = temp_workspace "codex-cancelled-before-write-" in
  let keeper_name = "cancelled-result-fixture" in
  let release, resolve = Eio.Promise.create () in
  let released = ref false in
  let tool = Agent_core.Tool.create ~name:"masc_probe"
      ~description:"Wait for the server cancellation fixture"
      ~parameters:[{ Agent_core.Types.name = "marker"; description = "Fixture marker";
                     param_type = String; required = true }] (fun _ ->
        Eio.Promise.await release;
        Ok { Agent_core.Types.content = "late result"; content_blocks = None; _meta = None }) in
  let cancelled =
    {|{"method":"item/completed","params":{"threadId":"thread-1","turnId":"turn-1","item":{"type":"dynamicToolCall","id":"call-1","tool":"masc_probe","arguments":{"marker":"from-codex"},"status":"failed","success":false,"contentItems":[]}}}|} in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    with_fixture ~await_dynamic_tools:false
      [init_result; account_chatgpt; thread_result; turn_result; tool_call_request;
       cancelled; agent_message_delta; item_completed; turn_completed]
      (fun cli_path ->
        (* The delta follows the cancellation on stdout. Release the tool only
           after the consumer has handled it; the fixture then reads the late
           response before allowing the overall turn to complete. *)
        before_fixture_terminal cli_path 1;
        let on_event = function
          | Agent_core.Types.ContentBlockDelta { delta = Agent_core.Types.TextDelta _; _ } when not !released ->
            released := true;
            Eio.Promise.resolve resolve ()
          | _ -> () in
        (match run_keeper_turn ~tools:[tool] ~base_path ~keeper_name ~on_event
            ~cli_path ~model:"gpt-fixture" () with
         | Ok _ -> () | Error error -> fail (Agent_core.Error.to_string error));
        check bool "the server cancellation was processed before the tool returned" true !released;
        let pending = match Keeper_client_tool_outbox.load ~base_path ~keeper_name ~viewer:Keeper_client_tool_outbox.Every_receipt with
          | Ok snapshot -> Keeper_client_tool_outbox.receipt_ids snapshot
          | Error detail -> fail detail in
        check int "the late result is still retained" 1 (List.length pending)))
;;

let test_live_chatgpt_subscription () =
  if Sys.getenv_opt "MASC_CODEX_APP_SERVER_LIVE" <> Some "1"
  then Alcotest.skip ()
  else
    let result =
      Eio_main.run (fun env ->
        let config =
          Runtime_codex_config.default_config ()
        in
        Runtime_codex_app_server.run_turn
          ~thread:(Runtime_codex_config.Persistent Runtime_codex_config.Start)
          ~mgr:(Eio.Stdenv.process_mgr env)
          ~clock:(Eio.Stdenv.clock env)
          ~cwd:Eio.Path.(Eio.Stdenv.fs env / "/tmp")
          ~account:(fixture_account ())
          config
          ~prompt:"Reply with exactly MASC_SUBSCRIPTION_OK and do not use tools."
          ~images:[])
    in
    match result with
    | Error error -> fail (Runtime_codex_error.error_to_string error)
    | Ok result ->
      check string "live response" "MASC_SUBSCRIPTION_OK" result.text;
      check bool "subscription plan is present" true
        (match result.subscription with Runtime_codex_config.Chatgpt { plan_type; _ } -> String.trim plan_type <> "" | _ -> false)
;;

let test_live_dynamic_tool_subscription () =
  if Sys.getenv_opt "MASC_CODEX_APP_SERVER_LIVE" <> Some "1"
  then Alcotest.skip ()
  else
    let tool_calls = ref 0 in
    let tool : Runtime_codex_turn.dynamic_tool =
      { name = "masc_probe"
      ; description = "Return the exact marker MASC_TOOL_RESULT"
      ; input_schema =
          `Assoc [ "type", `String "object"; "properties", `Assoc [] ]
      ; loading = Runtime_official_client_tool.On_demand
      ; result_bound = Runtime_official_client_tool.Unbounded
      ; execution_mode = (fun _ -> Agent_core.Tool_contract.Serial)
      ; call_effect = Agent_core.Tool.(Always Effect_possible)
    ; call =
          (fun ~call_id:_ _ ->
            incr tool_calls;
            { success = true; content = "MASC_TOOL_RESULT"; content_blocks = None; abort_turn = None; on_response_sent = None })
      }
    in
    let result =
      Eio_main.run (fun env ->
        let config =
          Runtime_codex_config.default_config ()
        in
        Runtime_codex_app_server.run_turn
          ~thread:(Runtime_codex_config.Persistent Runtime_codex_config.Start)
          ~mgr:(Eio.Stdenv.process_mgr env)
          ~clock:(Eio.Stdenv.clock env)
          ~cwd:Eio.Path.(Eio.Stdenv.fs env / "/tmp")
          ~dynamic_tools:[ tool ]
          ~account:(fixture_account ())
          config
          ~prompt:
            "Call masc_probe exactly once, then reply with exactly MASC_TOOL_OK."
          ~images:[])
    in
    match result with
    | Error error -> fail (Runtime_codex_error.error_to_string error)
    | Ok result ->
      check int "live dynamic tool calls" 1 !tool_calls;
      check int "live measured tool calls" 1 result.dynamic_tool_calls;
      check string "live tool response" "MASC_TOOL_OK" result.text
;;

(* This experiment reports provider usage, not an assumed cache benefit.
   Both arms must preserve the latest developer fact for ten resumed turns.
   Existing live-test opt-in applies; no production setting enables this path. *)
let test_live_developer_context_comparison () =
  if Sys.getenv_opt "MASC_CODEX_APP_SERVER_LIVE" <> Some "1"
  then Alcotest.skip ()
  else
    Eio_main.run (fun env ->
      let observed_model = ref None in
      let stable = "Follow the latest developer-provided current marker. Return only that marker. Do not use tools." in
      List.iter (fun arm ->
        let thread_mode = ref Runtime_codex_config.Start in
        for index = 1 to 10 do
          let marker = Printf.sprintf "CONTEXT_%02d" index in
          let context = "The current marker is " ^ marker ^ "." in
          let developer_instructions, developer_context = match arm with
            | `Rewrite -> Some (stable ^ "\n" ^ context), []
            | `Append -> Some stable, [context] in
          let config = { (Runtime_codex_config.default_config ()) with
              developer_instructions } in
          match Runtime_codex_app_server.run_turn
              ~mgr:(Eio.Stdenv.process_mgr env) ~clock:(Eio.Stdenv.clock env)
              ~cwd:Eio.Path.(Eio.Stdenv.fs env / Filename.get_temp_dir_name ())
              ~thread:(Runtime_codex_config.Persistent !thread_mode) ~developer_context
              ~account:(fixture_account ()) config
              ~prompt:"Return the current marker." ~images:[] with
          | Error error -> fail (Runtime_codex_error.error_to_string error)
          | Ok result ->
              check string "latest developer fact survives resume" marker (String.trim result.text);
              (match !observed_model with
               | None -> observed_model := Some result.model
               | Some model -> check string "same model across comparison" model result.model);
              (* The newest request's counts, as the experiment compares
                 them; a compaction estimate or a replaced count is not a
                 request. *)
              let usage = match result.usage with
                | Some
                    (Runtime_codex_turn.Thread_count
                      { last = Runtime_codex_turn.Request_usage usage; _ }) -> `Assoc
                    [ "input_tokens", `Int usage.input_tokens
                    ; "cache_read_tokens", `Int usage.cached_input_tokens
                    ; "output_tokens", `Int usage.output_tokens
                    ; "reasoning_output_tokens", `Int usage.reasoning_output_tokens ]
                | Some
                    (Runtime_codex_turn.Thread_count
                      { last = Runtime_codex_turn.Context_estimate { estimated_tokens }; _ }) ->
                  `Assoc [ "estimated_context_tokens", `Int estimated_tokens ]
                | Some Runtime_codex_turn.Thread_count_replaced | None -> `Null in
              print_endline (Yojson.Safe.to_string (`Assoc
                [ "experiment", `String "developer-context-placement"
                ; "arm", `String (match arm with `Rewrite -> "rewrite" | `Append -> "append")
                ; "turn", `Int index; "model", `String result.model
                ; "thread_id", `String result.thread_id; "turn_id", `String result.turn_id
                ; "usage", usage ]));
              thread_mode := Runtime_codex_config.Resume { thread_id = result.thread_id }
        done) [`Rewrite; `Append])
;;

let test_live_history_injection_subscription () =
  if Sys.getenv_opt "MASC_CODEX_APP_SERVER_LIVE" <> Some "1"
  then Alcotest.skip ()
  else
    let result =
      Eio_main.run (fun env ->
        let config =
          Runtime_codex_config.default_config ()
        in
        Runtime_codex_app_server.run_turn
          ~thread:(Runtime_codex_config.Persistent Runtime_codex_config.Start)
          ~mgr:(Eio.Stdenv.process_mgr env)
          ~clock:(Eio.Stdenv.clock env)
          ~cwd:Eio.Path.(Eio.Stdenv.fs env / "/tmp")
          ~history:
            [ { role = User; text = "The continuity marker is MASC_HISTORY_OK." }
            ; { role = Assistant; text = "I will retain that marker." }
            ]
          ~account:(fixture_account ())
          config
          ~prompt:"Reply with exactly the continuity marker from the prior history."
          ~images:[])
    in
    match result with
    | Error error -> fail (Runtime_codex_error.error_to_string error)
    | Ok result -> check string "live history response" "MASC_HISTORY_OK" result.text
;;

let test_live_keeper_chatgpt_subscription () =
  if Sys.getenv_opt "MASC_CODEX_APP_SERVER_LIVE" <> Some "1"
  then Alcotest.skip ()
  else
    match run_keeper_turn ~cli_path:"codex" ~model:"gpt-5.6-sol" () with
    | Error error -> fail (Agent_core.Error.to_string error)
    | Ok result ->
      check string "live Keeper response" "MASC_SUBSCRIPTION_OK" (keeper_response_text result)
;;

let test_live_keeper_dynamic_tool_subscription () =
  if Sys.getenv_opt "MASC_CODEX_APP_SERVER_LIVE" <> Some "1"
  then Alcotest.skip ()
  else
    let tool_calls = ref 0 in
    let stream_events = ref [] in
    let tool =
      Agent_core.Tool.create
        ~name:"masc_probe"
        ~description:"Return the exact marker MASC_TOOL_RESULT"
        ~parameters:[]
        (fun _ ->
          incr tool_calls;
          Ok { Agent_core.Types.content = "MASC_TOOL_RESULT"; content_blocks = None; _meta = None })
    in
    let base_path = temp_workspace "masc-codex-live-tool-raw-" in
    let raw_trace_path = Filename.concat base_path "live-tool-raw.jsonl" in
    Fun.protect
      ~finally:(fun () -> cleanup_tree base_path)
      (fun () ->
         match
           run_keeper_turn
             ~tools:[ tool ]
             ~on_event:(fun event -> stream_events := event :: !stream_events)
             ~base_path
             ~raw_trace_path
             ~goal:
               "Call the dynamic tool masc_probe exactly once. After it returns, reply with exactly MASC_TOOL_OK and no other text."
             ~cli_path:"codex"
             ~model:"gpt-5.6-sol"
             ()
         with
         | Error error -> fail (Agent_core.Error.to_string error)
         | Ok result ->
           check int "live typed tool calls" 1 !tool_calls;
           let stream_events = List.rev !stream_events in
           check bool
             "live Keeper emitted text delta"
             true
             (List.exists
                (function
                  | Agent_core.Types.ContentBlockDelta
                      { delta = Agent_core.Types.TextDelta text; _ } ->
                    String.trim text <> ""
                  | _ -> false)
                stream_events);
           let tool_index =
             List.find_map
               (function
                 | Agent_core.Types.ContentBlockStart
                     { index; tool_id = Some _; tool_name = Some "masc_probe"; _ } ->
                   Some index
                 | _ -> None)
               stream_events
           in
           let tool_index =
             match tool_index with
             | Some index -> index
             | None -> fail "live Keeper omitted masc_probe tool start"
           in
           check bool
             "live Keeper emitted tool args snapshot"
             true
             (List.exists
                (function
                  | Agent_core.Types.ContentBlockDelta
                      { index; delta = Agent_core.Types.InputJsonSnapshot _ } ->
                    index = tool_index
                  | _ -> false)
                stream_events);
           check bool
             "live Keeper emitted matching tool stop"
             true
             (List.exists
                (function
                  | Agent_core.Types.ContentBlockStop { index } ->
                    index = tool_index
                  | _ -> false)
                stream_events);
           check string
             "live tool Keeper response"
             "MASC_TOOL_OK"
             (keeper_response_text result);
           (match result.trace_ref with
            | None -> fail "live Keeper tool turn omitted its RAW trace reference"
            | Some trace_ref -> check string "live RAW path" raw_trace_path trace_ref.path);
           let records =
             match Agent_core.Raw_trace.read_all ~path:raw_trace_path () with
             | Ok records -> records
             | Error error -> fail (Agent_core.Error.to_string error)
           in
           let find kind =
             List.find_opt
               (fun (record : Agent_core.Raw_trace.record) ->
                  record.record_type = kind)
               records
           in
           (match find Agent_core.Raw_trace.Tool_execution_finished with
            | Some record ->
              check
                (option string)
                "live RAW tool output"
                (Some "MASC_TOOL_RESULT")
                record.tool_result
            | None -> fail "live RAW omitted Tool_execution_finished");
           match find Agent_core.Raw_trace.Run_finished with
           | Some record ->
             check
               (option string)
               "live RAW final response"
               (Some "MASC_TOOL_OK")
               record.final_text
           | None -> fail "live RAW omitted Run_finished")
;;

let test_live_keeper_resumes_official_thread () =
  if Sys.getenv_opt "MASC_CODEX_APP_SERVER_LIVE" <> Some "1"
  then Alcotest.skip ()
  else
    let base_path = temp_workspace "masc-codex-live-resume-" in
    Fun.protect
      ~finally:(fun () -> cleanup_tree base_path)
      (fun () ->
         (match
            run_keeper_turn
              ~base_path
              ~goal:
                "Remember marker MASC_RESUME_MEMORY. Reply exactly MASC_RESUME_FIRST."
              ~cli_path:"codex"
              ~model:"gpt-5.6-sol"
              ()
          with
          | Error error -> fail (Agent_core.Error.to_string error)
          | Ok result ->
            check string
              "first live response"
              "MASC_RESUME_FIRST"
              (keeper_response_text result));
         match
           run_keeper_turn
             ~base_path
             ~goal:"Reply exactly with the remembered marker."
             ~cli_path:"codex"
             ~model:"gpt-5.6-sol"
             ()
         with
         | Error error -> fail (Agent_core.Error.to_string error)
         | Ok result ->
           check string
             "resumed live response"
             "MASC_RESUME_MEMORY"
             (keeper_response_text result);
           check int "resumed live turn count" 2 result.turns)
;;

(* account/read belongs to the startup handshake and is sent before
   thread/resume and turn/start. A refusal there touched no session: the
   run reports its own typed failure and nothing is sent past the refused
   read, so a settled session's resume information is not this exchange's
   to revise. (#47706) *)
let test_account_read_refusal_stops_before_the_thread () =
  let account_refused =
    {|{"id":2,"error":{"code":-32000,"message":"account lookup failed"}}|}
  in
  let capture = Filename.temp_file "codex-account-refused-" ".jsonl" in
  Fun.protect ~finally:(fun () -> Sys.remove capture) (fun () ->
    (* The script template always writes the thread reply; the run never
       reads it, because the refused account/read ends the handshake. *)
    with_fixture ~capture_path:capture
      [init_result; account_refused; thread_result]
      (fun path ->
        (match run_fixture path with
         | Ok _ -> fail "a refused account read still completed a turn"
         | Error (Runtime_codex_error.Account_read_failed
                    { code; message; _ }) ->
             check (option int) "the refusal code rides along" (Some (-32000)) code;
             check string "the refusal message rides along"
               "account lookup failed" message
         | Error other ->
             fail
               ("account refusal classified as something else: "
                ^ Runtime_codex_error.error_to_string other));
        let open Yojson.Safe.Util in
        let requests = captured_requests capture in
        check (list string) "nothing is sent past the refused account read"
          ["initialize"; "initialized"; "account/read"]
          (List.map (fun request -> request |> member "method" |> to_string) requests)))

let test_live_production_keeper_subscription () =
  if Sys.getenv_opt "MASC_CODEX_APP_SERVER_LIVE" <> Some "1"
  then Alcotest.skip ()
  else
    let base_path = temp_workspace "masc-codex-live-production-" in
    Fun.protect
      ~finally:(fun () -> cleanup_tree base_path)
      (fun () ->
         match
           run_production_keeper_turn
             ~base_path
             ~trace_id:"codex-live-production-trace"
             ~user_message:
               "Reply with exactly MASC_SUBSCRIPTION_OK and do not use tools."
             ~cli_path:"codex"
             ~model:"gpt-5.6-sol"
             ~turn_instructions:None
         with
         | Error error -> fail (Agent_core.Error.to_string error)
         | Ok result -> assert_production_keeper_result result)
;;

let suites =
  [ ( "response delivery"
    , [ test_case "ordinary response writes once" `Quick
            (fun () -> test_dynamic_tool_callback ())
      ; test_case "accepted turn settles its confirmed host result" `Quick
            (test_delivered_host_result_settlement ~confirmation:Confirmed ~completed:true)
      ; test_case "unconfirmed host result remains retained" `Quick
            (test_delivered_host_result_settlement ~confirmation:Missing ~completed:true)
      ; test_case "different completed item retains the original result" `Quick
            (test_delivered_host_result_settlement ~confirmation:Mismatched ~completed:true)
      ; test_case "another call cannot confirm this result" `Quick
            (test_delivered_host_result_settlement ~confirmation:Wrong_call ~completed:true)
      ; test_case "cancelled dynamic call retains the original result" `Quick
            (test_delivered_host_result_settlement ~confirmation:Cancelled ~completed:true)
      ; test_case "cancellation before response write retains the result" `Quick
            test_cancelled_item_before_tool_write_remains_retained
      ; test_case "ambiguous failed response remains retained" `Quick
            (test_delivered_host_result_settlement ~confirmation:Failed_response ~completed:true)
      ; test_case "failed turn keeps its confirmed host result" `Quick
            (test_delivered_host_result_settlement ~confirmation:Confirmed ~completed:false)
      ; test_case "projection substitution is not original delivery" `Quick
            test_response_observer_requires_original_projection
      ; test_case "observer failure does not undo a written response" `Quick
            (fun () -> test_dynamic_tool_callback ~observer_raises:true ())
      ; test_case "buffered response observer preserves operator interrupt" `Quick
            test_buffered_response_observer_interrupt_keeps_typed_cause
      ; test_case "a call after a terminal one is refused while its answer is prepared"
            `Quick
            test_a_call_after_a_terminal_one_is_refused_while_its_answer_is_prepared
      ; test_case "host stop follows response write" `Quick
            test_dynamic_tool_abort_stops_the_provider_loop
      ; test_case "vendor completion preserves unwritten original" `Quick
            (test_ended_turn_retains_tool_result ~eof:false)
      ; test_case "vendor EOF preserves unwritten original" `Quick
            (test_ended_turn_retains_tool_result ~eof:true)
      ; test_case "partial response write never marks delivery" `Quick
            test_post_accept_writes_are_bounded_by_admission
      ] )
  ; ( "live subscription"
    , [ test_case
            "official Codex app-server"
            `Slow
            test_live_chatgpt_subscription
      ; test_case
            "official Codex dynamic tool"
            `Slow
            test_live_dynamic_tool_subscription
      ; test_case
            "developer context placement comparison (10 turns per arm)"
            `Slow
            test_live_developer_context_comparison
      ; test_case
            "official Codex history injection"
            `Slow
            test_live_history_injection_subscription
      ; test_case
            "account read refusal stops before the thread"
            `Quick
            test_account_read_refusal_stops_before_the_thread
      ; test_case
            "Keeper through official Codex app-server"
            `Slow
            test_live_keeper_chatgpt_subscription
      ; test_case
            "Keeper typed tool through official Codex app-server"
            `Slow
            test_live_keeper_dynamic_tool_subscription
      ; test_case
            "Keeper resumes official Codex thread"
            `Slow
            test_live_keeper_resumes_official_thread
      ; test_case
            "production Keeper through official Codex app-server"
            `Slow
            test_live_production_keeper_subscription
      ] )
  ]

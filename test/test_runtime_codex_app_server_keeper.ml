open Alcotest
open Masc
open Test_runtime_codex_app_server_fixture

let test_blank_completion_completes_and_keeps_session () =
  let blank_item =
    {|{"method":"item/completed","params":{"threadId":"thread-1","turnId":"turn-1","item":{"type":"agentMessage","id":"blank","text":"","phase":"final_answer"}}}|} in
  let empty_terminal =
    {|{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-1","items":[],"status":"completed"}}}|} in
  let blank_terminal =
    {|{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-1","items":[{"type":"agentMessage","text":" ","phase":"final_answer"}],"status":"completed"}}}|} in
  (* Narration and no final answer: the turn has no reply, so it takes the
     blank completion's path. *)
  let narration =
    {|{"method":"item/completed","params":{"threadId":"thread-1","turnId":"turn-1","item":{"type":"agentMessage","id":"narration","text":"Running the suite now.","phase":"commentary"}}}|} in
  let handshake = [init_result; account_chatgpt; thread_result; turn_result] in
  List.iter (fun frames ->
    let base_path = temp_workspace "masc-codex-blank-settlement-" in
    Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
      with_fixture (handshake @ frames) (fun cli_path ->
        (match run_keeper_turn ~base_path ~cli_path ~model:"gpt-fixture"
            ~accept:Keeper_tooling.Response.accepts_response () with
         | Ok _ -> ()
         | Error error ->
           fail ("a blank completion did not complete the turn: "
                 ^ Agent_core.Error.to_string error));
        let module Store = Keeper_official_client_session_store in
        let binding = match Store.load ~base_path ~keeper_name:"codex-fixture" with
          | Ok (Some binding) -> binding
          | _ -> fail "completed blank turn lost its durable session" in
        (match binding.phase with
         | Store.Settled {session_id = "thread-1"; turn_id = "turn-1"} -> ()
         | _ -> fail "blank response was misclassified as protocol recovery");
        match Store.plan_claim ~expected:(Some binding) ~client_kind:Codex
                ~runtime_id:"codex.gpt-fixture" with
        | Ok {previous_settlement = Some {session_id = "thread-1"; _}; _} -> ()
        | _ -> fail "next turn would abandon the resumable thread")))
    [[blank_terminal]; [blank_item; empty_terminal]; [narration; empty_terminal]];
  (* After a native command the turn completes the same way. *)
  let base_path = temp_workspace "masc-codex-commentary-settlement-" in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    with_fixture (handshake @ [narration; native_command_started; native_command_completed;
                               empty_terminal]) (fun cli_path ->
      (match run_keeper_turn ~base_path ~cli_path ~model:"gpt-fixture"
          ~accept:Keeper_tooling.Response.accepts_response () with
       | Ok _ -> ()
       | Error error ->
         fail ("commentary after a native command did not complete the turn: "
               ^ Agent_core.Error.to_string error));
      match Keeper_official_client_session_store.load ~base_path ~keeper_name:"codex-fixture" |> Result.map_error Keeper_official_client_session_store.read_error_to_string with
      | Ok (Some { phase = Settled { session_id = "thread-1"; turn_id = "turn-1" }; _ }) -> ()
      | Ok _ -> fail "commentary after a native command lost its settled session"
      | Error detail -> fail detail));
  with_fixture (handshake @
      [{|{"method":"item/completed","params":{"threadId":"thread-1","turnId":"turn-1","item":{"type":"agentMessage","text":"visible message"}}}|};
       blank_item; blank_terminal]) (fun path ->
    match run_fixture path with
    | Ok turn -> check string "blank final does not erase visible fallback"
        "visible message" turn.text
    | Error error -> fail (Runtime_codex_error.error_to_string error));
  (* Neither a terminal frame without a message nor an unfinished blank delta
     is evidence of a completed assistant message. *)
  List.iter (fun frames ->
    with_fixture (handshake @ frames) (fun path ->
      match run_fixture path with
      | Error (Runtime_codex_error.Protocol_error _) -> ()
      | Error error -> fail (Runtime_codex_error.error_to_string error)
      | Ok _ -> fail "missing completed message was accepted"))
    [[empty_terminal];
     [{|{"method":"item/agentMessage/delta","params":{"threadId":"thread-1","turnId":"turn-1","itemId":"blank","delta":""}}|}; empty_terminal]]
;;

let test_keeper_maps_official_context_error_to_typed_core_error () =
  let failed =
    {|{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-1","items":[],"status":"failed","error":{"message":"context is full","codexErrorInfo":"contextWindowExceeded"}}}}|}
  in
  with_fixture
    [ init_result; account_chatgpt; thread_result; turn_result; failed ]
    (fun cli_path ->
       match run_keeper_turn ~cli_path ~model:"gpt-fixture" () with
       | Error
           (Agent_core.Error.Api
              (Agent_core.Retry.ContextOverflow
                 { message = "context is full"; limit = None })) ->
         ()
       | Error error -> fail (Agent_core.Error.to_string error)
       | Ok _ -> fail "Keeper erased the typed Codex context overflow")
;;

let test_keeper_does_not_retry_context_error_after_tool_effect () =
  let tool =
    fixture_tool
      ~name:"masc_probe"
      ~description:"Record one deterministic tool effect"
      ()
  in
  let failed =
    {|{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-1","items":[],"status":"failed","error":{"message":"context is full","codexErrorInfo":"contextWindowExceeded"}}}}|}
  in
  with_fixture
    [ init_result
    ; account_chatgpt
    ; thread_result
    ; turn_result
    ; tool_call_request
    ; failed
    ]
    (fun cli_path ->
       match
         run_keeper_turn
           ~tools:[ tool ]
           ~cli_path
           ~model:"gpt-fixture"
           ()
       with
       | Error error ->
         (* Since #28178 the provider-attempt effect fence intercepts this
            failure before the raw provider error reaches the caller: an
            observed tool effect forbids same-turn retry. Decode the typed
            envelope rather than matching its rendered prose — the fence is
            what this test is about, and [effect_disposition] is the field
            that carries it. *)
         (match Keeper_internal_error.classify_masc_internal_error error with
          | Some
              (Keeper_internal_error.Provider_attempt_effect_fenced
                 { effect_disposition; cause; _ }) ->
            check
              string
              "the fence observed a tool effect (not Observation_unavailable)"
              "effect_attempted"
              (Keeper_provider_attempt_effect.to_string effect_disposition);
            check
              bool
              "the fence forbids same-turn retry"
              false
              (Keeper_provider_attempt_effect.allows_same_turn_retry
                 effect_disposition);
            check
              bool
              "the fenced envelope keeps the provider cause"
              true
              (match cause with
               | Keeper_internal_error.Fenced_core core ->
                 Astring.String.is_infix
                   ~affix:"context_window_exceeded_after_tool_effect"
                   core.Keeper_request_failure_core.message
               | Keeper_internal_error.Fenced_masc _ -> false)
          | _ -> fail (Agent_core.Error.to_string error))
       | Ok _ -> fail "Keeper retried a context overflow after a tool effect")
;;

let check_keeper_shrinks_history_after_typed_context_error
    ?(overflow = {|{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-1","items":[],"status":"failed","error":{"message":"context is full","codexErrorInfo":"contextWindowExceeded"}}}}|})
    ~read_only_tool () =
  let capture_path = Filename.temp_file "masc-codex-shrink-requests-" ".jsonl" in
  Fun.protect
    ~finally:(fun () -> Sys.remove capture_path)
    (fun () ->
       let injected = {|{"id":4,"result":{}}|} in
       let turn_after_injection =
         {|{"id":5,"result":{"turn":{"id":"turn-1"}}}|}
       in
       let initial_messages =
         List.init 64 (fun index ->
           Agent_core.Types.user_msg
             (Printf.sprintf "%02d:%s" index (String.make 4_096 'x')))
       in
       let tools =
         if read_only_tool then
           [ fixture_tool
               ~descriptor:(Agent_core.Tool.ordinary_descriptor
                 ~call_effect:Agent_core.Tool.(Always Read_only)
                 Agent_core.Tool_contract.Serial)
               ~name:"masc_probe" ~description:"Read-only fixture" () ]
         else []
       in
       with_fixture_sequence
         ~capture_path
         ([ init_result
         ; account_chatgpt
         ; thread_result
         ; injected
         ; turn_after_injection
         ] @ (if read_only_tool then [ tool_call_request ] else []) @ [ overflow ])
         [ init_result
         ; account_chatgpt
         ; thread_result
         ; injected
         ; turn_after_injection
         ; item_completed
         ; turn_completed
         ]
         (fun cli_path ->
            match
              run_keeper_turn
                ~tools
                ~initial_messages
                ~session_id:fixture_trace_with_no_completed_turn
                ~keeper_name:"codex-fixture-same-size-shrink"
                ~cli_path
                ~model:"gpt-fixture"
                ()
            with
            | Error error -> fail (Agent_core.Error.to_string error)
            | Ok result ->
              check
                string
                "Keeper response"
                "MASC_SUBSCRIPTION_OK"
                (keeper_response_text result));
       let injected_item_counts =
         In_channel.with_open_bin capture_path (fun input ->
           In_channel.input_lines input
           |> List.map Yojson.Safe.from_string
           |> List.filter_map (fun request ->
             if
               Yojson.Safe.Util.member "method" request
               = `String "thread/inject_items"
             then
               Some
                 (request
                  |> Yojson.Safe.Util.member "params"
                  |> Yojson.Safe.Util.member "items"
                  |> Yojson.Safe.Util.to_list
                  |> List.length)
             else None))
       in
       match injected_item_counts with
       | [ full_count; shrunk_count ] ->
         check int "first attempt keeps full history" 64 full_count;
         check bool "retry keeps non-empty history" true (shrunk_count > 0);
         check bool "retry shrinks provider-bound history" true
           (shrunk_count < full_count)
       | counts ->
         failf
           "expected two history injections, got counts=[%s]"
           (counts |> List.map string_of_int |> String.concat ","))
;;

let test_keeper_shrinks_history_after_typed_context_error () =
  check_keeper_shrinks_history_after_typed_context_error ~read_only_tool:false ()
;;

let test_keeper_shrinks_after_read_only_tool () =
  check_keeper_shrinks_history_after_typed_context_error ~read_only_tool:true ()
;;

let test_keeper_shrinks_wrapped_context_error () =
  List.iter (fun notification ->
    check_keeper_shrinks_history_after_typed_context_error
      ~overflow:(wrapped_context_terminal ~notification) ~read_only_tool:false ())
    [ false; true ]
;;

let test_tool_completion_evidence_belongs_to_retry () =
  List.iter (fun second_succeeds ->
    let calls = ref 0 and acceptance_calls = ref 0 in
    let tool = Agent_core.Tool.create
      ~descriptor:(Agent_core.Tool.ordinary_descriptor
        ~call_effect:Agent_core.Tool.(Always Read_only) Agent_core.Tool_contract.Serial)
      ~name:"masc_probe" ~description:"Read with an attempt-local outcome" ~parameters:[]
      (fun _ ->
        incr calls;
        if !calls = 1 || second_succeeds then
          Ok {Agent_core.Types.content = "read"; content_blocks = None; _meta = None}
        else Error {Agent_core.Types.message = "read failed"; recoverable = true; error_class = None})
    in
    let injected = {|{"id":4,"result":{}}|} in
    let started = {|{"id":5,"result":{"turn":{"id":"turn-1"}}}|} in
    let overflow =
      {|{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-1","items":[],"status":"failed","error":{"message":"context is full","codexErrorInfo":"contextWindowExceeded"}}}}|}
    in
    let empty_completed =
      {|{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-1","items":[],"status":"completed"}}}|}
    in
    let handshake = [init_result; account_chatgpt; thread_result; injected; started] in
    with_fixture_sequence
      (handshake @ [tool_call_request; overflow])
      (handshake @ [tool_call_request; empty_completed])
      (fun cli_path ->
        let result = run_keeper_turn ~tools:[tool]
          ~session_id:fixture_trace_with_no_completed_turn
          ~accept:(fun _ -> incr acceptance_calls; false)
          ~initial_messages:(List.init 64 (fun _ -> Agent_core.Types.user_msg (String.make 4096 'x')))
          ~cli_path ~model:"gpt-fixture" () in
        check int "both attempts executed their read" 2 !calls;
        check int "only this attempt's successful tool bypasses text acceptance"
          (if second_succeeds then 0 else 1) !acceptance_calls;
        check bool "a prior successful read cannot accept the failed retry"
          second_succeeds (Result.is_ok result)))
    [false; true]
;;

let test_keeper_shrinks_lopsided_history_at_atom_boundary () =
  let capture_path =
    Filename.temp_file "masc-codex-lopsided-shrink-requests-" ".jsonl"
  in
  Fun.protect
    ~finally:(fun () -> Sys.remove capture_path)
    (fun () ->
       let injected = {|{"id":4,"result":{}}|} in
       let turn_after_injection =
         {|{"id":5,"result":{"turn":{"id":"turn-1"}}}|}
       in
       let overflow =
         {|{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-1","items":[],"status":"failed","error":{"message":"context is full","codexErrorInfo":"contextWindowExceeded"}}}}|}
       in
       let oldest = String.make 400 'o' in
       let newest = String.make 600 'n' in
       let provider_capacity_bytes = 800 in
       let initial_messages =
         [ Agent_core.Types.user_msg oldest
         ; Agent_core.Types.user_msg newest
         ]
       in
       with_fixture_sequence
         ~capture_path
         [ init_result
         ; account_chatgpt
         ; thread_result
         ; injected
         ; turn_after_injection
         ; overflow
         ]
         [ init_result
         ; account_chatgpt
         ; thread_result
         ; injected
         ; turn_after_injection
         ; item_completed
         ; turn_completed
         ]
         (fun cli_path ->
            match
              run_keeper_turn
                ~initial_messages
                ~session_id:fixture_trace_with_no_completed_turn
                ~keeper_name:"codex-fixture-lopsided-shrink"
                ~cli_path
                ~model:"gpt-fixture"
                ()
            with
            | Error error -> fail (Agent_core.Error.to_string error)
            | Ok result ->
              check
                string
                "Keeper response"
                "MASC_SUBSCRIPTION_OK"
                (keeper_response_text result));
       let injected_item_texts =
         In_channel.with_open_bin capture_path (fun input ->
           In_channel.input_lines input
           |> List.map Yojson.Safe.from_string
           |> List.filter_map (fun request ->
             if
               Yojson.Safe.Util.member "method" request
               = `String "thread/inject_items"
             then
               Some
                 (request
                  |> Yojson.Safe.Util.member "params"
                  |> Yojson.Safe.Util.member "items"
                  |> Yojson.Safe.Util.to_list
                  |> List.map (fun item ->
                    item
                    |> Yojson.Safe.Util.member "content"
                    |> Yojson.Safe.Util.to_list
                    |> List.hd
                    |> Yojson.Safe.Util.member "text"
                    |> Yojson.Safe.Util.to_string))
             else None))
       in
       match injected_item_texts with
       | [ [ first_oldest; first_newest ]; [ retry_anchor; retry_newest ] ] ->
         let encoded_oldest =
           Keeper_official_client_host.encode_history_message
             (Agent_core.Types.user_msg oldest)
         in
         let encoded_newest =
           Keeper_official_client_host.encode_history_message
             (Agent_core.Types.user_msg newest)
         in
         check string
           "first attempt keeps oldest atom"
           encoded_oldest
           first_oldest;
         check string
           "first attempt keeps newest atom"
           encoded_newest
           first_newest;
         if Astring.String.is_infix ~affix:"[compaction anchor epoch=" retry_anchor
         then ()
         else failf "retry first item lacks the compaction anchor marker; got: %s" retry_anchor;
         check string
           "retry keeps the indivisible newest atom"
           encoded_newest
           retry_newest;
         check bool "rejected history exceeds the fixture provider cap" true
           (String.length encoded_oldest + String.length encoded_newest
            > provider_capacity_bytes);
         check bool "atom-boundary retry fits the fixture provider cap" true
           (String.length encoded_newest <= provider_capacity_bytes)
       | attempts ->
         failf
           "expected [400B+600B; anchor+600B] history injections, got item counts=[%s]"
           (attempts
            |> List.map (fun items -> string_of_int (List.length items))
            |> String.concat ","))
;;

let test_keeper_dispatches_codex_turn_runtime () =
  with_fixture
    [ init_result; account_chatgpt; thread_result; turn_result; item_completed; turn_completed ]
    (fun cli_path ->
       match run_keeper_turn ~cli_path ~model:"gpt-fixture" () with
       | Error error -> fail (Agent_core.Error.to_string error)
       | Ok result ->
         check string "Keeper response" "MASC_SUBSCRIPTION_OK" (keeper_response_text result);
         check bool "measured observation" true (Option.is_some result.runtime_observation))
;;

let test_keeper_retains_codex_http_terminal () =
  let keeper_name = "codex-http-terminal-fixture" in
  let keeper_turn_id = 73 in
  let runtime_manifest_context : Masc.Keeper_runtime_manifest.turn_context =
    { manifest_keeper_name = keeper_name
    ; manifest_trace_id = fixture_trace_with_no_completed_turn
    ; manifest_keeper_turn_id = Some keeper_turn_id
    }
  in
  Log.set_level Log.Info;
  with_fixture
    [ init_result; account_chatgpt; thread_result; turn_result;
      failed_http_terminal ~turn_id:"turn-1" ~status:502 ]
    (fun cli_path ->
      let since_seq = (Log.Ring.bounds ()).total - 1 in
      let result =
        run_keeper_turn ~keeper_name ~runtime_manifest_context ~cli_path ~model:"gpt-fixture" ()
      in
      check bool "the Keeper still receives a failed turn" true (Result.is_error result);
      let rows =
        Log.Ring.recent ~since_seq ~module_filter:"Telemetry" ~order:`Oldest_first ()
        |> List.filter (fun (row : Log.Ring.entry) -> row.keeper_name = Some keeper_name)
      in
      let field key (row : Log.Ring.entry) = Yojson.Safe.Util.member key row.details in
      match rows with
      | [terminal; host] ->
          check bool "the capture is followed by a separate host rejection" true
            (field "stage" terminal = `String "runtime_execution"
             && field "outcome" terminal = `String "failure"
             && field "stage" host = `String "host_acceptance"
             && field "outcome" host = `String "rejected");
          check bool "the execution keeps the reported status and elapsed time" true
            (field "error_message" terminal = `String "Codex reported HTTP 502"
             && (match field "latency_ms" terminal with `Int ms -> ms >= 0 | _ -> false));
          check (option int) "execution is attributed to the Keeper turn"
            (Some keeper_turn_id) terminal.turn_id;
          check (option int) "host decision names the same Keeper turn"
            (Some keeper_turn_id) host.turn_id;
          check bool "the host decision joins the original captured execution" true
            (field "observation_id" terminal = field "observation_id" host)
      | _ -> fail "expected one execution event and its host rejection")
;;

let test_keeper_spawn_failure_has_no_transmitted_input () =
  let missing = Filename.temp_file "missing-keeper-codex-" ".sh" in
  Sys.remove missing;
  let reports = ref 0 in
  let result = run_keeper_turn ~cli_path:missing ~model:"gpt-fixture"
      ~on_request_attribution:(fun ~runtime_id:_ ~tools:_ ~transmitted:_ -> incr reports) () in
  check bool "missing client fails Keeper turn" true (Result.is_error result);
  check int "Keeper preparation does not claim transmission" 0 !reports
;;

let test_keeper_partial_write_retains_transport_evidence () =
  let base_path = temp_workspace "codex-input-write-" in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    with_fixture ~close_before_turn:true
      [ init_result; account_chatgpt; thread_result; turn_result; item_completed; turn_completed ]
      (fun cli_path ->
        let result = run_keeper_turn ~base_path ~cli_path ~model:"gpt-fixture"
            ~goal:(String.make 1_100_000 'x') () in
        (match result with
         | Error error ->
           (match Keeper_internal_error.classify_masc_internal_error error with
            | Some (Provider_attempt_effect_fenced { effect_disposition; _ }) ->
              check bool "partial dispatch cannot be replayed automatically" false
                (Keeper_provider_attempt_effect.allows_same_turn_retry effect_disposition)
            | _ -> fail (Agent_core.Error.to_string error))
         | Ok _ -> fail "partial input dispatch completed a Keeper turn");
        match Keeper_official_client_session_store.load ~base_path ~keeper_name:"codex-fixture" |> Result.map_error Keeper_official_client_session_store.read_error_to_string with
        | Ok (Some { phase = Recovery_required
            { failure = Transport_interrupted; _ }; _ }) -> ()
        | Ok _ -> fail "partial write lost durable transport recovery evidence"
        | Error detail -> fail detail))
;;

let test_keeper_post_write_observer_failure_cannot_retry () =
  with_fixture
    [ init_result; account_chatgpt; thread_result; turn_result; item_completed; turn_completed ]
    (fun cli_path ->
      let calls = ref 0 in
      let result = run_keeper_turn ~cli_path ~model:"gpt-fixture"
        ~on_request_attribution:(fun ~runtime_id:_ ~tools:_ ~transmitted:_ ->
          incr calls; failwith "fixture attribution failed after dispatch") () in
      check int "one completed write reached the observer" 1 !calls;
      match result with
      | Error error ->
        (match Keeper_internal_error.classify_masc_internal_error error with
         | Some (Provider_attempt_effect_fenced { effect_disposition; _ }) ->
           check bool "observer failure cannot replay the dispatched input" false
             (Keeper_provider_attempt_effect.allows_same_turn_retry effect_disposition)
         | _ -> fail (Agent_core.Error.to_string error))
      | Ok _ -> fail "failed attribution completed a Keeper turn")
;;

let test_keeper_projects_codex_live_stream () =
  let stream_events = ref [] in
  let tool =
    Agent_core.Tool.create
      ~name:"masc_probe"
      ~description:"Return a deterministic fixture marker"
      ~parameters:
        [ { Agent_core.Types.name = "marker"
          ; description = "Fixture marker"
          ; param_type = String
          ; required = true
          }
        ]
      (fun _ ->
         Ok { Agent_core.Types.content = "MASC_TOOL_RESULT"; content_blocks = None; _meta = None })
  in
  with_fixture
    [ init_result
    ; account_chatgpt
    ; thread_result
    ; turn_result
    ; agent_message_delta
    ; tool_call_request
    ; item_completed
    ; turn_completed
    ]
    (fun cli_path ->
       match
         run_keeper_turn
           ~tools:[ tool ]
           ~on_event:(fun event -> stream_events := event :: !stream_events)
           ~cli_path
           ~model:"gpt-fixture"
           ()
       with
       | Error error -> fail (Agent_core.Error.to_string error)
       | Ok _ ->
         let open Agent_core.Types in
         (match List.rev !stream_events with
          | [ MessageStart { id = "turn-1"; model = "gpt-fixture"; usage = None }
            ; ContentBlockDelta { index = 0; delta = TextDelta "MASC_" }
            ; ContentBlockStart
                { index = 1
                ; content_type = "tool_use"
                ; tool_id = Some "call-1"
                ; tool_name = Some "masc_probe"
                }
            ; ContentBlockDelta
                { index = 1; delta = InputJsonSnapshot arguments }
            ; ContentBlockStop { index = 1 }
            ; ContentBlockDelta
                { index = 0; delta = TextDelta "SUBSCRIPTION_OK" }
            ; ContentBlockStop { index = 0 }
            ; MessageDelta { stop_reason = Some EndTurn; usage = None }
            ; MessageStop
            ] ->
            check string
              "Keeper stream arguments"
              {|{"marker":"from-codex"}|}
              arguments
          | _ -> fail "Keeper did not preserve the Codex live event sequence"))
;;

let final_answer_delta =
  {|{"method":"item/agentMessage/delta","params":{"threadId":"thread-1","turnId":"turn-1","itemId":"message-1","delta":"완"}}|}
;;

let final_answer_completed =
  {|{"method":"item/completed","params":{"threadId":"thread-1","turnId":"turn-1","completedAtMs":2,"item":{"type":"agentMessage","id":"message-1","text":"완료","phase":"final_answer"}}}|}
;;

let two_message_turn_completed =
  {|{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-1","items":[{"type":"agentMessage","id":"commentary-1","text":"확인할게요.","phase":"commentary"},{"type":"agentMessage","id":"message-1","text":"완료","phase":"final_answer"}],"status":"completed"}}}|}
;;

let streamed_text events =
  List.filter_map
    (function
      | Agent_core.Types.ContentBlockDelta { delta = Agent_core.Types.TextDelta text; _ } ->
        Some text
      | _ -> None)
    events
  |> String.concat ""
;;

(* Every chat surface appends the stream's text deltas, so the two items
   read "확인할게요.완료" until a break went between them. The recorded
   reply is the final answer alone, and the suffix it adds continues the
   last item, not the whole stream. *)
let test_keeper_separates_codex_agent_messages () =
  let stream_events = ref [] in
  with_fixture
    [ init_result
    ; account_chatgpt
    ; thread_result
    ; turn_result
    ; commentary_delta
    ; commentary_completed
    ; final_answer_delta
    ; final_answer_completed
    ; two_message_turn_completed
    ]
    (fun cli_path ->
       match
         run_keeper_turn
           ~on_event:(fun event -> stream_events := event :: !stream_events)
           ~cli_path
           ~model:"gpt-fixture"
           ()
       with
       | Error error -> fail (Agent_core.Error.to_string error)
       | Ok result ->
         let events = List.rev !stream_events in
         let open Agent_core.Types in
         (match events with
          | [ MessageStart { id = "turn-1"; model = "gpt-fixture"; usage = None }
            ; ContentBlockDelta { index = 0; delta = TextDelta "확인할게요." }
            ; ContentBlockStop { index = 0 }
            ; ContentBlockDelta { index = 1; delta = TextDelta "\n\n완" }
            ; ContentBlockDelta { index = 1; delta = TextDelta "료" }
            ; ContentBlockStop { index = 1 }
            ; MessageDelta { stop_reason = Some EndTurn; usage = None }
            ; MessageStop
            ] -> ()
          | _ -> fail "Keeper did not stream the two Codex items apart");
         check string "each item once, apart" "확인할게요.\n\n완료" (streamed_text events);
         check string "Keeper response" "완료" (keeper_response_text result))
;;

let test_agent_message_delta_without_item_id_streams () =
  let stream_events = ref [] in
  with_fixture
    [ init_result
    ; account_chatgpt
    ; thread_result
    ; turn_result
    ; {|{"method":"item/agentMessage/delta","params":{"threadId":"thread-1","turnId":"turn-1","itemId":"","delta":"MASC_"}}|}
    ; {|{"method":"item/agentMessage/delta","params":{"threadId":"thread-1","turnId":"turn-1","delta":"SUBSCRIPTION_OK"}}|}
    ; item_completed
    ; turn_completed
    ]
    (fun path ->
       match
         run_fixture
           ~on_stream_event:(fun event -> stream_events := event :: !stream_events)
           path
       with
       | Error error -> fail (Runtime_codex_error.error_to_string error)
       | Ok _ ->
         let open Runtime_codex_turn in
         (match List.rev !stream_events with
          | [ Turn_started _
            ; Text_delta { item_id = None; delta = "MASC_" }
            ; Text_delta { item_id = None; delta = "SUBSCRIPTION_OK" }
            ; Text_completed { item_id = Some "message-1"; source = Adopted_anonymous_content }
            ; Turn_finished { text = "MASC_SUBSCRIPTION_OK" }
            ] -> ()
          | _ -> fail "an agentMessage delta without an itemId did not stream unnamed"))
;;

let test_keeper_codex_raw_trace_contains_actual_tool_and_response () =
  let base_path = temp_workspace "masc-codex-raw-trace-" in
  let raw_trace_path = Filename.concat base_path "official-codex-raw.jsonl" in
  let tool =
    Agent_core.Tool.create
      ~name:"masc_probe"
      ~description:"Return a deterministic RAW fixture marker"
      ~parameters:
        [ { Agent_core.Types.name = "marker"
          ; description = "Fixture marker"
          ; param_type = String
          ; required = true
          }
        ]
      (fun input ->
         check string
           "RAW fixture tool sees actual input"
           "from-codex"
           Yojson.Safe.Util.(input |> member "marker" |> to_string);
         Ok { Agent_core.Types.content = "MASC_TOOL_RESULT"; content_blocks = None; _meta = None })
  in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         [ init_result
         ; account_chatgpt
         ; thread_result
         ; turn_result
         ; tool_call_request
         ; item_completed
         ; turn_completed
         ]
         (fun cli_path ->
            match
              run_keeper_turn
                ~tools:[ tool ]
                ~base_path
                ~raw_trace_path
                ~cli_path
                ~model:"gpt-fixture"
                ()
            with
            | Error error -> fail (Agent_core.Error.to_string error)
            | Ok result ->
              (match result.trace_ref with
               | None -> fail "official Codex turn did not return a RAW trace reference"
               | Some trace_ref ->
                 check string "RAW trace path" raw_trace_path trace_ref.path);
              let records =
                match Agent_core.Raw_trace.read_all ~path:raw_trace_path () with
                | Ok records -> records
                | Error error -> fail (Agent_core.Error.to_string error)
              in
              let kinds =
                List.map
                  (fun (record : Agent_core.Raw_trace.record) -> record.record_type)
                  records
              in
              List.iter
                (fun kind ->
                   check bool
                     ("RAW contains " ^ Agent_core.Raw_trace.record_type_to_string kind)
                     true
                     (List.mem kind kinds))
                [ Agent_core.Raw_trace.Run_started
                ; Tool_execution_started
                ; Tool_execution_finished
                ; Assistant_block
                ; Run_finished
                ];
              let tool_start =
                List.find
                  (fun (record : Agent_core.Raw_trace.record) ->
                     record.record_type = Tool_execution_started)
                  records
              in
              check string
                "RAW retains actual tool input"
                "from-codex"
                Yojson.Safe.Util.(
                  Option.get tool_start.tool_input |> member "marker" |> to_string);
              let tool_finish =
                List.find
                  (fun (record : Agent_core.Raw_trace.record) ->
                     record.record_type = Tool_execution_finished)
                  records
              in
              check
                (option string)
                "RAW retains actual tool output"
                (Some "MASC_TOOL_RESULT")
                tool_finish.tool_result;
              let finished =
                List.find
                  (fun (record : Agent_core.Raw_trace.record) ->
                     record.record_type = Run_finished)
                  records
              in
              check
                (option string)
                "RAW retains actual final response"
                (Some "MASC_SUBSCRIPTION_OK")
                finished.final_text))
;;

let test_keeper_codex_raw_trace_separates_native_tool_observation () =
  let base_path = temp_workspace "masc-codex-native-raw-trace-" in
  let raw_trace_path = Filename.concat base_path "official-codex-native-raw.jsonl" in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         [ init_result
         ; account_chatgpt
         ; thread_result
         ; turn_result
         ; native_command_started
         ; native_command_completed
         ; item_completed
         ; turn_completed
         ]
         (fun cli_path ->
            match
              run_keeper_turn
                ~base_path
                ~raw_trace_path
                ~cli_path
                ~model:"gpt-fixture"
                ()
            with
            | Error error -> fail (Agent_core.Error.to_string error)
            | Ok _ ->
              let records =
                match Agent_core.Raw_trace.read_all ~path:raw_trace_path () with
                | Ok records -> records
                | Error error -> fail (Agent_core.Error.to_string error)
              in
              let records_of_type record_type =
                List.filter
                  (fun (record : Agent_core.Raw_trace.record) ->
                     record.record_type = record_type)
                  records
              in
              check int
                "one native start"
                1
                (List.length (records_of_type Native_tool_started));
              check int
                "one native finish"
                1
                (List.length (records_of_type Native_tool_finished));
              check int
                "no MASC execution start"
                0
                (List.length (records_of_type Tool_execution_started));
              check int
                "no MASC execution finish"
                0
                (List.length (records_of_type Tool_execution_finished));
              let native_start = List.hd (records_of_type Native_tool_started) in
              (* Native identity lives in its own typed field: the raw-trace
                 writer refuses a native record that also carries
                 [tool_use_id] ("native tool record cannot also carry
                 tool_use_id"), so the id must be read from
                 [native_tool_identity]. *)
              check
                (option string)
                "native call id"
                (Some "native-command-1")
                (match native_start.native_tool_identity with
                 | Some (Agent_core.Raw_trace.Call_id call_id) -> Some call_id
                 | Some (Agent_core.Raw_trace.Provider_step _) | None -> None);
              check
                (option string)
                "native record carries no MASC tool_use_id"
                None
                native_start.tool_use_id;
              check
                (option string)
                "native tool name"
                (Some "commandExecution")
                native_start.tool_name))
;;

let test_keeper_protocol_failure_enters_recovery () =
  let base_path = temp_workspace "masc-codex-runtime-recovery-" in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         [ "not-json"
         ; account_chatgpt
         ; thread_result
         ; turn_result
         ; item_completed
         ; turn_completed
         ]
         (fun cli_path ->
            (match
               run_keeper_turn
                 ~base_path
                 ~cli_path
                 ~model:"gpt-fixture"
                 ()
             with
             | Error _ -> ()
             | Ok _ -> fail "malformed official-client response completed the Keeper turn");
            let recovery =
              match
                Keeper_official_client_session_store.load
                  ~base_path
                  ~keeper_name:"codex-fixture"
              |> Result.map_error Keeper_official_client_session_store.read_error_to_string
              with
              | Error detail -> fail detail
              | Ok None -> fail "failed Codex turn left no durable recovery state"
              | Ok (Some state) -> state
            in
            (match recovery.phase with
             | Recovery_required required ->
               check bool
                 "runtime failure class"
                 true
                 (required.failure = Protocol_failed);
               check (option string) "no observed session" None required.observed_session_id
             | Ready | Start _ | Active _ | Turn_inflight _ | Settled _ ->
               fail "failed Codex runtime claim was not converted to recovery-required");
            let next_claim =
              Keeper_official_client_session_store.plan_claim
                ~expected:(Some recovery)
                ~client_kind:Codex
                ~runtime_id:recovery.runtime_id
              |> Result.get_ok
            in
            check int
              "failed provider session is superseded at a fresh ordinal"
              1
              next_claim.turn_count;
            check
              (option string)
              "failed provider session is not resumed"
              None
              (Option.map
                 (fun (settlement : Keeper_official_client_session_store.settlement) ->
                    settlement.session_id)
                 next_claim.previous_settlement)))
;;

let test_keeper_resumes_persisted_codex_thread () =
  let base_path = temp_workspace "masc-codex-resume-" in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         [ init_result
         ; account_chatgpt
         ; thread_result
         ; turn_result
         ; item_completed
         ; turn_completed
         ]
         (fun cli_path ->
            match
              run_keeper_turn
                ~base_path
                ~cli_path
                ~model:"gpt-fixture"
                ()
            with
            | Error error -> fail (Agent_core.Error.to_string error)
            | Ok result -> check int "initial turn count" 1 result.turns);
       let before_turn_ordinal = ref 0 in
       let after_turn_ordinal = ref 0 in
       let hooks : Agent_core.Hooks.hooks =
         { Agent_core.Hooks.empty with
           before_turn =
             Some
               (function
                 | BeforeTurn { turn; _ } ->
                   before_turn_ordinal := turn;
                   Continue
                 | _ -> Continue)
         ; after_turn =
             Some
               (function
                 | AfterTurn { turn; _ } ->
                   after_turn_ordinal := turn;
                   Continue
                 | _ -> Continue)
         }
       in
       with_fixture
         [ init_result
         ; account_chatgpt
         ; thread_result
         ; resumed_turn_result
         ; resumed_item_completed
         ; resumed_turn_completed
         ]
         (fun cli_path ->
            match
              run_keeper_turn
                ~base_path
                ~hooks
                ~goal:"Return the resumed fixture marker"
                ~cli_path
                ~model:"gpt-fixture"
                ()
            with
            | Error error -> fail (Agent_core.Error.to_string error)
            | Ok result ->
              check string "resumed response" "MASC_RESUMED_OK" (keeper_response_text result);
              check string "official thread" "thread-1" result.session_id;
              check bool "a resume does not inherit the previous start reason" true
                (match (Option.get result.runtime_observation).client_session with
                 | Some (Codex_resume _) -> true
                 | Some (Codex_start _ | Claude_code_session _ | Acp_session _) | None -> false);
              check int "cumulative turns" 2 result.turns;
              check int "before-turn ordinal" 2 !before_turn_ordinal;
              check int "after-turn ordinal" 2 !after_turn_ordinal);
       match
         Keeper_official_client_session_store.load
           ~base_path
           ~keeper_name:"codex-fixture"
       |> Result.map_error Keeper_official_client_session_store.read_error_to_string
       with
       | Error detail -> fail detail
       | Ok None -> fail "resumed Codex binding disappeared"
       | Ok (Some binding) -> check int "stored turns" 2 binding.turn_count)
;;

(* A fork may ask before Codex starts and no longer when Codex has answered.
   Codex answers twice before the question goes out. *)
let test_a_fork_that_ends_while_codex_starts_sends_no_question () =
  let run ~ends_after =
    let base_path = temp_workspace "masc-codex-fork-" in
    Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
      let capture = Filename.concat base_path "fork.jsonl" in
      Out_channel.with_open_bin capture ignore;
      let methods () =
        List.map (fun request -> Yojson.Safe.Util.(request |> member "method" |> to_string))
          (captured_requests capture)
      in
      let may_ask () =
        match ends_after with
        | Some last when List.mem last (methods ()) ->
          Error (Agent_core.Error.Internal "the fork ended")
        | Some _ | None -> Ok ()
      in
      let result =
        with_fixture ~capture_path:capture
          [ init_result; account_chatgpt; isolated_thread_result; turn_result; item_completed
          ; turn_completed ]
          (fun cli_path ->
            run_keeper_turn ~base_path ~cli_path ~model:"gpt-fixture"
              ~walk_owner:(Keeper_walk_owner.Fork_walk { forked_keeper = "codex-fixture" })
              ~input_source:Keeper_request_source.(Sessionless Fork_snapshot)
              ~on_checkpoint_prepared:may_ask ())
      in
      result, methods ())
  in
  let handshake = [ "initialize"; "initialized"; "account/read" ] in
  List.iter
    (fun (last, sent) ->
       let result, methods = run ~ends_after:(Some last) in
       check bool ("no answer after " ^ last) true (Result.is_error result);
       check (list string) ("nothing is sent after " ^ last) sent methods)
    [ "account/read", handshake; "thread/start", handshake @ [ "thread/start" ] ];
  let result, methods = run ~ends_after:None in
  (match result with
   | Error error -> fail (Agent_core.Error.to_string error)
   | Ok result ->
     check string "a fork that may still ask is answered" "MASC_SUBSCRIPTION_OK"
       (keeper_response_text result));
  check (list string) "its question is sent" (handshake @ [ "thread/start"; "turn/start" ]) methods
;;

let with_settled_codex_thread f =
  let module Store = Keeper_official_client_session_store in
  let base_path = temp_workspace "masc-codex-setup-refusal-" in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    with_fixture
      [ init_result; account_chatgpt; thread_result; turn_result; item_completed; turn_completed ]
      (fun cli_path ->
        match run_keeper_turn ~base_path ~cli_path ~model:"gpt-fixture" () with
        | Ok result -> check int "seeded completed turn" 1 result.turns
        | Error error -> fail (Agent_core.Error.to_string error));
    let load () =
      match Store.load ~base_path ~keeper_name:"codex-fixture"
        |> Result.map_error Store.read_error_to_string with
      | Ok (Some binding) -> binding
      | Ok None -> fail "the completed native session disappeared"
      | Error detail -> fail detail
    in
    let before = load () in
    let settled = match before.phase with
      | Store.Settled settled -> settled
      | Ready | Start _ | Active _ | Turn_inflight _ | Recovery_required _ ->
        fail "the first real Keeper turn did not settle"
    in
    let checkpoint : Keeper_semantic_execution.official_client_checkpoint =
      { client_kind = Codex; runtime_id = before.runtime_id
      ; session_id = settled.session_id; turn_id = settled.turn_id
      ; tool_surface_sha256 = before.tool_surface_sha256
      ; frame = Keeper_repetition_snapshot.empty }
    in
    f ~base_path ~load ~before ~checkpoint)
;;

let fixture_rpc_refusal id =
  Printf.sprintf
    {|{"id":%d,"error":{"code":-32603,"message":"opaque fixture refusal","data":{"fixture":"identical"}}}|}
    id
;;

let test_keeper_setup_rpc_refusal_preserves_session ~responses ~methods ~error_type ~detail () =
  let module Store = Keeper_official_client_session_store in
  with_settled_codex_thread (fun ~base_path ~load ~before ~checkpoint ->
    let capture = Filename.concat base_path "setup-refusal.jsonl" in
    let reports = ref 0 in
    with_fixture ~capture_path:capture responses (fun cli_path ->
      match run_keeper_turn ~base_path ~cli_path ~model:"gpt-fixture"
        ~system_prompt:"Unsent System context from the refused setup attempt."
        ~on_request_attribution:(fun ~runtime_id:_ ~tools:_ ~transmitted:_ -> incr reports) () with
      | Error error ->
        let expected = Agent_core.Error.Provider
          (Llm_provider.Error.ProviderReportedError
            { provider = "codex_app_server"; error_type = Some error_type; detail }) in
        check string "original RPC error remains visible"
          (Agent_core.Error.to_string expected) (Agent_core.Error.to_string error)
      | Ok _ -> fail "setup RPC refusal completed a Keeper turn");
    check (list string) "setup refusal sent no thread, input or tool request" methods
      (List.map (fun request -> Yojson.Safe.Util.(request |> member "method" |> to_string))
        (captured_requests capture));
    check int "setup refusal reports no transmitted input" 0 !reports;
    let after = load () in
    check bool "setup refusal preserves the exact settled native turn" true
      (after.phase = before.phase);
    check int "setup refusal consumes no provider ordinal" before.turn_count after.turn_count;
    check bool "unsent changed System context cannot replace acknowledged context" true
      (after.context_frontier = before.context_frontier);
    check bool "the original exact-session continuation remains admissible" true
      (Store.validate_continuation ~checkpoint ~expected:(Some after)
        ~client_kind:Codex ~runtime_id:before.runtime_id
        ~tool_surface_sha256:before.tool_surface_sha256 = Ok ());
    let resumed_capture = Filename.concat base_path "after-setup-refusal.jsonl" in
    with_fixture ~capture_path:resumed_capture
      [ init_result; account_chatgpt; thread_result; resumed_turn_result
      ; resumed_item_completed; resumed_turn_completed ]
      (fun cli_path ->
        match run_keeper_turn ~base_path ~cli_path ~model:"gpt-fixture" () with
        | Error error -> fail (Agent_core.Error.to_string error)
        | Ok result ->
          check string "next request actually resumes the original thread" checkpoint.session_id result.session_id;
          check int "only the next successful turn advances the ordinal" 2 result.turns;
          check string "resumed response" "MASC_RESUMED_OK" (keeper_response_text result));
    let open Yojson.Safe.Util in
    let requests = captured_requests resumed_capture in
    check (list string) "next wire resumes without a replacement or unsent-context receipt"
      ["initialize"; "initialized"; "account/read"; "thread/resume"; "turn/start"]
      (List.map (fun row -> row |> member "method" |> to_string) requests);
    let resume = List.find (fun row -> member "method" row = `String "thread/resume") requests in
    check string "resume names the original thread on the wire" checkpoint.session_id
      (resume |> member "params" |> member "threadId" |> to_string);
    check int "the next completed ordinal is durable" 2 (load ()).turn_count)
;;

let test_keeper_resume_rpc_refusal_keeps_fresh_recovery () =
  let module Store = Keeper_official_client_session_store in
  with_settled_codex_thread (fun ~base_path ~load ~before ~checkpoint ->
    let capture = Filename.concat base_path "resume-refusal.jsonl" in
    with_fixture ~capture_path:capture
      [init_result; account_chatgpt; fixture_rpc_refusal 3]
      (fun cli_path ->
        match run_keeper_turn ~base_path ~cli_path ~model:"gpt-fixture" () with
        | Error error ->
          let expected = Agent_core.Error.Provider
            (Llm_provider.Error.ProviderReportedError
              { provider = "codex_app_server"; error_type = Some "rpc_error"
              ; detail = "thread/resume (code -32603): opaque fixture refusal" }) in
          check string "the same opaque refusal remains a resume RPC error"
            (Agent_core.Error.to_string expected) (Agent_core.Error.to_string error)
        | Ok _ -> fail "refused thread/resume completed a Keeper turn");
    check (list string) "the refused resume really wrote its context request"
      ["initialize"; "initialized"; "account/read"; "thread/resume"]
      (List.map (fun request -> Yojson.Safe.Util.(request |> member "method" |> to_string))
        (captured_requests capture));
    let after = load () in
    (match after.phase with
     | Store.Recovery_required recovery ->
       check bool "resume refusal retains protocol recovery" true (recovery.failure = Protocol_failed)
     | Ready | Start _ | Active _ | Turn_inflight _ | Settled _ ->
       fail "a rejected native thread was restored as resumable");
    check bool "the refused original continuation remains unavailable" true
      (Result.is_error (Store.validate_continuation ~checkpoint ~expected:(Some after)
        ~client_kind:Codex ~runtime_id:before.runtime_id
        ~tool_surface_sha256:before.tool_surface_sha256));
    let fresh_capture = Filename.concat base_path "after-resume-refusal.jsonl" in
    let fresh_responses = List.map
      (String_util.replace_substring ~needle:"thread-1" ~by:"replacement-thread")
      [thread_result; turn_result; item_completed; turn_completed] in
    with_fixture ~capture_path:fresh_capture ([init_result; account_chatgpt] @ fresh_responses)
      (fun cli_path ->
        match run_keeper_turn ~base_path ~cli_path ~model:"gpt-fixture" () with
        | Error error -> fail (Agent_core.Error.to_string error)
        | Ok result ->
          check string "resume refusal still recovers into a replacement thread"
            "replacement-thread" result.session_id;
          check bool "a refused resume is recorded as recovery" true
            ((Option.get result.runtime_observation).client_session
             = Some (Runtime_observation.Codex_start Recovery_restart));
          check int "replacement thread starts at its own first turn" 1 result.turns);
    let fresh_requests = captured_requests fresh_capture in
    check (list string) "next wire starts fresh after a rejected resume"
      [ "initialize"; "initialized"; "account/read"; "thread/start"; "turn/start"
      ; "initialize"; "initialized"; "thread/delete" ]
      (List.map (fun request -> Yojson.Safe.Util.(request |> member "method" |> to_string))
        fresh_requests);
    check (list string) "the turn-end delete names the forgotten original thread"
      ["thread-1"]
      (List.map (fun request -> Yojson.Safe.Util.(request |> member "params" |> member "threadId" |> to_string))
        (List.filter
           (fun request -> Yojson.Safe.Util.(request |> member "method" = `String "thread/delete"))
           fresh_requests)))
;;

let test_keeper_rejects_unprojected_turn_parameters () =
  let hooks : Agent_core.Hooks.hooks =
    { Agent_core.Hooks.empty with
      before_turn_params =
        Some
          (function
            | BeforeTurnParams { current_params; _ } ->
              AdjustParams { current_params with temperature = Some 0.2 }
            | _ -> Continue)
    }
  in
  with_fixture
    [ init_result
    ; account_chatgpt
    ; thread_result
    ; turn_result
    ; item_completed
    ; turn_completed
    ]
    (fun cli_path ->
       match run_keeper_turn ~hooks ~cli_path ~model:"gpt-fixture" () with
       | Error
           (Agent_core.Error.Config
             (Agent_core.Error.InvalidConfig { field; detail = _ })) ->
         check string "rejected parameter" "temperature" field
       | Error error -> fail (Agent_core.Error.to_string error)
       | Ok _ -> fail "unprojected temperature was silently ignored")
;;

let test_official_client_host_text_projection_is_hard_cut () =
  (match
     Keeper_official_client_host.text_of_blocks
       ~runtime_label:"fixture"
       ~field:"messages"
       [ Agent_core.Types.Text "first"; Text "second" ]
   with
   | Ok text -> check string "text blocks preserve order" "first\nsecond" text
   | Error error -> fail (Agent_core.Error.to_string error));
  match
    Keeper_official_client_host.text_of_blocks
      ~runtime_label:"fixture"
      ~field:"messages"
      [ Agent_core.Types.Thinking { content = "private"; signature = None } ]
  with
  | Error (Agent_core.Error.Config (Agent_core.Error.InvalidConfig { field; _ })) ->
    check string "rejected field" "messages" field
  | Error error -> fail (Agent_core.Error.to_string error)
  | Ok _ -> fail "non-text official-client projection was silently admitted"
;;

let suites =
  [ ( "Keeper turns"
    , [ test_case
            "Keeper dispatches Codex runtime"
            `Quick
            test_keeper_dispatches_codex_turn_runtime
      ; test_case "Keeper retains the Codex HTTP terminal" `Quick
            test_keeper_retains_codex_http_terminal
      ; test_case "Keeper spawn failure has no transmitted input" `Quick
            test_keeper_spawn_failure_has_no_transmitted_input
      ; test_case "Keeper partial write retains transport evidence" `Quick
            test_keeper_partial_write_retains_transport_evidence
      ; test_case "post-write observer failure cannot retry" `Quick
            test_keeper_post_write_observer_failure_cannot_retry
      ; test_case
            "Keeper maps official context error to typed core error"
            `Quick
            test_keeper_maps_official_context_error_to_typed_core_error
      ; test_case "blank completion completes and keeps the session" `Quick
            test_blank_completion_completes_and_keeps_session
      ; test_case
            "Keeper does not retry context error after tool effect"
            `Quick
            test_keeper_does_not_retry_context_error_after_tool_effect
      ; test_case
            "Keeper shrinks history after typed context error"
            `Quick
            test_keeper_shrinks_history_after_typed_context_error
      ; test_case "Keeper shrinks after a declared read-only tool" `Quick
            test_keeper_shrinks_after_read_only_tool
      ; test_case "Keeper shrinks history after a wrapped Responses context error" `Quick
            test_keeper_shrinks_wrapped_context_error
      ; test_case "tool completion evidence belongs to its retry" `Quick
            test_tool_completion_evidence_belongs_to_retry
      ; test_case
            "Keeper shrinks lopsided history at an atom boundary"
            `Quick
            test_keeper_shrinks_lopsided_history_at_atom_boundary
      ; test_case
            "Keeper projects Codex live stream"
            `Quick
            test_keeper_projects_codex_live_stream
      ; test_case
            "Keeper streams two Codex agentMessage items apart"
            `Quick
            test_keeper_separates_codex_agent_messages
      ; test_case
            "agentMessage delta without itemId still streams"
            `Quick
            test_agent_message_delta_without_item_id_streams
      ; test_case
            "Keeper Codex RAW contains tool and response"
            `Quick
            test_keeper_codex_raw_trace_contains_actual_tool_and_response
      ; test_case
            "Keeper Codex RAW separates native tools"
            `Quick
            test_keeper_codex_raw_trace_separates_native_tool_observation
      ; test_case
            "Keeper protocol failure enters recovery"
            `Quick
            test_keeper_protocol_failure_enters_recovery
      ; test_case
            "Keeper resumes persisted Codex thread"
            `Quick
            test_keeper_resumes_persisted_codex_thread
      ; test_case
            "a fork that ends while Codex starts sends no question"
            `Quick
            test_a_fork_that_ends_while_codex_starts_sends_no_question
      ; test_case
            "Keeper initialize RPC refusal preserves the native session"
            `Quick
            (test_keeper_setup_rpc_refusal_preserves_session
              ~responses:[fixture_rpc_refusal 1; account_chatgpt; thread_result]
              ~methods:["initialize"]
              ~error_type:"rpc_error"
              ~detail:"initialize (code -32603): opaque fixture refusal")
      ; test_case
            "Keeper account RPC refusal preserves the native session"
            `Quick
            (test_keeper_setup_rpc_refusal_preserves_session
              ~responses:[init_result; fixture_rpc_refusal 2; thread_result]
              ~methods:["initialize"; "initialized"; "account/read"]
              ~error_type:"account_read_failed"
              ~detail:"Codex app-server RPC account/read failed (code -32603): opaque fixture refusal")
      ; test_case
            "Keeper resume RPC refusal keeps fresh recovery"
            `Quick
            test_keeper_resume_rpc_refusal_keeps_fresh_recovery
      ; test_case
            "Keeper rejects unprojected turn parameters"
            `Quick
            test_keeper_rejects_unprojected_turn_parameters
      ; test_case
            "shared host text projection is hard-cut"
            `Quick
            test_official_client_host_text_projection_is_hard_cut
      ] )
  ]

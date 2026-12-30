open Alcotest
open Masc
open Test_runtime_codex_app_server_fixture

let test_protocol_eof_after_turn_write () =
  with_fixture ~stall_after_final_line_s:0.
    [init_result; account_chatgpt; thread_result] (fun path ->
      let started = ref false and observations = ref [] in
      let accepted = function
        | Error (Runtime_codex_error.Process_exited { turn_accepted; _ }) -> turn_accepted
        | Error error -> fail (Runtime_codex_error.error_to_string error)
        | Ok _ -> fail "expected EOF before turn acknowledgement" in
      let result = run_fixture path
        ~on_context_submission:(function
          | Runtime_codex_wire.Turn_start -> started := true
          | Thread_start | Thread_resume | Thread_inject_items | Dynamic_tool_response -> ())
        ~on_protocol_result:(fun result -> observations := result :: !observations) in
      check bool "the complete request was sent" true !started;
      check bool "the returned error prevents replay" true (accepted result);
      check (list bool) "one protocol observation with the same fence"
        [true] (List.map accepted !observations))
;;

let test_concurrent_tool_does_not_block_status () =
  let status, signal_status = Eio.Promise.create () in
  let order = ref [] in
  let tool = dispatch_tool
    ~execution_mode:(fun _ -> Agent_core.Tool_contract.Concurrent)
    ~call_effect:Agent_core.Tool.(Always Read_only)
    (fun ~call_id _ ->
      if call_id = "call-1" then Eio.Promise.await status
      else Eio.Promise.resolve signal_status ();
      order := call_id :: !order;
      tool_response call_id) in
  with_fixture ~await_dynamic_tools:false
    [init_result; account_chatgpt; thread_result; turn_result;
     dispatch_request 1 1; dispatch_request 2 2; item_completed; turn_completed]
    (fun path ->
      before_fixture_terminal path 2;
      match run_fixture ~dynamic_tools:[tool] path with
      | Error error -> fail (Runtime_codex_error.error_to_string error)
      | Ok result ->
        check int "both calls settled" 2 result.dynamic_tool_calls;
        check (list string) "status releases the pending read" ["call-2"; "call-1"]
          (List.rev !order))
;;

let test_concurrent_tool_stops_keep_authoritative_outcome ~first ~second
    ~(expected : Runtime_codex_turn.host_stop option) () =
  let second_started, signal_second_started = Eio.Promise.create () in
  let first_written, signal_first_written = Eio.Promise.create () in
  let effects = ref [] and responses = ref [] in
  let tool = dispatch_tool
    ~execution_mode:(fun _ -> Agent_core.Tool_contract.Concurrent)
    ~call_effect:Agent_core.Tool.(Always Effect_possible)
    (fun ~call_id _ ->
      let stop =
        if call_id = "call-1" then begin
          Eio.Promise.await second_started;
          first
        end else begin
          Eio.Promise.resolve signal_second_started ();
          Eio.Promise.await first_written;
          second
        end
      in
      effects := call_id :: !effects;
      { (tool_response call_id) with
        success = not (Option.exists Runtime_official_client_tool.host_stop_failed stop);
        abort_turn = stop;
        on_response_sent = Some (fun () ->
          responses := call_id :: !responses;
          if call_id = "call-1" then Eio.Promise.resolve signal_first_written ()) }) in
  with_fixture ~await_dynamic_tools:false
    [init_result; account_chatgpt; thread_result; turn_result;
     dispatch_request 1 1; dispatch_request 2 2; item_completed; turn_completed]
    (fun path ->
      before_fixture_terminal path 2;
      let actual = run_fixture ~dynamic_tools:[tool] path in
      check (list string) "both admitted tool handlers run once" ["call-1"; "call-2"]
        (List.rev !effects);
      check (list string) "both original responses are written once" ["call-1"; "call-2"]
        (List.rev !responses);
      match expected, actual with
      | None, Ok result -> check int "normal provider completion remains available" 2 result.dynamic_tool_calls
      | Some expected, Error (Runtime_codex_error.Stopped_by_host actual) ->
        (* This is the same consumer used by Keeper_codex_runtime's settled
           host-stop branch, rather than a test-only outcome projection. *)
        let consumed = Keeper_official_client_finish.host_stop_result
          ~keeper_name:"fixture-keeper"
          ~runtime_id:"codex.fixture" ~model:"fixture" ~session_id:"thread-1"
          ~turn_id:"turn-1" ~provider_turn_ordinal:1 ~turns_used:1
          ~latency_ms:None ~request_context:None actual in
        (match expected, consumed with
         | Terminal_tool_boundary {outcome = Terminal_failed _; _}, Error _ -> ()
         | Terminal_tool_boundary {outcome = Terminal_completed; _},
           Ok {Runtime_agent.stop_reason = Completed _; _} -> ()
         | Terminal_tool_boundary {outcome = Durable_stimulus_deferred; _},
           Ok {Runtime_agent.stop_reason = Yielded_to_durable_stimulus _; _} -> ()
         | _ -> fail "the actual Keeper consumer received the wrong authoritative outcome");
        check bool "the exact authoritative stop is preserved" true (actual = expected)
      | _, Error error -> fail (Runtime_codex_error.error_to_string error)
      | Some _, Ok _ -> fail "the provider completed instead of preserving the host outcome")
;;

let test_concurrent_tool_stop_orderings () =
  let deferred : Runtime_codex_turn.host_stop =
    Terminal_tool_boundary {tool_name="masc_probe";outcome=Durable_stimulus_deferred} in
  let completed : Runtime_codex_turn.host_stop =
    Terminal_tool_boundary {tool_name="masc_probe";outcome=Terminal_completed} in
  List.iter (fun effect_disposition ->
    let failed : Runtime_codex_turn.host_stop =
      Terminal_tool_boundary {tool_name="masc_probe";outcome=Terminal_failed
        {failure_class=Tool_result.Runtime_failure;effect_disposition;
         detail=Keeper_terminal_effect_detail.Tool_failed
           {internal_tool_name="masc_probe";message="original peer failure"}}} in
    List.iter (fun (first,second) ->
      test_concurrent_tool_stops_keep_authoritative_outcome
        ~first:(Some first) ~second:(Some second) ~expected:(Some failed) ())
      [deferred,failed; failed,deferred; completed,failed; failed,completed])
    [Tool_result.Proven_pre_effect; Proven_post_effect; Effect_outcome_unknown];
  List.iter (fun (first,second,expected) ->
    test_concurrent_tool_stops_keep_authoritative_outcome
      ~first:(Some first) ~second:(Some second) ~expected:(Some expected) ())
    [deferred,completed,completed; completed,deferred,completed; deferred,deferred,deferred];
  test_concurrent_tool_stops_keep_authoritative_outcome ~first:None ~second:None ~expected:None ()
;;

let outer_protocol_drain_scenarios () =
  let open Runtime_codex_turn in
  let stops : Runtime_codex_turn.host_stop list =
    [ Terminal_tool_boundary {tool_name="masc_probe";outcome=Terminal_completed}
    ; Terminal_tool_boundary {tool_name="masc_probe";outcome=Durable_stimulus_deferred} ]
    @ List.map (fun effect_disposition ->
        Runtime_codex_turn.Terminal_tool_boundary
          {tool_name="masc_probe";outcome=Terminal_failed
            {failure_class=Tool_result.Runtime_failure;effect_disposition;
             detail=Keeper_terminal_effect_detail.Tool_failed
               {internal_tool_name="masc_probe";message="peer settled after protocol failure"}}})
        [Tool_result.Proven_pre_effect; Proven_post_effect; Effect_outcome_unknown] in
  let failures =
    [ {|{"id":"unsupported-request","method":"fixture/unsupported","params":{}}|},
      Runtime_codex_error.Unsupported_server_request "fixture/unsupported"
    ; {|{"id":99,"result":{}}|},
      Runtime_codex_error.Protocol_error
        {stage="turn";detail="received an unsolicited JSON-RPC response"} ] in
  List.concat_map (fun (failure, expected) ->
    List.map (fun stop -> failure, expected, stop) stops) failures
;;

let run_outer_protocol_error_survives_tool_drain ~failure ~expected ~stop () =
    let started, signal_started = Eio.Promise.create () in
    let closed, signal_closed = Eio.Promise.create () in
    let handlers = ref 0 and response_writes = ref 0 and retained = ref [] in
    let tool = dispatch_tool
      ~execution_mode:(fun _ -> Agent_core.Tool_contract.Concurrent)
      ~call_effect:Agent_core.Tool.(Always Effect_possible)
      (fun ~call_id:_ _ ->
        incr handlers;
        Eio.Promise.resolve signal_started ();
        Eio.Promise.await closed;
        {(tool_response "original-after-protocol-failure") with abort_turn=Some stop;
         success=not (Runtime_official_client_tool.host_stop_failed stop);
         on_response_sent=Some (fun () -> incr response_writes)}) in
    with_fixture ~await_dynamic_tools:false
      [init_result; account_chatgpt; thread_result; turn_result;
       dispatch_request 1 1; agent_message_delta; failure]
      (fun path ->
        let on_stream_event = function
          | Runtime_codex_turn.Text_delta _ -> Eio.Promise.await started
          | Runtime_codex_turn.Tool_delivery_closed _ -> Eio.Promise.resolve signal_closed ()
          | _ -> () in
        let result = run_fixture ~dynamic_tools:[tool] ~on_stream_event
          ~on_undelivered_tool_result:(fun receipt -> retained := receipt :: !retained; Ok ()) path in
        check int "original handler runs once before protocol failure" 1 !handlers;
        check int "closed vendor receives no late response" 0 !response_writes;
        (match !retained with
         | [receipt] ->
           check string "original identity retained once" "call-1"
             receipt.Runtime_codex_turn.call_id;
           check string "original bytes retained after protocol failure" "original-after-protocol-failure"
             Yojson.Safe.Util.(receipt.response |> member "result" |> member "contentItems"
               |> to_list |> List.hd |> member "text" |> to_string)
         | _ -> fail "protocol failure lost or duplicated the admitted result");
        match result with
        | Error actual -> check bool "earlier outer protocol error remains exact" true (actual = expected)
        | Ok _ -> fail "protocol failure cannot become a successful turn")
;;

let test_outer_protocol_error_survives_tool_drain () =
  List.iter (fun (failure, expected, stop) ->
    run_outer_protocol_error_survives_tool_drain ~failure ~expected ~stop ())
    (outer_protocol_drain_scenarios ())
;;

let test_dispatch_validation_is_process_free () =
  let config =
    { (Runtime_codex_config.default_config ()) with cli_path = "" }
  in
  Eio_main.run (fun env ->
    match
      Runtime_codex_app_server.validate_turn
        ~thread:(Runtime_codex_config.Persistent Runtime_codex_config.Start)
        ~cwd:Eio.Path.(Eio.Stdenv.fs env / "/tmp")
        config
        ~prompt:"fixture"
        ~images:[]
    with
    | Error (Runtime_codex_error.Invalid_config "cli_path must not be empty") -> ()
    | Error error -> fail (Runtime_codex_error.error_to_string error)
    | Ok () -> fail "invalid deterministic client config passed admission")
;;

let test_invalid_context_window_is_process_free () =
  Eio_main.run (fun env ->
    List.iter (fun tokens ->
      let config = { (Runtime_codex_config.default_config ()) with
        context_window = Some tokens } in
      match Runtime_codex_app_server.validate_turn
        ~thread:(Runtime_codex_config.Persistent Runtime_codex_config.Start)
        ~cwd:Eio.Path.(Eio.Stdenv.fs env / "/tmp") config
        ~prompt:"fixture" ~images:[] with
      | Error (Runtime_codex_error.Invalid_config "context_window must be positive") -> ()
      | Error error -> fail (Runtime_codex_error.error_to_string error)
      | Ok () -> fail "invalid context window reached dispatch") [0; -1])
;;

let test_chatgpt_subscription_turn () =
  with_fixture
    [ init_result; account_chatgpt; thread_result; turn_result; item_completed; turn_completed ]
    (fun path ->
      match run_fixture path with
      | Error error -> fail (Runtime_codex_error.error_to_string error)
      | Ok result ->
        check string "text" "MASC_SUBSCRIPTION_OK" result.text;
        check string "thread" "thread-1" result.thread_id;
        check string "turn" "turn-1" result.turn_id;
        check string "model" "gpt-fixture" result.model;
        check (option string) "plan" (Some "pro") (match result.subscription with Runtime_codex_config.Chatgpt { plan_type; _ } -> Some plan_type | _ -> None);
        check bool "new thread" false result.resumed)
;;

let test_prompt_transmission_boundary ?(worker_pool = false) () =
  let writes = ref 0 in
  let run_fixture =
    run_fixture ~worker_pool ~on_prompt_write_start:(fun () -> incr writes)
  in
  let owner = Domain.self () in
  let sent = ref 0 in
  let report () =
    check bool "transmission callback remains on the protocol owner" true
      (Domain.self () = owner);
    incr sent
  in
  let missing = Filename.temp_file "missing-codex-" ".sh" in
  Sys.remove missing;
  check bool "missing client fails" true
    (Result.is_error (run_fixture ~on_prompt_sent:report missing));
  check int "setup is not a prompt write" 0 !writes;
  check int "spawn failure emits no input" 0 !sent;
  let lines = [ init_result; account_chatgpt; thread_result; turn_result;
                item_completed; turn_completed ] in
  with_fixture ~close_before_turn:true lines (fun path ->
    (match run_fixture ~prompt:(String.make 1_100_000 'x') ~on_prompt_sent:report path with
     | Error (Runtime_codex_error.Turn_input_write_failed _ as error) ->
       check bool "write interruption retains transport recovery phase" true
         (Keeper_codex_runtime.For_testing.session_failure_of_client_error error
          = Keeper_official_client_session_store.(Recovery Transport_interrupted))
     | Error error -> fail (Runtime_codex_error.error_to_string error)
     | Ok _ -> fail "incomplete turn input completed");
    check int "an interrupted write started" 1 !writes;
    check int "incomplete write emits no input" 0 !sent);
  let captured = Filename.temp_file "codex-transmitted-input-" ".jsonl" in
  (* Exercise escaping and multibyte text across a pipe-sized request; the
     child capture must decode to these exact bytes. *)
  let transmitted_prompt = String.make 65_536 '"' ^ "한글 👩‍💻\n\\marker" in
  Fun.protect ~finally:(fun () -> Sys.remove captured) (fun () ->
    let page = {|{"id":4,"result":{"data":[{"id":"fixture","model":"gpt-fixture","displayName":"Fixture","isDefault":true,"defaultReasoningEffort":"medium","supportedReasoningEfforts":[{"reasoningEffort":"medium","description":"Medium"},{"reasoningEffort":"ultra","description":"Ultra"}]}],"nextCursor":null}}|} in
    let lines = [init_result; account_chatgpt; thread_result;
      {|{"id":5,"result":{"turn":{"id":"turn-1"}}}|}; item_completed; turn_completed] in
    with_fixture ~capture_path:captured ~model_pages:[page] ~model_pages_before_thread:true lines (fun path ->
      let result = run_fixture ~prompt:transmitted_prompt ~on_prompt_sent:report
        ~reasoning_effort:Llm_provider.Reasoning_effort.Ultra path in
      check bool "complete turn succeeds" true (Result.is_ok result);
      check int "one more write started" 2 !writes;
      check int "complete write emits once" 1 !sent;
      let open Yojson.Safe.Util in
      let request = In_channel.with_open_bin captured In_channel.input_all
        |> String.split_on_char '\n'
        |> List.filter (fun line -> line <> "")
        |> List.map Yojson.Safe.from_string
        |> List.find (fun json -> json |> member "method" = `String "turn/start") in
      let text = request |> member "params" |> member "input" |> to_list
        |> List.hd |> member "text" |> to_string in
      check string "client received exact turn input" transmitted_prompt text;
      check string "ultra reaches the Codex turn/start wire unchanged" "ultra"
        (request |> member "params" |> member "effort" |> to_string)));
  with_fixture [ init_result; account_chatgpt; thread_result; turn_result; turn_failed ]
    (fun path ->
      (match run_fixture ~on_prompt_sent:report path with
       | Error
           (Runtime_codex_error.Turn_failed
              { detail = "fixture provider rejection"; codex_error_info = None; _ }) -> ()
       | Error error -> fail (Runtime_codex_error.error_to_string error)
       | Ok _ -> fail "provider rejection became success");
      check int "provider rejection keeps transmitted evidence" 2 !sent);
  with_fixture lines (fun path ->
    match run_fixture ~on_prompt_sent:(fun () -> failwith "fixture observer failure") path with
    | Error (Runtime_codex_error.Protocol_error { stage = "prompt sent callback"; _ }) -> ()
    | Error error -> fail (Runtime_codex_error.error_to_string error)
    | Ok _ -> fail "observation failure silently continued")
;;

(* Leave the writer blocked even after the fixture's partial read.
   Linux can double the transport's requested 1 MiB SO_SNDBUF. *)
let stalled_turn_prompt_bytes = 4 * 1024 * 1024

let partial_read_bytes = 100_000

(* A turn/start larger than the socket buffer, written to an app-server that
   answered thread/start, drains only [partial_read_bytes] bytes, then
   neither reads nor exits: the client's admission-bounded write expires
   mid-payload. That is an input-write failure, never a pre-turn [Timeout],
   so the turn is not reported as "never sent" and a retained review does
   not rotate on it (#59302, #59514). The byte count in the partial capture
   is what separates this from a failure before any write (an invalid-UTF-8
   refusal names the same [Turn_input_write_failed] with 0 bytes sent):
   the fixture could only record [partial_read_bytes] bytes if the client
   really wrote that far before blocking. *)
let test_stalled_turn_write_is_not_a_pre_turn_timeout () =
  let reported = ref [] in
  let partial_capture_path = Filename.temp_file "masc-codex-partial-" ".bin" in
  Fun.protect ~finally:(fun () -> Sys.remove partial_capture_path) (fun () ->
    with_fixture ~stall_read_bytes:partial_read_bytes ~partial_capture_path
      [ init_result; account_chatgpt; thread_result; turn_result; item_completed; turn_completed ]
      (fun path ->
        let result =
          run_fixture ~prompt:(String.make stalled_turn_prompt_bytes 'x')
            ~admission_timeout_s:0.3
            ~on_context_submission:(fun method_ -> reported := method_ :: !reported)
            path
        in
        match result with
        | Error (Runtime_codex_error.Turn_input_write_failed _ as error) ->
          check bool "stalled write keeps the transport-uncertain phase" true
            (Keeper_codex_runtime.For_testing.session_failure_of_client_error error
             = Keeper_official_client_session_store.(Recovery Transport_interrupted))
        | Error (Runtime_codex_error.Timeout { seconds; _ } as error) ->
          fail (Printf.sprintf "stalled write surfaced as a %.3fs timeout: %s" seconds
                  (Runtime_codex_error.error_to_string error))
        | Error error -> fail (Runtime_codex_error.error_to_string error)
        | Ok _ -> fail "stalled turn input completed");
    (* [head -c] leaves exactly [partial_read_bytes] bytes iff the client
       wrote at least that far; a pre-write failure leaves an empty file. *)
    check int "turn/start was partially written before the stall" partial_read_bytes
      (Unix.stat partial_capture_path).Unix.st_size;
    check bool "stalled turn write is never reported as a submission" false
      (List.mem Runtime_codex_wire.Turn_start !reported))
;;

(* The turn/start submission catch re-raises [Eio.Time.Timeout] unchanged:
   the [.mli] contract of [with_idle_timeout] is that a timeout raised by
   [f] itself keeps its identity and stays caller-owned, so it must never
   be wrapped as [Turn_input_write_failed]. Raising it from the
   [on_context_submission] callback -- which runs inside that catch --
   pins the re-raise arm: deleting it turns this case's expected exception
   into a [Turn_input_write_failed] error result. *)
let test_turn_start_eio_timeout_keeps_its_identity () =
  with_fixture
    [ init_result; account_chatgpt; thread_result; turn_result; item_completed; turn_completed ]
    (fun path ->
      try
        let result =
          run_fixture
            ~on_context_submission:(fun method_ ->
              if method_ = Runtime_codex_wire.Turn_start
              then raise Eio.Time.Timeout)
            path
        in
        (match result with
         | Error error ->
           fail
             (Printf.sprintf
                "Eio.Time.Timeout from the submission callback must propagate, \
                 not surface as an error result: %s"
                (Runtime_codex_error.error_to_string error))
         | Ok _ -> fail "Eio.Time.Timeout from the submission callback was swallowed")
      with Eio.Time.Timeout -> ())
;;

let test_context_frame_callback () =
  let success=[init_result;account_chatgpt;thread_result;turn_result;item_completed;turn_completed] in
  let injected=[init_result;account_chatgpt;thread_result;
    {|{"id":4,"result":{}}|}; {|{"id":5,"result":{"turn":{"id":"turn-1"}}}|};item_completed;turn_completed] in
  let escaped = "한글 \"quoted\"\nnext line \\ end" in
  let history=[{Runtime_codex_turn.role=Runtime_codex_turn.User;text=escaped};{Runtime_codex_turn.role=Runtime_codex_turn.Assistant;text=escaped}] in
  let tool : Runtime_codex_turn.dynamic_tool =
    { name="fragment_fixture"; description=escaped
    ; input_schema=`Assoc ["type",`String "object";"description",`String escaped]
    ; loading=Runtime_official_client_tool.On_demand
    ; result_bound=Runtime_official_client_tool.Unbounded
    ; execution_mode = (fun _ -> Agent_core.Tool_contract.Serial)
    ; call_effect=Agent_core.Tool.(Always Effect_possible)
    ; call=(fun ~call_id:_ _ -> fail "fragment fixture does not request a tool call") } in
  List.iter (fun thread_mode ->
    let observed=ref [] in
    let start=match thread_mode with Runtime_codex_config.Start -> true | Runtime_codex_config.Resume _ -> false in
    with_fixture ~inject_items:start (if start then injected else success) (fun path ->
      let result=run_fixture ~thread:(Runtime_codex_config.Persistent thread_mode) ~history ~prompt:escaped ~developer_instructions:escaped
          ~dynamic_tools:[tool]
          ~on_context_submission:(fun method_ -> observed:=method_ :: !observed) path in
      check bool "context-bearing transport completes" true (Result.is_ok result);
      let expected=if start then [Runtime_codex_wire.Thread_start;Runtime_codex_wire.Thread_inject_items;Runtime_codex_wire.Turn_start]
        else [Runtime_codex_wire.Thread_resume;Runtime_codex_wire.Turn_start] in
      check bool "only context operations are reported, never account/auth traffic" true
        (List.rev !observed=expected)))
    [Runtime_codex_config.Start;Runtime_codex_config.Resume {thread_id="thread-1"}];
  List.iter (fun after_injection ->
    let observed=ref [] in
    with_fixture ~close_before_turn:(not after_injection) ~close_after_injection:after_injection
      ~inject_items:after_injection (if after_injection then injected else success) (fun path ->
      let result=run_fixture ~history:(if after_injection then history else [])
          ~prompt:(String.make 1_100_000 'x')
          ~on_context_submission:(fun method_ -> observed:=method_ :: !observed) path in
      (match result with Error (Runtime_codex_error.Turn_input_write_failed _) -> ()
       | Error error -> fail (Runtime_codex_error.error_to_string error) | Ok _ -> fail "partial turn input completed");
      check bool "partial turn write is never reported" false
        (List.mem Runtime_codex_wire.Turn_start !observed);
      check bool "completed injection survives subsequent turn write failure" after_injection
        (List.mem Runtime_codex_wire.Thread_inject_items !observed)))
    [false;true];
  with_fixture success (fun path ->
    let result=run_fixture ~admission_timeout_s:1. ~on_context_submission_delay_s:1.5 path in
    check bool "slow callback after complete write cannot expire the write deadline" true
      (Result.is_ok result));
  with_fixture success (fun path ->
    try
      ignore (run_fixture ~on_context_submission:(fun method_ ->
        if method_=Runtime_codex_wire.Turn_start then raise Sys.Break) path);
      fail "reserved callback control after write must not become a retryable spawn failure"
    with Sys.Break -> ());
  let cancelled_after_write=ref false in
  with_fixture success (fun path ->
    (try
       ignore (run_fixture ~on_context_submission:(fun method_ ->
         if method_=Runtime_codex_wire.Turn_start then (
           cancelled_after_write:=true;
           raise (Eio.Cancel.Cancelled (Failure "cancel after completed IPC write")))) path);
       fail "callback cancellation must propagate"
     with Eio.Cancel.Cancelled _ -> ());
    check bool "cancellation occurs after the completed turn submission fence" true !cancelled_after_write)
;;

let test_fully_held_carrier_contributes_no_bytes () =
  let module Assembly = Masc.Keeper_context_assembly in
  let module Host = Masc.Keeper_official_client_host in
  let repeated="한글 \"same\"\n\\tail" in
  let module Layers = Masc.Keeper_context_layers in
  let dynamic_partition =
    Layers.assemble ~content_of:(function
      | Layers.Active_goals | Layers.Current_task -> Some repeated
      | _ -> None)
    |> Layers.prepend_unattributed World_frame "frame\n"
  in
  let dynamic_partition = Layers.append_unattributed dynamic_partition
      Host_workspace_recall "\nHOST_SUFFIX" in
  let dynamic_text = Layers.text dynamic_partition in
  let blocks=[Prompt_block_id.Dynamic_context,dynamic_text;
    Prompt_block_id.Memory_os_recall,repeated;Prompt_block_id.Temporal_summary,repeated] in
  let assembly=Assembly.assemble ~dynamic_context_partition:(Some dynamic_partition) ~existing_extra_system_context:None ~blocks in
  let message : Agent_core.Types.message =
    { origin = Llm_provider.Types.System_context; role=System;content=[Text (Option.get assembly.Assembly.extra_system_context)];name=None;
     tool_call_id=None;metadata=[]} in
  let held=Host.start_held_context ~turn_observation:None ~composed_context:assembly [message] in
  let allheld=Host.resume_prompt ~turn_observation:None ~goal:"GOAL" ~held ~composed_context:assembly [message] in
  check string "held carrier contributes no bytes" "GOAL" allheld.prompt
;;

(* The read after a quota refusal is asked for by a turn that ends at once.
   It must outlive that turn: a fiber on the turn's switch would be
   cancelled when the turn returns, before the app-server answered. A
   second ask while the first is still reading starts nothing. *)
let test_background_read_outlives_the_turn () =
  with_fixture [init_result; account_chatgpt;
    {|{"id":3,"result":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":100,"windowDurationMins":300,"resetsAt":1790300000}},"rateLimitsByLimitId":null}}|}]
    (fun path ->
      let scope = Runtime_quota_window.scope_of_credential ~provider_id:"background-read-test" None in
      let saved = Eio_context.snapshot_state () in
      Fun.protect ~finally:(fun () -> Eio_context.restore_state saved) (fun () ->
        Eio_main.run (fun env ->
          let clock = Eio.Stdenv.clock env in
          let cwd = Eio.Path.(Eio.Stdenv.fs env / "/tmp") in
          let codex =
            ({ cli_path = path; account_home = Masc_test_deps.codex_account (); model = None; speed = None; timeout_s = 2.0 } : Runtime_execution.codex_app_server)
          in
          let recorded =
            Eio.Switch.run (fun root_sw ->
              Eio_context.set_switch root_sw;
              let first, second =
                Eio.Switch.run (fun turn_sw ->
                  Eio_context.with_turn_switch turn_sw (fun () ->
                    let first =
                      Runtime_provider_usage_read.read_codex_after_spent_usage_refusal ~clock ~cwd ~scope
                        ~account:(Masc_test_deps.authorized_account codex.account_home) codex
                    in
                    let second =
                      Runtime_provider_usage_read.read_codex_after_spent_usage_refusal ~clock ~cwd ~scope
                        ~account:(Masc_test_deps.authorized_account codex.account_home) codex
                    in
                    first, second))
              in
              check bool "the first ask starts a read" true
                (first = Runtime_provider_usage_read.Started);
              check bool "a second ask while it runs starts nothing" true
                (second = Runtime_provider_usage_read.Already_reading);
              let rec wait tries =
                match Runtime_provider_usage_window.state ~scope with
                | Runtime_provider_usage_window.Reported _ -> true
                | Runtime_provider_usage_window.Not_reported_since_start when tries > 0 ->
                  Eio.Time.sleep clock 0.05;
                  wait (tries - 1)
                | Runtime_provider_usage_window.Not_reported_since_start
                | Runtime_provider_usage_window.Reported_no_windows _ -> false
              in
              wait 100)
          in
          check bool "the window is recorded after the turn ended" true recorded)))
;;

let test_malformed_json_fails_closed () =
  with_fixture
    [ "not-json"; account_chatgpt; thread_result; turn_result; item_completed; turn_completed ]
    (fun path ->
      match run_fixture path with
      | Error (Runtime_codex_error.Protocol_error _) -> ()
      | Error error -> fail (Runtime_codex_error.error_to_string error)
      | Ok _ -> fail "malformed JSON incorrectly admitted")
;;

let test_duplicate_object_keys_fail_closed () =
  let assert_protocol_error label lines =
    with_fixture lines (fun path ->
      match run_fixture path with
      | Error (Runtime_codex_error.Protocol_error _) -> ()
      | Error error -> fail (label ^ ": " ^ Runtime_codex_error.error_to_string error)
      | Ok _ -> fail (label ^ ": duplicate key incorrectly admitted"))
  in
  assert_protocol_error
    "top-level"
    [ {|{"id":1,"id":1,"result":{"userAgent":"fixture/0.147.0","codexHome":"/tmp/codex","platformFamily":"unix","platformOs":"linux"}}|}
    ; account_chatgpt
    ; thread_result
    ; turn_result
    ; item_completed
    ; turn_completed
    ];
  assert_protocol_error
    "nested"
    [ init_result
    ; {|{"id":2,"result":{"account":{"type":"chatgpt","type":"apiKey","email":"fixture@example.test","planType":"pro"},"requiresOpenaiAuth":true}}|}
    ; thread_result
    ; turn_result
    ; item_completed
    ; turn_completed
    ]
;;

let test_notification_without_params_fails_closed () =
  let missing_params = {|{"method":"item/completed"}|} in
  with_fixture
    [ init_result; account_chatgpt; thread_result; turn_result; missing_params ]
    (fun path ->
      match run_fixture path with
      | Error (Runtime_codex_error.Protocol_error _) -> ()
      | Error error -> fail (Runtime_codex_error.error_to_string error)
      | Ok _ -> fail "notification without params incorrectly admitted")
;;

let test_server_request_fails_closed () =
  let request =
    {|{"id":"approval-1","method":"item/commandExecution/requestApproval","params":{}}|}
  in
  with_fixture
    [ init_result; account_chatgpt; thread_result; turn_result; request ]
    (fun path ->
      match run_fixture path with
      | Error (Runtime_codex_error.Unsupported_server_request method_) ->
        check string
          "method"
          "item/commandExecution/requestApproval"
          method_
      | Error error -> fail (Runtime_codex_error.error_to_string error)
      | Ok _ -> fail "unsupported server request incorrectly admitted")
;;

let elicitation_request ~mode ?turn_id () =
  let payload =
    match mode with
    | "url" -> [ "url", `String "https://example.com/input"; "elicitationId", `String "elicit-1" ]
    | _ -> [ "requestedSchema", `Assoc ["type", `String "object"; "properties", `Assoc []] ]
  in
  `Assoc [ "id", `String "elicitation-1"; "method", `String "mcpServer/elicitation/request";
    "params", `Assoc ([ "threadId", `String "thread-1";
      "serverName", `String "fixture-mcp"; "mode", `String mode;
      "message", `String "This server requires input." ]
      @ Option.to_list (Option.map (fun value -> "turnId", value) turn_id) @ payload) ]
;;

let test_elicitation_cancel_then_dynamic_tool () =
  List.iter (fun (mode, turn_id) ->
    let response_path = Filename.temp_file "codex-elicitation-response-" ".jsonl" in
    let path = Filename.temp_file "codex-elicitation-peer-" ".sh" in
    Fun.protect ~finally:(fun () -> Sys.remove response_path; Sys.remove path) (fun () ->
      Out_channel.with_open_bin path (fun output ->
        let send line = output_string output ("printf '%s\\n' " ^ shell_quote line ^ "\n") in
        let receive () = output_string output "IFS= read -r request || exit 61\n" in
        let capture () =
          receive ();
          output_string output ("printf '%s\\n' \"$request\" >> " ^ shell_quote response_path ^ "\n") in
        output_string output "#!/bin/sh\ncase \"$1\" in --masc-warmup) exit 0 ;; esac\n";
        receive (); send init_result;
        receive (); receive (); send account_chatgpt;
        receive (); send thread_result;
        receive (); send turn_result;
        send (Yojson.Safe.to_string (elicitation_request ~mode ?turn_id ()));
        capture ();
        (* No MASC call is released until the host answers the elicitation. *)
        send tool_call_request; capture ();
        send item_completed; send turn_completed;
        output_string output "while IFS= read -r ignored; do :; done\n");
      Unix.chmod path 0o700;
      warm_fresh_executable path;
      let calls = ref 0 and observed = ref [] in
      let tool : Runtime_codex_turn.dynamic_tool =
        { name = "masc_probe"; description = "MASC tool after unavailable host input";
          input_schema = `Assoc ["type", `String "object"];
          loading = Runtime_official_client_tool.On_demand;
          result_bound = Runtime_official_client_tool.Unbounded;
          execution_mode = (fun _ -> Agent_core.Tool_contract.Serial);
          call_effect = Agent_core.Tool.(Always Effect_possible);
          call = (fun ~call_id:_ _ -> incr calls;
            { success = true; content = "MASC_TOOL_RESULT"; content_blocks = None; abort_turn = None; on_response_sent = None }) } in
      (match run_fixture ~dynamic_tools:[tool]
        ~on_stream_event:(fun event -> observed := event :: !observed) path with
       | Error error -> fail (Runtime_codex_error.error_to_string error)
       | Ok result -> check int "subsequent MASC tool completed" 1 result.dynamic_tool_calls);
      check int "host executed the dynamic tool once" 1 !calls;
      let responses = In_channel.with_open_bin response_path (fun input ->
        In_channel.input_lines input |> List.map Yojson.Safe.from_string) in
      (match responses with
       | cancelled :: tool_result :: [] ->
         check string "protocol cancellation, never acceptance or user denial"
           {|{"id":"elicitation-1","result":{"action":"cancel","content":null}}|}
           (Yojson.Safe.to_string cancelled);
         check bool "dynamic tool response still succeeds" true
           (Yojson.Safe.Util.(tool_result |> member "result" |> member "success" |> to_bool))
       | _ -> fail "expected elicitation and dynamic-tool responses");
      check bool "truthful host input unavailable event" true
        (List.exists (function
          | Runtime_codex_turn.Elicitation_cancelled
              { server_name = "fixture-mcp"; reason = Host_input_unavailable; _ } -> true
          | _ -> false) !observed)))
    [ "form", Some (`String "turn-1"); "form", Some `Null; "form", None;
      "openai/form", Some `Null; "openaiForm", Some `Null; "url", Some `Null ]
;;

let test_invalid_elicitation_keeps_protocol_error () =
  let original = elicitation_request ~mode:"form" ~turn_id:(`String "turn-1") () in
  let change key value = match original with
    | `Assoc outer ->
      let fields = Yojson.Safe.Util.(original |> member "params" |> to_assoc) in
      `Assoc (("params", `Assoc ((key, value) :: List.remove_assoc key fields))
              :: List.remove_assoc "params" outer)
    | _ -> fail "elicitation fixture must be an object" in
  List.iter (fun request ->
    with_fixture [init_result; account_chatgpt; thread_result; turn_result;
                  Yojson.Safe.to_string request; item_completed; turn_completed]
      (fun path -> match run_fixture path with
       | Error (Runtime_codex_error.Protocol_error {stage; _}) ->
         check string "validation stage" "mcpServer/elicitation/request" stage
       | Error error -> fail (Runtime_codex_error.error_to_string error)
       | Ok _ -> fail "invalid elicitation passed identity/shape validation"))
    [ change "threadId" (`String "other-thread"); change "turnId" (`String "other-turn");
      change "turnId" (`Int 1); change "mode" (`String "unknown");
      change "requestedSchema" `Null;
      change "requestedSchema" (`Assoc ["type", `String "array"; "properties", `Assoc []]) ]
;;

(* A live keeper failed every turn on a context overflow the server reported,
   and the receipt carried only the sentence: nothing downstream could tell that
   failure class from any other Turn_failed (#28071). The server's own error
   object is the only place a typed field could come from, and this function was
   dropping everything but [message]. The expectation names the annotation
   literally rather than re-rendering the function, so it fails if the field
   stops being carried. *)
let test_failed_turn_keeps_typed_error_fields () =
  let failed =
    {|{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-1","items":[],"status":"failed","error":{"message":"ran out of room in the model's context window","code":"context_length_exceeded"}}}}|}
  in
  with_fixture
    [ init_result; account_chatgpt; thread_result; turn_result; failed ]
    (fun path ->
      match run_fixture path with
      | Error (Runtime_codex_error.Turn_failed { detail; codex_error_info = None; _ }) ->
        check
          bool
          "provider sentence survives"
          true
          (Astring.String.is_infix ~affix:"ran out of room" detail);
        check
          bool
          "typed code survives"
          true
          (Astring.String.is_infix ~affix:"code=context_length_exceeded" detail)
      | Error error -> fail (Runtime_codex_error.error_to_string error)
      | Ok _ -> fail "failed turn incorrectly reported as completed")
;;

let test_failed_turn_uses_official_context_error_enum () =
  let failed =
    {|{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-1","items":[],"status":"failed","error":{"message":"ran out of room in the model's context window","codexErrorInfo":"contextWindowExceeded"}}}}|}
  in
  with_fixture
    [ init_result; account_chatgpt; thread_result; turn_result; failed ]
    (fun path ->
      match run_fixture path with
      | Error
          (Runtime_codex_error.Context_window_exceeded
             { message; tool_effect_attempted = false }) ->
        check
          string
          "provider message"
          "ran out of room in the model's context window"
          message
      | Error error -> fail (Runtime_codex_error.error_to_string error)
      | Ok _ -> fail "typed context overflow incorrectly reported as completed")
;;

let test_wrapped_context_error_reaches_overflow () =
  let message = Yojson.Safe.to_string wrapped_context_error_body in
  List.iter (fun notification ->
    List.iter (fun info ->
      let terminal = failed_turn_terminal ~notification ~message ~info in
      with_fixture [ init_result; account_chatgpt; thread_result; turn_result; terminal ]
        (fun path -> match run_fixture path with
         | Error (Runtime_codex_error.Context_window_exceeded
                    { message = observed; tool_effect_attempted = false }) ->
           check string "original provider envelope survives" message observed
         | Error error -> fail (Runtime_codex_error.error_to_string error)
         | Ok _ -> fail "wrapped context refusal succeeded"))
      [ None; Some `Null; Some (`String "other") ])
    [ false; true ]
;;

let test_wrapped_context_error_requires_provider_envelope () =
  let encoded = Yojson.Safe.to_string wrapped_context_error_body in
  let replace key value = match wrapped_context_error_body with
    | `Assoc fields -> Yojson.Safe.to_string (`Assoc ((key, value) :: List.remove_assoc key fields))
    | _ -> assert false
  in
  let cases =
    [ "human prose", "context_length_exceeded: input exceeds context window", Some (`String "other")
    ; "malformed JSON", "{\"type\":\"error\"", Some (`String "other")
    ; "different status", replace "status" (`Int 429), Some (`String "other")
    ; "different event", replace "type" (`String "response.failed"), Some (`String "other")
    ; "unrelated request error", replace "error"
        (`Assoc [ "type", `String "invalid_request_error"; "param", `String "input"
                ; "code", `String "invalid_prompt" ]), Some (`String "other")
    ; "duplicate keys", "{\"type\":\"error\",\"status\":400,\"status\":429,\"error\":{\"type\":\"invalid_request_error\",\"param\":\"input\",\"code\":\"context_length_exceeded\"}}", Some (`String "other")
    ; "explicit quota classification", encoded, Some (`String "usageLimitExceeded")
    ; "unknown classification", encoded, Some (`String "futureError")
    ]
  in
  List.iter (fun notification ->
    List.iter (fun (label, message, info) ->
      let terminal = failed_turn_terminal ~notification ~message ~info in
      with_fixture [ init_result; account_chatgpt; thread_result; turn_result; terminal ]
        (fun path -> match run_fixture path with
         | Error (Runtime_codex_error.Turn_failed _) -> ()
         | Error error -> failf "%s: %s" label (Runtime_codex_error.error_to_string error)
         | Ok _ -> failf "%s: refusal succeeded" label)) cases)
    [ false; true ]
;;

(* A weekly usage limit arrives as a terminal [error] notification whose
   [codexErrorInfo] is the schema's [usageLimitExceeded]. The client read only
   [contextWindowExceeded] from that field, so this failure reached the keeper
   as an unclassified turn failure. *)
let test_error_notification_reads_usage_limit () =
  let terminal =
    {|{"method":"error","params":{"threadId":"thread-1","turnId":"turn-1","willRetry":false,"error":{"message":"You've hit your usage limit. Try again later.","codexErrorInfo":"usageLimitExceeded","additionalDetails":null}}}|}
  in
  with_fixture
    [ init_result; account_chatgpt; thread_result; turn_result; terminal ]
    (fun path ->
      match run_fixture path with
      | Error
          (Runtime_codex_error.Turn_failed
             { codex_error_info =
                 Some Runtime_codex_error.Codex_error_info.Usage_limit_exceeded
             ; _
             }) -> ()
      | Error error -> fail (Runtime_codex_error.error_to_string error)
      | Ok _ -> fail "usage limit notification did not fail the turn")
;;

(* A frame is not one response: when the usage limit refuses the next
   request, the app-server repeats the newest frame before the error
   (update_rate_limits, rust-v0.156.1). Each frame of this turn reports the
   thread's running count, so the repeat states the same count, and a frame
   for another turn reports nothing. *)
let test_usage_frames_report_the_thread_count_before_a_usage_limit_ends_the_turn () =
  let reported = ref [] in
  let on_stream_event = function
    | Runtime_codex_turn.Usage_reported
        { thread_id; turn_id; model; frame = Runtime_codex_turn.Counted { thread_total; _ } } ->
      reported := (thread_id ^ "/" ^ turn_id, model, thread_total.input_tokens) :: !reported
    | Runtime_codex_turn.Usage_reported
        { frame = Runtime_codex_turn.Context_window_filled _; _ } ->
      fail "a counted frame was read as a fill"
    | Turn_started _ | Text_delta _ | Thinking_delta _ | Text_completed _ | Thinking_completed _ | Media_output _ | Dynamic_tool_started _ | Dynamic_tool_finished _ | Tool_delivery_closed _
    | Native_tool_started _ | Native_tool_finished _ | Native_tool_progress _ | Elicitation_cancelled _
    | Usage_windows_reported _ | Compaction_observed
    | Turn_finished _ -> ()
  in
  with_fixture
    [ init_result; account_chatgpt; thread_result; turn_result
    ; token_usage_updated; other_turn_token_usage_updated; second_token_usage_updated
    ; second_token_usage_updated; usage_limit_terminal
    ]
    (fun path ->
      (match run_fixture ~on_stream_event path with
       | Error
           (Runtime_codex_error.Turn_failed
              { codex_error_info =
                  Some Runtime_codex_error.Codex_error_info.Usage_limit_exceeded
              ; _
              }) -> ()
       | Error error -> fail (Runtime_codex_error.error_to_string error)
       | Ok _ -> fail "usage limit notification did not fail the turn");
      check (list (triple string string int)) "the thread count each frame of this turn stated"
        [ "thread-1/turn-1", "gpt-fixture", 9000
        ; "thread-1/turn-1", "gpt-fixture", 11000
        ; "thread-1/turn-1", "gpt-fixture", 11000
        ]
        (List.rev !reported))
;;

(* The object variants carry the upstream HTTP status, and a value the schema
   does not name is kept whole rather than read as some known class. *)
let test_failed_turn_reads_object_and_unknown_error_info () =
  let failed info =
    Printf.sprintf
      {|{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-1","items":[],"status":"failed","error":{"message":"fixture failure","codexErrorInfo":%s}}}}|}
      info
  in
  let run info =
    with_fixture
      [ init_result; account_chatgpt; thread_result; turn_result; failed info ]
      (fun path -> run_fixture path)
  in
  (match run {|{"responseStreamDisconnected":{"httpStatusCode":502}}|} with
   | Error
       (Runtime_codex_error.Turn_failed
          { codex_error_info =
              Some
                (Runtime_codex_error.Codex_error_info.Response_stream_disconnected
                   { http_status_code = Some 502 })
          ; _
          }) -> ()
   | Error error -> fail (Runtime_codex_error.error_to_string error)
   | Ok _ -> fail "stream disconnect reported as completed");
  match run {|"newVendorCode"|} with
  | Error
      (Runtime_codex_error.Turn_failed
         { codex_error_info =
             Some
               (Runtime_codex_error.Codex_error_info.Unrecognized
                  (`String "newVendorCode"))
         ; _
         }) -> ()
  | Error error -> fail (Runtime_codex_error.error_to_string error)
  | Ok _ -> fail "unknown error info reported as completed"
;;

let test_http_failure_requires_a_matching_terminal () =
  let notice ~turn_id ~retry ~status =
    Printf.sprintf
      {|{"method":"error","params":{"threadId":"thread-1","turnId":"%s","willRetry":%b,"error":{"message":"fixture notice","codexErrorInfo":{"responseTooManyFailedAttempts":{"httpStatusCode":%d}}}}}|}
      turn_id retry status
  in
  let check_reports expected terminal_frames =
    let reports = ref [] in
    let frames = [init_result; account_chatgpt; thread_result; turn_result] @ terminal_frames in
    with_fixture frames (fun path ->
      let result =
        run_fixture ~on_terminal_http_failure:(fun ~status ~received_at:_ ->
          reports := status :: !reports) path
      in
      check bool "the terminal still fails the turn" true (Result.is_error result);
      check (list int) "only the matching terminal HTTP status is reported" expected
        (List.rev !reports))
  in
  check_reports [502]
    [notice ~turn_id:"turn-1" ~retry:true ~status:503;
     failed_http_terminal ~turn_id:"turn-1" ~status:502];
  check_reports [429] [notice ~turn_id:"turn-1" ~retry:false ~status:429];
  check_reports [] [notice ~turn_id:"other-turn" ~retry:false ~status:429];
  check_reports [] [failed_http_terminal ~turn_id:"other-turn" ~status:502];
  check_reports [] [failed_http_terminal ~turn_id:"turn-1" ~status:200];
  check_reports [] [usage_limit_terminal]
;;

(* The named-field form could not distinguish "the server sent no scalar" from
   "the scalar is called something else": both printed the sentence with no
   annotation. That is what a live Keeper produced on 2026-08-11 after the narrow
   form deployed. This fixture carries no [code] and no [type], so it renders
   the sentence unannotated under the named form and fails there. The
   expectations are literals rather than a re-render of the function, and one
   of them asserts [message] is *not* repeated as an annotation. *)
let test_failed_turn_keeps_unnamed_error_scalars () =
  let failed =
    {|{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-1","items":[],"status":"failed","error":{"message":"ran out of room in the model's context window","kind":"context_length","http_status":400,"retryable":false,"details":{"nested":"skipped"}}}}}|}
  in
  with_fixture
    [ init_result; account_chatgpt; thread_result; turn_result; failed ]
    (fun path ->
      match run_fixture path with
      | Error (Runtime_codex_error.Turn_failed { detail; codex_error_info = None; _ }) ->
        check
          bool
          "provider sentence survives"
          true
          (Astring.String.is_infix ~affix:"ran out of room" detail);
        check
          bool
          "string scalar outside the named list survives"
          true
          (Astring.String.is_infix ~affix:"kind=context_length" detail);
        check
          bool
          "int scalar survives"
          true
          (Astring.String.is_infix ~affix:"http_status=400" detail);
        check
          bool
          "bool scalar survives"
          true
          (Astring.String.is_infix ~affix:"retryable=false" detail);
        check
          bool
          "nested object is skipped"
          false
          (Astring.String.is_infix ~affix:"details=" detail);
        check
          bool
          "message is not repeated as an annotation"
          false
          (Astring.String.is_infix ~affix:"message=" detail)
      | Error error -> fail (Runtime_codex_error.error_to_string error)
      | Ok _ -> fail "failed turn incorrectly reported as completed")
;;

let test_failed_turn_is_not_completion () =
  let failed =
    {|{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-1","items":[],"status":"failed","error":{"message":"fixture failure"}}}}|}
  in
  with_fixture
    [ init_result; account_chatgpt; thread_result; turn_result; failed ]
    (fun path ->
      match run_fixture path with
      | Error
        (Runtime_codex_error.Turn_failed
           { detail = "fixture failure"; codex_error_info = None; _ }) -> ()
      | Error error -> fail (Runtime_codex_error.error_to_string error)
      | Ok _ -> fail "failed turn incorrectly reported as completed")
;;

let test_retry_notifications_are_observational () =
  (* Live incident 2026-08-10 (masc#27953): one upstream degradation window
     drove three keepers into Recovery_required twice in two hours because the
     turn died at the fourth willRetry:true. The app-server retrying upstream
     is progress, not failure. *)
  let retry = {|{"method":"error","params":{"willRetry":true}}|} in
  with_fixture
    ([ init_result; account_chatgpt; thread_result; turn_result ]
     @ List.init 10 (fun _ -> retry)
     @ [ item_completed; turn_completed ])
    (fun path ->
       match run_fixture path with
       | Ok turn ->
         check string "completed after retries" "MASC_SUBSCRIPTION_OK" turn.text
       | Error error -> fail (Runtime_codex_error.error_to_string error));
  let terminal =
    {|{"method":"error","params":{"willRetry":false,"error":{"message":"provider gave up"}}}|}
  in
  with_fixture
    [ init_result; account_chatgpt; thread_result; turn_result; terminal ]
    (fun path ->
       match run_fixture path with
       | Error
         (Runtime_codex_error.Turn_failed
            { detail = "provider gave up"; codex_error_info = None; _ }) -> ()
       | Error error -> fail (Runtime_codex_error.error_to_string error)
       | Ok _ -> fail "terminal error notification did not fail the turn")
;;

(* The interruptible clock.sleep tool: the model chose to wait, so the wire
   is silent for the declared duration and nothing is a tool effect. *)
let sleep_item_started =
  {|{"method":"item/started","params":{"threadId":"thread-1","turnId":"turn-1","startedAtMs":1,"item":{"type":"sleep","id":"sleep-1","durationMs":1000}}}|}
;;

let sleep_item_completed =
  {|{"method":"item/completed","params":{"threadId":"thread-1","turnId":"turn-1","completedAtMs":2,"item":{"type":"sleep","id":"sleep-1","durationMs":1000}}}|}
;;

let tool_item_lines ~started ~completed =
  [ init_result
  ; account_chatgpt
  ; thread_result
  ; turn_result
  ; started
  ; completed
  ; item_completed
  ; turn_completed
  ]
;;

let test_mcp_item_is_observed_as_a_tool_item () =
  let stream_events = ref [] in
  with_fixture
    (tool_item_lines ~started:native_mcp_call_started ~completed:native_mcp_call_completed)
    (fun path ->
       match
         run_fixture
           ~on_stream_event:(fun event -> stream_events := event :: !stream_events)
           path
       with
       | Error error -> fail (Runtime_codex_error.error_to_string error)
       | Ok turn ->
         check string "turn completes after the MCP call" "MASC_SUBSCRIPTION_OK" turn.text;
         let open Runtime_codex_turn in
         (match List.rev !stream_events with
          | [ Turn_started { turn_id = "turn-1"; model = "gpt-fixture" }
            ; Native_tool_started
                { identity = Some (Runtime_native_tools.Call_id "native-mcp-1")
                ; tool_name = Some "fixture/probe"
                ; origin = Runtime_native_tools.Mcp_wrapper
                }
            ; Native_tool_finished
                { observation = { identity = Some (Runtime_native_tools.Call_id "native-mcp-1")
                ; tool_name = Some "fixture/probe"
                ; origin = Runtime_native_tools.Mcp_wrapper
                }; completion = _ }
            ; Text_delta { item_id = Some "message-1"; delta = "MASC_SUBSCRIPTION_OK" }
            ; Text_completed { item_id = Some "message-1"; source = Item_content }
            ; Turn_finished { text = "MASC_SUBSCRIPTION_OK" }
            ] -> ()
          | _ -> fail "the MCP call was not observed as a tool item"))
;;

let test_sleep_item_is_not_a_tool () =
  let stream_events = ref [] in
  with_fixture
    (tool_item_lines ~started:sleep_item_started ~completed:sleep_item_completed)
    (fun path ->
       match
         run_fixture
           ~on_stream_event:(fun event -> stream_events := event :: !stream_events)
           path
       with
       | Error error -> fail (Runtime_codex_error.error_to_string error)
       | Ok turn ->
         check string "turn completes after the sleep" "MASC_SUBSCRIPTION_OK" turn.text;
         let open Runtime_codex_turn in
         (match List.rev !stream_events with
          | [ Turn_started { turn_id = "turn-1"; model = "gpt-fixture" }
            ; Text_delta { item_id = Some "message-1"; delta = "MASC_SUBSCRIPTION_OK" }
            ; Text_completed { item_id = Some "message-1"; source = Item_content }
            ; Turn_finished { text = "MASC_SUBSCRIPTION_OK" }
            ] -> ()
          | _ -> fail "a sleep was projected as a tool"))
;;

(* [f] on a pool of one worker. [hold ()] keeps that worker busy until
   [release ()], or until [f] is over. The release comes before the switch
   joins the held job, a failed assertion included. The time limit is longer
   than the admission bounds and the cleanup of the client together, so it ends
   only a wait with no bound. *)
let with_one_worker f =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let previous_pool = Domain_pool_ref.get () in
  Eio.Switch.on_release sw (fun () ->
    match previous_pool with
    | None -> Domain_pool_ref.clear_for_tests ()
    | Some pool -> Domain_pool_ref.set pool);
  let pool = Domain_pool.create ~sw ~domain_count:1 env#domain_mgr in
  Domain_pool_ref.set pool;
  let released, release_worker = Eio.Promise.create () in
  let release () = ignore (Eio.Promise.try_resolve release_worker () : bool) in
  let hold () =
    let started, announce_started = Eio.Promise.create () in
    let _ : unit Eio.Promise.or_exn =
      Domain_pool.submit_cpu_async ~name:__FUNCTION__ ~sw pool (fun () ->
        Eio.Promise.resolve announce_started ();
        Eio.Promise.await released)
    in
    Eio.Promise.await started
  in
  Fun.protect ~finally:release (fun () ->
    Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10.0 (fun () -> f ~env ~hold ~release))
;;

let check_ended_at_the_admission_bound ~name ~admission_timeout_s ~sent outcome =
  (match outcome with
   | Error (Runtime_codex_error.Timeout { seconds; turn_accepted = (Some false | None); _ }) ->
     check (float 0.001) (name ^ ": admission bound") admission_timeout_s seconds
   | Error error -> fail (Runtime_codex_error.error_to_string error)
   | Ok _ -> fail (name ^ ": occupied worker admitted a turn"));
  check int (name ^ ": no prompt transmission callback") 0 sent
;;

let test_a_wait_for_a_worker_is_bounded () =
  let captured = Filename.temp_file "codex-worker-wait-" ".jsonl" in
  Fun.protect ~finally:(fun () -> Sys.remove captured) (fun () ->
    with_fixture ~capture_path:captured
      [ init_result; account_chatgpt; thread_result; turn_result; turn_completed ]
      (fun path ->
        with_one_worker @@ fun ~env ~hold ~release:_ ->
        hold ();
        List.iter
          (fun (name, thread, native) ->
            let admission_timeout_s = 0.3 in
            let sent = ref 0 in
            let config =
              { (Runtime_codex_config.default_config ()) with
                cli_path = path; admission_timeout_s; native }
            in
            let outcome =
              Runtime_codex_app_server.run_turn
                ~thread
                ~mgr:(Eio.Stdenv.process_mgr env) ~clock:(Eio.Stdenv.clock env)
                ~cwd:Eio.Path.(Eio.Stdenv.fs env / "/tmp")
                ~on_prompt_sent:(fun () -> incr sent)
                ~account:(fixture_account ())
                config ~prompt:"fixture" ~images:[]
            in
            check_ended_at_the_admission_bound ~name ~admission_timeout_s ~sent:!sent outcome;
            check string (name ^ ": no request reached the child") ""
              (In_channel.with_open_bin captured In_channel.input_all))
          (* The first wait of a turn with native tools is the look for a
             person's account folder. A turn without them skips that and
             waits for the client's program. *)
          [ "native tools"
          , Runtime_codex_config.Persistent Runtime_codex_config.Start
          , Runtime_native_tools.Native_read
          ; "no native tools", Runtime_codex_config.Ephemeral, Runtime_native_tools.Native_none
          ]))
;;

(* The worker is free for the launch and busy when the turn's own request is
   written, so only the wait of that write is left to end. *)
let test_a_request_waits_for_a_worker_within_admission () =
  let captured = Filename.temp_file "codex-worker-write-" ".jsonl" in
  Fun.protect ~finally:(fun () -> Sys.remove captured) (fun () ->
    with_fixture ~capture_path:captured
      [ init_result; account_chatgpt; thread_result; turn_result; turn_completed ]
      (fun path ->
        with_one_worker @@ fun ~env ~hold ~release:_ ->
        (* The client also has to start and answer within this bound. *)
        let admission_timeout_s = 2.0 in
        let sent = ref 0 in
        let config =
          { (Runtime_codex_config.default_config ()) with cli_path = path; admission_timeout_s }
        in
        let outcome =
          Runtime_codex_app_server.run_turn
            ~thread:(Runtime_codex_config.Persistent Runtime_codex_config.Start)
            ~mgr:(Eio.Stdenv.process_mgr env) ~clock:(Eio.Stdenv.clock env)
            ~cwd:Eio.Path.(Eio.Stdenv.fs env / "/tmp")
            ~on_turn_starting:(fun ~thread_id:_ ->
              hold ();
              Ok ())
            ~on_prompt_sent:(fun () -> incr sent)
            ~account:(fixture_account ())
            config ~prompt:"fixture" ~images:[]
        in
        check_ended_at_the_admission_bound ~name:"turn/start" ~admission_timeout_s ~sent:!sent outcome;
        let methods =
          In_channel.with_open_bin captured In_channel.input_lines
          |> List.map (fun line ->
            Yojson.Safe.from_string line
            |> Yojson.Safe.Util.member "method"
            |> Yojson.Safe.Util.to_string)
        in
        check bool "the thread was asked for" true (List.mem "thread/start" methods);
        check bool "the turn was not" false (List.mem "turn/start" methods)))
;;

(* Codex answers something before each of the three requests that carry the
   input, and the permission to send it can end in that wait. *)
let test_a_refused_input_is_not_written () =
  let label = Runtime_codex_wire.context_submission_method_label in
  let carrying =
    List.map label Runtime_codex_wire.[ Thread_start; Thread_inject_items; Turn_start ]
  in
  let run ~allowed =
    with_fixture ~inject_items:true
      [ init_result; account_chatgpt; thread_result
      ; {|{"id":4,"result":{}}|}
      ; {|{"id":5,"result":{"turn":{"id":"turn-1"}}}|}
      ; item_completed; turn_completed ]
      (fun path ->
         let written = ref [] in
         let result =
           run_fixture path ~developer_context:[ "current fact" ]
             ~authorize_input:(fun () ->
               if List.length !written < allowed then Ok () else Error "withdrawn")
             ~on_context_submission:(fun method_ -> written := label method_ :: !written)
         in
         List.rev !written, result)
  in
  List.iteri
    (fun allowed next ->
       let written, result = run ~allowed in
       (match result with
        | Error (Runtime_codex_error.Protocol_error { stage = "client input admission"; _ }) -> ()
        | Error error -> fail (Runtime_codex_error.error_to_string error)
        | Ok _ -> failf "the turn ran although %s was refused" next);
       check (list string) ("nothing from " ^ next ^ " on") (List.take allowed carrying) written)
    carrying;
  let written, result = run ~allowed:(List.length carrying) in
  check bool "an allowed input completes" true (Result.is_ok result);
  check (list string) "an allowed input is written whole" carrying written
;;

(* The permission can also end after everything Codex had to answer, while the
   request waits for a worker to encode it. *)
let test_an_input_refused_while_it_waits_for_a_worker_is_not_written () =
  with_fixture
    [ init_result; account_chatgpt; thread_result; turn_result; turn_completed ]
    (fun path ->
      with_one_worker @@ fun ~env ~hold ~release ->
      Eio.Switch.run @@ fun sw ->
      let clock = Eio.Stdenv.clock env in
      let allowed = ref true and written = ref [] in
      let outcome =
        Runtime_codex_app_server.run_turn
          ~thread:(Runtime_codex_config.Persistent Runtime_codex_config.Start)
          ~mgr:(Eio.Stdenv.process_mgr env) ~clock
          ~cwd:Eio.Path.(Eio.Stdenv.fs env / "/tmp")
          ~authorize_input:(fun () -> if !allowed then Ok () else Error "withdrawn")
          ~on_turn_starting:(fun ~thread_id:_ ->
            hold ();
            Eio.Fiber.fork ~sw (fun () ->
              (* By then the turn's request waits. If it does not yet, it finds
                 the permission gone all the same. *)
              Eio.Time.sleep clock 0.05;
              allowed := false;
              release ());
            Ok ())
          ~on_context_submission:(fun method_ -> written := method_ :: !written)
          ~account:(fixture_account ())
          { (Runtime_codex_config.default_config ()) with cli_path = path }
          ~prompt:"fixture" ~images:[]
      in
      (match outcome with
       | Error (Runtime_codex_error.Protocol_error { stage = "client input admission"; _ }) -> ()
       | Error error -> fail (Runtime_codex_error.error_to_string error)
       | Ok _ -> fail "the turn ran although its input was refused");
      check (list string) "the thread was written and the turn was not" [ "thread/start" ]
        (List.map Runtime_codex_wire.context_submission_method_label !written))
;;

let test_worker_rejects_invalid_developer_instructions () =
  let captured = Filename.temp_file "codex-invalid-worker-input-" ".jsonl" in
  Fun.protect ~finally:(fun () -> Sys.remove captured) (fun () ->
    with_fixture ~capture_path:captured
      [ init_result; account_chatgpt; thread_result; turn_result; turn_completed ]
      (fun path ->
        let sent = ref 0 in
        (match run_fixture ~worker_pool:true
                 ~developer_instructions:"invalid-\xff"
                 ~on_prompt_sent:(fun () -> incr sent) path with
         (* The client was running: an exception after spawn is a
            runtime-boundary failure, not a spawn refusal (#28072). *)
         | Error (Runtime_codex_error.Protocol_error { stage = "runtime boundary"; detail }) ->
           check string "worker exception keeps the offending field"
             (Printexc.to_string (Failure
                "codex app-server stdin: refusing invalid UTF-8 payload (field params.developerInstructions)"))
             detail
         | Error error -> fail (Runtime_codex_error.error_to_string error)
         | Ok _ -> fail "invalid UTF-8 was sent to the client");
        check int "rejected encoding has no transmission callback" 0 !sent;
        let methods =
          In_channel.with_open_bin captured In_channel.input_lines
          |> List.map (fun line ->
            Yojson.Safe.from_string line
            |> Yojson.Safe.Util.member "method" |> Yojson.Safe.Util.to_string)
        in
        check (list string) "the invalid thread request was never written"
          [ "initialize"; "initialized"; "account/read" ] methods))
;;

let test_handshake_is_bounded_by_admission () =
  with_fixture
    ~initial_line_delay_s:0.75
    [ init_result; account_chatgpt; thread_result; turn_result; turn_completed ]
    (fun path ->
       match
         run_fixture
           ~admission_timeout_s:0.3
           path
       with
       | Error
           (Runtime_codex_error.Timeout
              { seconds; turn_accepted = (Some false | None); _ }) ->
         check (float 0.001) "admission timeout" 0.3 seconds
       | Error error -> fail (Runtime_codex_error.error_to_string error)
       | Ok _ -> fail "the app-server handshake ran past its admission window")
;;

let test_silence_after_turn_acceptance_does_not_end_the_turn () =
  with_fixture
    ~terminal_line_delay_s:0.75
    ~terminal_line_delay_start_index:1
    [ init_result
    ; account_chatgpt
    ; thread_result
    ; turn_result
    ; item_completed
    ; turn_completed
    ]
    (fun path ->
       match
         run_fixture
           ~admission_timeout_s:0.3
           path
       with
       | Ok turn -> check string "the turn outlasts the admission window" "MASC_SUBSCRIPTION_OK" turn.text
       | Error error -> fail (Runtime_codex_error.error_to_string error))
;;

let test_state_callback_timeout_is_typed () =
  with_fixture [ init_result; account_chatgpt; thread_result ] (fun path ->
    match
      run_fixture
        ~admission_timeout_s:0.3
        ~on_thread_ready_delay_s:0.75
        path
    with
    | Error (Runtime_codex_error.Timeout { seconds; _ }) ->
      check (float 0.001) "exact callback timeout" 0.3 seconds
    | Error error -> fail (Runtime_codex_error.error_to_string error)
    | Ok _ -> fail "blocking app-server callback ignored its timeout")
;;

let test_thread_ready_callback_is_bounded_by_admission () =
  with_fixture [ init_result; account_chatgpt; thread_result ] (fun path ->
    let outcome =
      Eio_main.run (fun env ->
        let clock = Eio.Stdenv.clock env in
        let config =
          { (Runtime_codex_config.default_config ()) with
            cli_path = path
          ; admission_timeout_s = 0.3
          }
        in
        Runtime_codex_app_server.run_turn
          ~thread:(Runtime_codex_config.Persistent Runtime_codex_config.Start)
          ~mgr:(Eio.Stdenv.process_mgr env)
          ~clock
          ~cwd:Eio.Path.(Eio.Stdenv.fs env / "/tmp")
          ~on_thread_ready:(fun ~thread_id:_ ->
            Eio.Time.sleep clock 0.75;
            Ok ())
          ~account:(fixture_account ())
          config
          ~prompt:"fixture"
          ~images:[])
    in
    match outcome with
    | Error (Runtime_codex_error.Timeout { seconds; turn_accepted = (Some false | None); _ }) ->
      check (float 0.001) "admission timeout" 0.3 seconds
    | Error (Runtime_codex_error.Timeout { turn_accepted = Some true; _ }) ->
      fail "pre-dispatch admission timeout was marked turn-accepted"
    | Error error -> fail (Runtime_codex_error.error_to_string error)
    | Ok _ -> fail "the thread-ready callback ran past its admission window")
;;

let test_silence_after_turn_dispatch_does_not_end_the_turn () =
  with_fixture
    ~terminal_line_delay_s:0.75
    [ init_result; account_chatgpt; thread_result; turn_result; turn_completed ]
    (fun path ->
       let outcome =
         Eio_main.run (fun env ->
           let config =
             { (Runtime_codex_config.default_config ()) with
               cli_path = path
             ; admission_timeout_s = 0.3
             }
           in
           Runtime_codex_app_server.run_turn
             ~thread:(Runtime_codex_config.Persistent Runtime_codex_config.Start)
             ~mgr:(Eio.Stdenv.process_mgr env)
             ~clock:(Eio.Stdenv.clock env)
             ~cwd:Eio.Path.(Eio.Stdenv.fs env / "/tmp")
             ~account:(fixture_account ())
             config
             ~prompt:"fixture"
             ~images:[])
       in
       match outcome with
       | Ok turn -> check string "turn completes" "MASC_SUBSCRIPTION_OK" turn.text
       | Error error -> fail (Runtime_codex_error.error_to_string error))
;;

let test_turn_started_callback_is_bounded_by_admission () =
  with_fixture
    [ init_result; account_chatgpt; thread_result; turn_result ]
    (fun path ->
       match
         run_fixture
           ~admission_timeout_s:0.3
           ~on_turn_started_delay_s:0.75
           path
       with
       | Error
           (Runtime_codex_error.Timeout
              { seconds; turn_accepted = Some true; _ }) ->
         check (float 0.001) "host callback timeout" 0.3 seconds
       | Error
           (Runtime_codex_error.Timeout
              { turn_accepted = (Some false | None); _ }) ->
         fail "accepted turn callback timeout lost dispatch ambiguity"
       | Error error -> fail (Runtime_codex_error.error_to_string error)
       | Ok _ -> fail "the host state callback ran past its admission window")
;;

(* The former "dispatch ambiguity precedes turn-start acknowledgement" case
   was deleted rather than repaired (#28485). Born in #28322 asserting a
   write-bound saturation the runtime has never had — [await_response] rejects
   the FIRST unsupported server request and fails the turn, so its
   2048-request flood never reached the reject-write path, and under a 0.05s
   admission bound the observed error raced between [Unsupported_server_request]
   and the idle timeout. The fail-fast contract it could have pinned is
   already pinned deterministically by [test_server_request_fails_closed]
   above. Whether a pre-ack failure should classify as dispatch-ambiguous
   (not safe to retry) is a live design question tracked in the follow-up
   issue; a test for it belongs with that implementation. *)

let test_callback_timeout_origin_is_preserved () =
  with_fixture [ init_result; account_chatgpt; thread_result ] (fun path ->
    check_raises
      "callback-origin timeout escapes unchanged"
      Eio.Time.Timeout
      (fun () ->
         Eio_main.run (fun env ->
           let config =
             { (Runtime_codex_config.default_config ()) with
               cli_path = path
             }
           in
           Runtime_codex_app_server.run_turn
             ~thread:(Runtime_codex_config.Persistent Runtime_codex_config.Start)
             ~mgr:(Eio.Stdenv.process_mgr env)
             ~clock:(Eio.Stdenv.clock env)
             ~cwd:Eio.Path.(Eio.Stdenv.fs env / "/tmp")
             ~on_thread_ready:(fun ~thread_id:_ -> raise Eio.Time.Timeout)
             ~account:(fixture_account ())
             config
             ~prompt:"fixture"
             ~images:[]
           |> ignore)))
;;

let test_operator_interrupt_callback_keeps_typed_cause () =
  with_fixture [ init_result; account_chatgpt; thread_result ] (fun path ->
    let interrupt = Keeper_registry_types.Operator_interrupt in
    let backtrace = Printexc.get_callstack 0 in
    let combined = Eio.Exn.Multiple
      [ (Eio.Cancel.Cancelled interrupt, backtrace)
      ; (Stdlib.Fun.Finally_raised (Eio.Cancel.Cancelled interrupt), backtrace) ] in
    let raised =
      try
        Eio_main.run (fun env ->
          let config = { (Runtime_codex_config.default_config ()) with
            cli_path = path } in
          Runtime_codex_app_server.run_turn
            ~thread:(Runtime_codex_config.Persistent Runtime_codex_config.Start)
            ~mgr:(Eio.Stdenv.process_mgr env)
            ~clock:(Eio.Stdenv.clock env)
            ~cwd:Eio.Path.(Eio.Stdenv.fs env / "/tmp")
            ~on_thread_ready:(fun ~thread_id:_ -> raise combined)
            ~account:(fixture_account ())
            config ~prompt:"fixture" ~images:[] |> ignore);
        None
      with exn -> Some exn in
    check bool "combined operator interrupt survives the Codex transport" true
      (Option.fold ~none:false ~some:Keeper_registry_types.is_operator_interrupt raised))
;;

let test_terminal_error_notification_uses_official_context_error_enum () =
  let terminal =
    {|{"method":"error","params":{"threadId":"thread-1","turnId":"turn-1","willRetry":false,"error":{"message":"context is full","codexErrorInfo":"contextWindowExceeded"}}}|}
  in
  with_fixture
    [ init_result; account_chatgpt; thread_result; turn_result; terminal ]
    (fun path ->
       match run_fixture path with
       | Error
           (Runtime_codex_error.Context_window_exceeded
              { message = "context is full"; tool_effect_attempted = false }) ->
         ()
       | Error error -> fail (Runtime_codex_error.error_to_string error)
       | Ok _ -> fail "typed terminal context overflow did not fail the turn")
;;

let test_nonterminal_notifications_do_not_preempt_completion () =
  let progress =
    {|{"method":"account/rateLimits/updated","params":{"rateLimits":{}}}|}
  in
  let lines =
    [ init_result; account_chatgpt; thread_result; turn_result ]
    @ List.init 256 (fun _ -> progress)
    @ [ item_completed; turn_completed ]
  in
  with_fixture lines (fun path ->
    match run_fixture path with
    | Ok turn ->
      check string "completed after progress" "MASC_SUBSCRIPTION_OK" turn.text
    | Error error -> fail (Runtime_codex_error.error_to_string error)
    )
;;

(* Shape from codex-cli 0.156.0's generated schema
   (v2/AccountRateLimitsUpdatedNotification.json). A readable update is
   recorded for the account and reaches the host; one missing the required
   [usedPercent] is logged; neither changes how the turn ends. *)
let test_rate_limit_updates_are_reported_without_changing_the_turn () =
  let readable =
    {|{"method":"account/rateLimits/updated","params":{"rateLimits":{"limitId":"codex","limitName":null,"primary":{"usedPercent":100,"windowDurationMins":300,"resetsAt":1790200000},"secondary":null,"credits":null,"planType":"pro","rateLimitReachedType":null}}}|}
  in
  let unreadable =
    {|{"method":"account/rateLimits/updated","params":{"rateLimits":{"limitId":"codex","primary":{"resetsAt":1}}}}|}
  in
  let reports = ref [] in
  let on_stream_event = function
    | Runtime_codex_turn.Usage_windows_reported report -> reports := report :: !reports
    | Turn_started _ | Text_delta _ | Thinking_delta _ | Text_completed _ | Thinking_completed _ | Media_output _ | Dynamic_tool_started _ | Dynamic_tool_finished _ | Tool_delivery_closed _
    | Native_tool_started _ | Native_tool_finished _ | Native_tool_progress _ | Elicitation_cancelled _
    | Usage_reported _ | Compaction_observed
    | Turn_finished _ -> ()
  in
  with_fixture
    [ init_result; account_chatgpt; thread_result; turn_result; readable; unreadable
    ; item_completed; turn_completed
    ]
    (fun path ->
       let account_home = "/tmp/codex-account-usage" in
       match run_fixture ~account_home ~on_stream_event path with
       | Error error -> fail (Runtime_codex_error.error_to_string error)
       | Ok turn ->
         check string "turn completes" "MASC_SUBSCRIPTION_OK" turn.text;
         (match
            Runtime_provider_usage_window.state
              ~scope:(Runtime_quota_window.scope_of_codex_home (Some account_home))
          with
          | Reported ({ window = { kind = Five_hour; _ }; _ }, []) -> ()
          | Reported _ | Reported_no_windows _ | Not_reported_since_start ->
            fail "the account has no usage of its own turn");
         (match !reports with
          | [ { Runtime_provider_usage_window.source = Codex_account_rate_limits_updated
              ; windows =
                  [ { limit_id = Some "codex"
                    ; model_group = None
                    ; kind = Five_hour
                    ; role = Gates_model_calls
                    ; utilization = Percent 100
                    ; resets_at = Some 1790200000
                    }
                  ]
              }
            ] -> ()
          | reports ->
            failf "expected one readable usage report, got %d" (List.length reports)))
;;

let test_item_output_deltas_are_typed_and_unbounded () =
  let delta index =
    Printf.sprintf
      {|{"method":"item/commandExecution/outputDelta","params":{"threadId":"thread-1","turnId":"turn-1","itemId":"command-1","delta":"chunk-%d"}}|}
      index
  in
  with_fixture
    ([ init_result; account_chatgpt; thread_result; turn_result ]
     @ List.init 129 delta
     @ [ item_completed; turn_completed ])
    (fun path ->
      match run_fixture path with
      | Ok result ->
        check string "terminal text" "MASC_SUBSCRIPTION_OK" result.text
      | Error error -> fail (Runtime_codex_error.error_to_string error));
  let wrong_identity =
    {|{"method":"item/commandExecution/outputDelta","params":{"threadId":"thread-other","turnId":"turn-1","itemId":"command-1","delta":"chunk"}}|}
  in
  with_fixture
    [ init_result; account_chatgpt; thread_result; turn_result; wrong_identity ]
    (fun path ->
      match run_fixture path with
      | Error (Runtime_codex_error.Protocol_error _) -> ()
      | Error error -> fail (Runtime_codex_error.error_to_string error)
      | Ok _ -> fail "item output delta with the wrong identity was admitted")
;;

(* An empty or whitespace stream chunk is ordinary in a streaming protocol and
   this decoder never reads the payload. It used to reject both, which ended
   the turn, put the official-client session into Recovery_required, and made
   every later turn for that keeper fail closed until an operator resolved it
   by hand: three such chunks accounted for 3,236 rejected turns across three
   Keepers in one retained log window (#27967).

   The rejections that must survive are in the same test, because widening a
   decoder is only correct if it stops accepting nothing else: an empty
   identifier, a delta that is not a string, an absent delta, and a chunk
   belonging to another turn. *)
let test_empty_output_delta_does_not_end_the_turn () =
  let delta payload =
    Printf.sprintf
      {|{"method":"item/commandExecution/outputDelta","params":{"threadId":"thread-1","turnId":"turn-1","itemId":"command-1","delta":%s}}|}
      payload
  in
  List.iter
    (fun (label, payload) ->
      with_fixture
        [ init_result
        ; account_chatgpt
        ; thread_result
        ; turn_result
        ; delta payload
        ; item_completed
        ; turn_completed
        ]
        (fun path ->
          match run_fixture path with
          | Ok result -> check string label "MASC_SUBSCRIPTION_OK" result.text
          | Error error -> fail (Runtime_codex_error.error_to_string error)))
    [ "empty delta", {|""|}
    ; "whitespace delta", {|"   "|}
    ; "newline delta", {|"\n"|}
    ];
  (* itemId is not read here, so its content cannot change what this frame
     decides. It used to be required non-empty and a keeper died on the frames
     that carried it empty; the identity check that does matter -- threadId and
     turnId -- is asserted unchanged in the rejection list below. *)
  List.iter
    (fun (label, notification) ->
      with_fixture
        [ init_result
        ; account_chatgpt
        ; thread_result
        ; turn_result
        ; notification
        ; item_completed
        ; turn_completed
        ]
        (fun path ->
          match run_fixture path with
          | Ok result -> check string label "MASC_SUBSCRIPTION_OK" result.text
          | Error error -> fail (Runtime_codex_error.error_to_string error)))
    [ ( "empty itemId"
      , {|{"method":"item/commandExecution/outputDelta","params":{"threadId":"thread-1","turnId":"turn-1","itemId":"","delta":"chunk"}}|}
      )
    ; ( "absent itemId"
      , {|{"method":"item/commandExecution/outputDelta","params":{"threadId":"thread-1","turnId":"turn-1","delta":"chunk"}}|}
      )
    ];
  List.iter
    (fun (label, notification) ->
      with_fixture
        [ init_result; account_chatgpt; thread_result; turn_result; notification ]
        (fun path ->
          match run_fixture path with
          | Error (Runtime_codex_error.Protocol_error _) -> ()
          | Error error -> fail (Runtime_codex_error.error_to_string error)
          | Ok _ -> fail label))
    [ ( "a non-string delta was admitted", delta "42" )
    ; ( "a delta that is not present was admitted"
      , {|{"method":"item/commandExecution/outputDelta","params":{"threadId":"thread-1","turnId":"turn-1","itemId":"command-1"}}|}
      )
    ; ( "an empty turnId was admitted"
      , {|{"method":"item/commandExecution/outputDelta","params":{"threadId":"thread-1","turnId":"","itemId":"command-1","delta":"chunk"}}|}
      )
    ]
;;

let suites =
  [ ( "turn protocol"
    , [ test_case "ChatGPT turn completes" `Quick test_chatgpt_subscription_turn
      ; test_case "a fully held carrier contributes no bytes" `Quick test_fully_held_carrier_contributes_no_bytes
      ; test_case "context frames reach the callback after their write" `Quick test_context_frame_callback
      ; test_case "prompt transmission boundary" `Quick
            (fun () -> test_prompt_transmission_boundary ())
      ; test_case "worker encoded prompt transmission boundary" `Quick
            (fun () -> test_prompt_transmission_boundary ~worker_pool:true ())
      ; test_case "stalled turn write is an input-write failure, not a pre-turn timeout" `Quick
            test_stalled_turn_write_is_not_a_pre_turn_timeout
      ; test_case "turn/start Eio timeout keeps its identity through the submission catch" `Quick
            test_turn_start_eio_timeout_keeps_its_identity
      ; test_case "background read outlives the turn" `Quick test_background_read_outlives_the_turn
      ; test_case "malformed JSON fails closed" `Quick test_malformed_json_fails_closed
      ; test_case
            "duplicate object keys fail closed"
            `Quick
            test_duplicate_object_keys_fail_closed
      ; test_case
            "notification without params fails closed"
            `Quick
            test_notification_without_params_fails_closed
      ; test_case "server request fails closed" `Quick test_server_request_fails_closed
      ; test_case "MCP cancellation continues to MASC dynamic tools" `Quick
            test_elicitation_cancel_then_dynamic_tool
      ; test_case "MCP elicitation identity and form validation" `Quick
            test_invalid_elicitation_keeps_protocol_error
      ; test_case "failed turn keeps typed error fields" `Quick
            test_failed_turn_keeps_typed_error_fields
      ; test_case "failed turn uses official context error enum" `Quick
            test_failed_turn_uses_official_context_error_enum
      ; test_case "wrapped Responses context error reaches overflow" `Quick
            test_wrapped_context_error_reaches_overflow
      ; test_case "wrapped context error requires a provider envelope" `Quick
            test_wrapped_context_error_requires_provider_envelope
      ; test_case "error notification reads usage limit" `Quick
            test_error_notification_reads_usage_limit
      ; test_case "usage frames report the thread count before a usage limit ends the turn" `Quick
            test_usage_frames_report_the_thread_count_before_a_usage_limit_ends_the_turn
      ; test_case "failed turn reads object and unknown error info" `Quick
            test_failed_turn_reads_object_and_unknown_error_info
      ; test_case "HTTP failure requires a matching terminal" `Quick
            test_http_failure_requires_a_matching_terminal
      ; test_case "failed turn keeps unnamed error scalars" `Quick
            test_failed_turn_keeps_unnamed_error_scalars
      ; test_case "failed turn stays failed" `Quick test_failed_turn_is_not_completion
      ; test_case
            "retry notifications are observational"
            `Quick
            test_retry_notifications_are_observational
      ; test_case
            "an MCP item is observed as a tool item"
            `Quick
            test_mcp_item_is_observed_as_a_tool_item
      ; test_case
            "a sleep item is not a tool"
            `Quick
            test_sleep_item_is_not_a_tool
      ; test_case
            "a busy worker does not hold a turn past admission"
            `Quick
            test_a_wait_for_a_worker_is_bounded
      ; test_case
            "a busy worker does not hold a turn's request past admission"
            `Quick
            test_a_request_waits_for_a_worker_within_admission
      ; test_case
            "a refused input is not written"
            `Quick
            test_a_refused_input_is_not_written
      ; test_case
            "an input refused while it waits for a worker is not written"
            `Quick
            test_an_input_refused_while_it_waits_for_a_worker_is_not_written
      ; test_case
            "worker rejects invalid developer instructions before writing"
            `Quick
            test_worker_rejects_invalid_developer_instructions
      ; test_case "protocol EOF after a complete turn/start write" `Quick
            test_protocol_eof_after_turn_write
      ; test_case
            "handshake is bounded by admission"
            `Quick
            test_handshake_is_bounded_by_admission
      ; test_case
            "silence after turn acceptance does not end the turn"
            `Quick
            test_silence_after_turn_acceptance_does_not_end_the_turn
      ; test_case
            "state callback timeout is typed"
            `Quick
            test_state_callback_timeout_is_typed
      ; test_case
            "thread-ready callback is bounded by admission"
            `Quick
            test_thread_ready_callback_is_bounded_by_admission
      ; test_case
            "silence after turn dispatch does not end the turn"
            `Quick
            test_silence_after_turn_dispatch_does_not_end_the_turn
      ; test_case
            "turn-started callback is bounded by admission"
            `Quick
            test_turn_started_callback_is_bounded_by_admission
      ; test_case
            "callback timeout origin is preserved"
            `Quick
            test_callback_timeout_origin_is_preserved
      ; test_case "operator interrupt callback keeps typed cause" `Quick
            test_operator_interrupt_callback_keeps_typed_cause
      ; test_case
            "terminal error notification uses official context error enum"
            `Quick
            test_terminal_error_notification_uses_official_context_error_enum
      ; test_case
             "nonterminal notifications do not preempt completion"
             `Quick
             test_nonterminal_notifications_do_not_preempt_completion
      ; test_case
             "rate-limit updates are reported without changing the turn"
             `Quick
             test_rate_limit_updates_are_reported_without_changing_the_turn
      ; test_case
             "item output deltas are typed and unbounded"
             `Quick
             test_item_output_deltas_are_typed_and_unbounded
      ; test_case
             "an empty output delta does not end the turn"
             `Quick
             test_empty_output_delta_does_not_end_the_turn
      ; test_case
            "dispatch validation is process-free"
            `Quick
            test_dispatch_validation_is_process_free
      ; test_case "invalid context window is refused before dispatch" `Quick
            test_invalid_context_window_is_process_free
      ; test_case "concurrent status releases a pending read" `Quick
            test_concurrent_tool_does_not_block_status
      ; test_case "concurrent peer stops preserve authoritative Keeper outcomes" `Quick
            test_concurrent_tool_stop_orderings
      ; test_case "outer protocol failure survives pending tool drain" `Quick
            test_outer_protocol_error_survives_tool_drain
      ] )
  ]

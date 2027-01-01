open Alcotest
open Masc
open Test_runtime_codex_app_server_fixture

(* The same frame from an app-server that does not count cache writes: no
   breakdown has [cacheWriteInputTokens]. *)
let unreported_cache_write_token_usage_updated =
  {|{"method":"thread/tokenUsage/updated","params":{"threadId":"thread-1","turnId":"turn-1","tokenUsage":{"total":{"inputTokens":9000,"cachedInputTokens":8000,"outputTokens":700,"reasoningOutputTokens":300,"totalTokens":9700},"last":{"inputTokens":1200,"cachedInputTokens":1000,"outputTokens":80,"reasoningOutputTokens":30,"totalTokens":1280},"modelContextWindow":272000}}}|}
;;

(* The same frame with cache writes counted in both breakdowns. *)
let counted_cache_write_token_usage_updated =
  {|{"method":"thread/tokenUsage/updated","params":{"threadId":"thread-1","turnId":"turn-1","tokenUsage":{"total":{"inputTokens":9000,"cachedInputTokens":8000,"cacheWriteInputTokens":600,"outputTokens":700,"reasoningOutputTokens":300,"totalTokens":9700},"last":{"inputTokens":1200,"cachedInputTokens":1000,"cacheWriteInputTokens":150,"outputTokens":80,"reasoningOutputTokens":30,"totalTokens":1280},"modelContextWindow":272000}}}|}
;;

(* A request overflowed the window: fill_to_context_window replaces the
   running count with zero counts and the window as its total. *)
let context_window_filled_token_usage_updated =
  {|{"method":"thread/tokenUsage/updated","params":{"threadId":"thread-1","turnId":"turn-1","tokenUsage":{"total":{"inputTokens":0,"cachedInputTokens":0,"cacheWriteInputTokens":0,"outputTokens":0,"reasoningOutputTokens":0,"totalTokens":272000},"last":{"inputTokens":0,"cachedInputTokens":0,"cacheWriteInputTokens":0,"outputTokens":0,"reasoningOutputTokens":0,"totalTokens":262300},"modelContextWindow":272000}}}|}
;;

(* Ours, with the breakdown missing two required counts. *)
let truncated_token_usage_updated =
  {|{"method":"thread/tokenUsage/updated","params":{"threadId":"thread-1","turnId":"turn-1","tokenUsage":{"total":{"inputTokens":1200,"cachedInputTokens":1000,"cacheWriteInputTokens":0,"outputTokens":80,"reasoningOutputTokens":30,"totalTokens":1280},"last":{"inputTokens":1200,"cachedInputTokens":1000,"cacheWriteInputTokens":0,"outputTokens":80}}}}|}
;;

(* Ours, each with one breakdown whose counts do not nest, breaking one rule
   only. The first is an estimate that gained a cached count. *)
let estimate_with_cached_input_token_usage_updated =
  {|{"method":"thread/tokenUsage/updated","params":{"threadId":"thread-1","turnId":"turn-1","tokenUsage":{"total":{"inputTokens":9000,"cachedInputTokens":8000,"cacheWriteInputTokens":0,"outputTokens":700,"reasoningOutputTokens":300,"totalTokens":9700},"last":{"inputTokens":0,"cachedInputTokens":500,"cacheWriteInputTokens":0,"outputTokens":0,"reasoningOutputTokens":0,"totalTokens":45000},"modelContextWindow":272000}}}|}
;;

let reasoning_over_output_token_usage_updated =
  {|{"method":"thread/tokenUsage/updated","params":{"threadId":"thread-1","turnId":"turn-1","tokenUsage":{"total":{"inputTokens":9000,"cachedInputTokens":8000,"cacheWriteInputTokens":0,"outputTokens":700,"reasoningOutputTokens":300,"totalTokens":9700},"last":{"inputTokens":1200,"cachedInputTokens":1000,"cacheWriteInputTokens":0,"outputTokens":30,"reasoningOutputTokens":80,"totalTokens":1230},"modelContextWindow":272000}}}|}
;;

let output_without_input_token_usage_updated =
  {|{"method":"thread/tokenUsage/updated","params":{"threadId":"thread-1","turnId":"turn-1","tokenUsage":{"total":{"inputTokens":9000,"cachedInputTokens":8000,"cacheWriteInputTokens":0,"outputTokens":700,"reasoningOutputTokens":300,"totalTokens":9700},"last":{"inputTokens":0,"cachedInputTokens":0,"cacheWriteInputTokens":0,"outputTokens":80,"reasoningOutputTokens":0,"totalTokens":80},"modelContextWindow":272000}}}|}
;;

(* Cache reads and writes each fit inside the input, their sum does not: a
   provider that counts input apart from its cache. *)
let cache_over_input_token_usage_updated =
  {|{"method":"thread/tokenUsage/updated","params":{"threadId":"thread-1","turnId":"turn-1","tokenUsage":{"total":{"inputTokens":9000,"cachedInputTokens":8000,"cacheWriteInputTokens":0,"outputTokens":700,"reasoningOutputTokens":300,"totalTokens":9700},"last":{"inputTokens":1200,"cachedInputTokens":1000,"cacheWriteInputTokens":300,"outputTokens":80,"reasoningOutputTokens":30,"totalTokens":1280},"modelContextWindow":272000}}}|}
;;

(* The thread's running count breaks a rule; [last] is a plain request. *)
let total_reasoning_over_output_token_usage_updated =
  {|{"method":"thread/tokenUsage/updated","params":{"threadId":"thread-1","turnId":"turn-1","tokenUsage":{"total":{"inputTokens":9000,"cachedInputTokens":8000,"cacheWriteInputTokens":0,"outputTokens":700,"reasoningOutputTokens":900,"totalTokens":9700},"last":{"inputTokens":1200,"cachedInputTokens":1000,"cacheWriteInputTokens":0,"outputTokens":80,"reasoningOutputTokens":30,"totalTokens":1280},"modelContextWindow":272000}}}|}
;;

let test_serial_tool_fences_concurrent_calls () =
  let started, signal_started = Eio.Promise.create () in
  let release, signal_release = Eio.Promise.create () in
  let order = ref [] in
  let before_first_settlement = ref None in
  let text_deltas = ref [] in
  let tool = dispatch_tool
    ~execution_mode:(fun input ->
      if Yojson.Safe.Util.(input |> member "step" |> to_int) = 2
      then Agent_core.Tool_contract.Serial else Concurrent)
    ~call_effect:Agent_core.Tool.(Always Effect_possible)
    (fun ~call_id _ ->
      if call_id = "call-1" then begin
        Eio.Promise.resolve signal_started ();
        Eio.Promise.await release
      end;
      order := call_id :: !order;
      tool_response call_id) in
  with_fixture ~await_dynamic_tools:false
    [init_result; account_chatgpt; thread_result; turn_result;
     dispatch_request 1 1; dispatch_request 2 2; dispatch_request 3 3;
     agent_message_delta; item_completed; turn_completed]
    (fun path ->
      before_fixture_terminal path 3;
      let on_stream_event = function
        | Runtime_codex_turn.Text_delta { delta; _ } ->
          text_deltas := delta :: !text_deltas;
          (match !before_first_settlement with
           | Some _ -> ()
           | None ->
             Eio.Promise.await started;
             before_first_settlement := Some !order;
             Eio.Promise.resolve signal_release ())
        | _ -> () in
      match run_fixture ~dynamic_tools:[tool] ~on_stream_event path with
      | Error error -> fail (Runtime_codex_error.error_to_string error)
      | Ok _ ->
        check (option (list string)) "no successor has run before the first settles"
          (Some []) !before_first_settlement;
        check (list string) "completion emits a later response fragment"
          ["MASC_"; "SUBSCRIPTION_OK"] (List.rev !text_deltas);
        check (list string) "serial fence orders both sides"
          ["call-1"; "call-2"; "call-3"] (List.rev !order))
;;

let test_fixture_exposes_stream_observer_failure () =
  let finished = ref false in
  let failure = Failure "expected fixture stream observer failure" in
  with_fixture [init_result; account_chatgpt; thread_result; turn_result;
    agent_message_delta; item_completed; turn_completed] (fun path ->
    let on_stream_event = function
      | Runtime_codex_turn.Turn_started _ -> raise failure
      | Turn_finished _ -> finished := true
      | _ -> () in
    check_raises "fixture rethrows an isolated observer failure" failure
      (fun () -> ignore (run_fixture ~on_stream_event path));
    check bool "production turn completes despite observer failure" true !finished)
;;

let test_fixture_preserves_stream_observer_interrupt () =
  with_fixture [init_result; account_chatgpt; thread_result; turn_result;
    item_completed; turn_completed] (fun path ->
    check_raises "stream observer interrupt leaves the runtime unchanged"
      Keeper_registry_types.Operator_interrupt
      (fun () -> ignore (run_fixture path ~on_stream_event:(function
        | Runtime_codex_turn.Turn_started _ -> raise Keeper_registry_types.Operator_interrupt
        | _ -> ()))))
;;

let test_fixture_preserves_stream_observer_cancellation () =
  let started = ref false in
  let finished = ref false in
  let reason = Failure "stream observer cancellation fixture" in
  with_fixture [init_result; account_chatgpt; thread_result; turn_result;
    item_completed; turn_completed] (fun path ->
    (try
       ignore (run_fixture path ~on_stream_event:(function
         | Runtime_codex_turn.Turn_started _ ->
           started := true;
           raise (Eio.Cancel.Cancelled reason)
         | Turn_finished _ -> finished := true
         | _ -> ()));
       fail "stream observer cancellation was converted or swallowed"
     with Eio.Cancel.Cancelled observed ->
       check bool "the original cancellation reason propagates" true (observed == reason));
    check bool "cancellation originated in the stream observer" true !started;
    check bool "cancellation never emits a completed turn" false !finished)
;;

let test_provider_error_settles_tools_and_retry_progress_does_not_close () =
  List.iter (fun provider_error ->
    let retained = ref [] in
    run_undelivered_fixture ~provider_error ~retry_progress:(not provider_error) ~eof:false
      ~retain:(fun receipt -> retained := receipt :: !retained; Ok ()) ();
    check int "pending result survives provider terminal after progress" 1 (List.length !retained))
    [true; false]
;;

let test_queued_effect_is_not_started_after_vendor_terminal () =
  let retained = ref [] in
  run_undelivered_fixture ~queued_effect:true ~eof:false
    ~retain:(fun receipt -> retained := receipt :: !retained; Ok ()) ();
  check int "both executed and unattempted receipts survive" 2 (List.length !retained);
  let queued = List.find (fun (receipt : Runtime_codex_turn.undelivered_tool_result) ->
    receipt.call_id = "call-2") !retained in
  check bool "queued effect is explicitly not executed" false
    Yojson.Safe.Util.(queued.response |> member "result" |> member "success" |> to_bool)
;;

let test_native_command_events_stay_distinct_from_dynamic_tools () =
  let stream_events = ref [] in
  with_fixture
    [ init_result
    ; account_chatgpt
    ; thread_result
    ; turn_result
    ; native_command_started
    ; native_command_completed
    ; agent_message_delta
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
       | Ok result ->
         check int "no MASC dynamic calls" 0 result.dynamic_tool_calls;
         let open Runtime_codex_turn in
         match List.rev !stream_events with
         | [ Turn_started { turn_id = "turn-1"; model = "gpt-fixture" }
           ; Native_tool_started
               { identity = Some (Runtime_native_tools.Call_id "native-command-1")
               ; tool_name = Some "commandExecution"
               ; origin = Runtime_native_tools.Built_in
               }
           ; Native_tool_finished
               { observation = { identity = Some (Runtime_native_tools.Call_id "native-command-1")
               ; tool_name = Some "commandExecution"
               ; origin = Runtime_native_tools.Built_in
               }; completion = _ }
           ; Text_delta { item_id = Some "message-1"; delta = "MASC_" }
           ; Text_delta {item_id=Some "message-1"; delta="SUBSCRIPTION_OK"}
           ; Text_completed { item_id = Some "message-1"; source = Item_content }
            ; Turn_finished { text = "MASC_SUBSCRIPTION_OK" }
           ] -> ()
         | _ -> fail "Codex native command activity was projected as a MASC tool")
;;

(* The stderr drain used to be an ordinary fiber of the process switch, so a
   served turn waited for a background child to release stderr: unbounded for
   an orphaned MCP server. [turn_return_window_s] bounds the whole measured
   run (Eio_main start, spawn, protocol, exit): spawning the shell measured
   p50 12 ms with a 409 ms tail under load on this repo's machine, and the
   regression it guards against takes the holder's full 20 s. *)
let turn_return_window_s = 5.0

let pipe_holder_outliving_the_turn_s = 20.0

let test_turn_returns_before_a_background_child_releases_the_pipes () =
  with_fixture
    ~pipe_holder_s:pipe_holder_outliving_the_turn_s
    [ init_result
    ; account_chatgpt
    ; thread_result
    ; turn_result
    ; agent_message_delta
    ; item_completed
    ; turn_completed
    ]
    (fun path ->
       let started = Unix.gettimeofday () in
       match run_fixture path with
       | Error error -> fail (Runtime_codex_error.error_to_string error)
       | Ok result ->
         let elapsed = Unix.gettimeofday () -. started in
         check int "no MASC dynamic calls" 0 result.dynamic_tool_calls;
         check bool
           (Printf.sprintf "turn returned in %.3fs, before the holder released the pipes" elapsed)
           true
           (elapsed < turn_return_window_s))
;;

let test_context_error_records_prior_tool_effect () =
  let tool : Runtime_codex_turn.dynamic_tool =
    { name = "masc_probe"
    ; description = "Record one deterministic tool effect"
    ; input_schema = `Assoc [ "type", `String "object" ]
    ; loading = Runtime_official_client_tool.On_demand
    ; result_bound = Runtime_official_client_tool.Unbounded
    ; execution_mode = (fun _ -> Agent_core.Tool_contract.Serial)
    ; call_effect = Agent_core.Tool.(Always Effect_possible)
    ; call =
        (fun ~call_id:_ _ ->
          { Runtime_codex_turn.success = true
          ; content = "effect applied"
          ; content_blocks = None; abort_turn = None; on_response_sent = None
          })
    }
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
    (fun path ->
       match run_fixture ~dynamic_tools:[ tool ] path with
       | Error
           (Runtime_codex_error.Context_window_exceeded
              { message = "context is full"; tool_effect_attempted = true }) ->
         ()
       | Error error -> fail (Runtime_codex_error.error_to_string error)
       | Ok _ -> fail "context overflow after a tool effect was not reported")
;;

let test_read_only_overflow_contract () =
  let completed_failure =
    {|{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-1","items":[],"status":"failed","error":{"message":"context is full","codexErrorInfo":"contextWindowExceeded"}}}}|}
  in
  let notification_failure =
    {|{"method":"error","params":{"threadId":"thread-1","turnId":"turn-1","willRetry":false,"error":{"message":"context is full","codexErrorInfo":"contextWindowExceeded"}}}|}
  in
  List.iter (fun terminal ->
    List.iter (fun (call_effect, expected) ->
      let tool : Runtime_codex_turn.dynamic_tool =
        { name = "masc_probe"; description = "Declared effect fixture"
        ; input_schema = `Assoc [ "type", `String "object" ]
        ; loading = Runtime_official_client_tool.On_demand
        ; result_bound = Runtime_official_client_tool.Unbounded
        ; execution_mode = (fun _ -> Agent_core.Tool_contract.Serial)
        ; call_effect = Agent_core.Tool.Always call_effect
        ; call = (fun ~call_id:_ _ ->
            { success = true; content = "observed"; content_blocks = None; abort_turn = None; on_response_sent = None })
        }
      in
      with_fixture
        [ init_result; account_chatgpt; thread_result; turn_result; tool_call_request; terminal ]
        (fun path -> match run_fixture ~dynamic_tools:[tool] path with
         | Error (Runtime_codex_error.Context_window_exceeded {tool_effect_attempted; _}) ->
           check bool "effect contract reaches both terminal forms" expected tool_effect_attempted
         | Error error -> fail (Runtime_codex_error.error_to_string error)
         | Ok _ -> fail "overflow unexpectedly succeeded"))
      [ Agent_core.Tool.Read_only, false; Agent_core.Tool.Effect_possible, true ])
    [ completed_failure; notification_failure
    ; wrapped_context_terminal ~notification:false
    ; wrapped_context_terminal ~notification:true ]
;;

let test_native_effect_before_overflow () =
  let overflow =
    {|{"method":"error","params":{"threadId":"thread-1","turnId":"turn-1","willRetry":false,"error":{"message":"context is full","codexErrorInfo":"contextWindowExceeded"}}}|}
  in
  let read : Runtime_codex_turn.dynamic_tool =
    { name = "masc_probe"; description = "Read before a native action"
    ; input_schema = `Assoc ["type", `String "object"]
    ; loading = Runtime_official_client_tool.On_demand
    ; result_bound = Runtime_official_client_tool.Unbounded
    ; execution_mode = (fun _ -> Agent_core.Tool_contract.Serial)
    ; call_effect = Agent_core.Tool.(Always Read_only)
    ; call = (fun ~call_id:_ _ ->
        {success = true; content = "read"; content_blocks = None; abort_turn = None; on_response_sent = None}) }
  in
  List.iter (fun method_ ->
    List.iter (fun (kind, expected) ->
      let item = Yojson.Safe.to_string (`Assoc [
        "method", `String method_; "params", `Assoc [
          "threadId", `String "thread-1"; "turnId", `String "turn-1";
          "item", `Assoc ["type", `String kind; "id", `String "native-effect"]]]) in
      with_fixture
        [init_result; account_chatgpt; thread_result; turn_result; tool_call_request; item; overflow]
        (fun path -> match run_fixture ~dynamic_tools:[read] path with
         | Error (Runtime_codex_error.Context_window_exceeded {tool_effect_attempted; _}) ->
           check bool (method_ ^ " " ^ kind ^ " effect boundary") expected tool_effect_attempted
         | Error error -> fail (Runtime_codex_error.error_to_string error)
         | Ok _ -> fail "overflow unexpectedly succeeded"))
      [ "commandExecution", true; "collabAgentToolCall", true;
        "imageGeneration", true; "futureToolItem", true;
        "reasoning", false; "dynamicToolCall", false; "contextCompaction", false ])
    ["item/started"; "item/completed"]
;;

let test_completed_compaction_has_a_typed_event () =
  let item method_ = Yojson.Safe.to_string (`Assoc
    [ "method", `String method_; "params", `Assoc
      [ "threadId", `String "thread-1"; "turnId", `String "turn-1"
      ; "item", `Assoc ["type", `String "contextCompaction"; "id", `String "compact-1"] ] ]) in
  let events = ref [] in
  with_fixture
    [ init_result; account_chatgpt; thread_result; turn_result
    ; item "item/started"; item "item/completed"; item_completed; turn_completed ]
    (fun path ->
      match run_fixture ~on_stream_event:(fun event -> events := event :: !events) path with
      | Error error -> fail (Runtime_codex_error.error_to_string error)
      | Ok _ ->
        check int "only completion emits the compaction witness" 1
          (List.length (List.filter (function
            | Runtime_codex_turn.Compaction_observed -> true
            | _ -> false) !events));
        check int "compaction is not classified as a native tool effect" 0
          (List.length (List.filter (function
            | Runtime_codex_turn.Native_tool_started _ | Native_tool_finished _ -> true
            | _ -> false) !events)))
;;

let token_usage =
  testable
    (fun fmt (usage : Runtime_codex_turn.token_usage) ->
       Format.fprintf
         fmt
         "input=%d cached=%d cache_write=%s output=%d reasoning=%d total=%d"
         usage.input_tokens
         usage.cached_input_tokens
         (match usage.cache_write_input_tokens with
          | Some count -> string_of_int count
          | None -> "unreported")
         usage.output_tokens
         usage.reasoning_output_tokens
         usage.total_tokens)
    ( = )
;;

let fixture_last_usage : Runtime_codex_turn.token_usage =
  { input_tokens = 1200
  ; cached_input_tokens = 1000
  ; cache_write_input_tokens = Some 0
  ; output_tokens = 80
  ; reasoning_output_tokens = 30
  ; total_tokens = 1280
  }
;;

let fixture_thread_total : Runtime_codex_turn.token_usage =
  { input_tokens = 9000
  ; cached_input_tokens = 8000
  ; cache_write_input_tokens = Some 0
  ; output_tokens = 700
  ; reasoning_output_tokens = 300
  ; total_tokens = 9700
  }
;;

(* #33018 #33065: the Codex lane reported every turn as zero tokens because
   nothing read the app-server's thread/tokenUsage/updated. The turn result
   now carries that frame's [last] breakdown for the turn it names, and its
   [total], the thread's running count. *)
let test_token_usage_of_this_turn_reaches_the_result () =
  with_fixture
    [ init_result
    ; account_chatgpt
    ; thread_result
    ; turn_result
    ; item_completed
    ; token_usage_updated
    ; turn_completed
    ]
    (fun path ->
      match run_fixture path with
      | Error error -> fail (Runtime_codex_error.error_to_string error)
      | Ok result ->
        (match result.usage with
         | Some
             (Runtime_codex_turn.Thread_count
               { last = Runtime_codex_turn.Request_usage last; thread_total; _ }) ->
           check token_usage "last breakdown" fixture_last_usage last;
           check token_usage "thread total" fixture_thread_total thread_total
         | Some (Runtime_codex_turn.Thread_count { last = Runtime_codex_turn.Context_estimate _; _ })
         | Some Runtime_codex_turn.Thread_count_replaced
         | None -> fail "the turn's request frame was not kept as its count");
        check (option int) "the frame's model window" (Some 272000)
          result.model_context_window;
        check string "text still lands" "MASC_SUBSCRIPTION_OK" result.text)
;;

(* A reported read and write can each fit an OCaml int even when their
   sum cannot. Exercise both positions through the app-server protocol. *)
let boundary_frame ~last_write ~total_write =
  let counts write =
    `Assoc
      [ "inputTokens", `Int max_int
      ; "cachedInputTokens", `Int (max_int - 1)
      ; "cacheWriteInputTokens", `Int write
      ; "outputTokens", `Int 0
      ; "reasoningOutputTokens", `Int 0
      ; "totalTokens", `Int max_int ]
  in
  Yojson.Safe.to_string (`Assoc
    [ "method", `String "thread/tokenUsage/updated"
    ; "params", `Assoc
        [ "threadId", `String "thread-1"; "turnId", `String "turn-1"
        ; "tokenUsage", `Assoc [ "last", counts last_write; "total", counts total_write ] ] ])
;;

(* #47538: a breakdown without [cacheWriteInputTokens] reported no cache
   write, so the count keeps it unreported instead of a reported zero. A
   breakdown that sends the field keeps the count it sent. Each breakdown is
   read on its own: the field in one says nothing about the other. *)
let test_cache_write_stays_unreported_unless_the_frame_sends_it () =
  let exact : Runtime_codex_turn.token_usage =
    { input_tokens = max_int; cached_input_tokens = max_int - 1
    ; cache_write_input_tokens = Some 1; output_tokens = 0
    ; reasoning_output_tokens = 0; total_tokens = max_int }
  in
  List.iter
    (fun (label, frame, expected_last, expected_thread_total) ->
       with_fixture
         [ init_result
         ; account_chatgpt
         ; thread_result
         ; turn_result
         ; item_completed
         ; frame
         ; turn_completed
         ]
         (fun path ->
            match run_fixture path with
            | Error error -> fail (Runtime_codex_error.error_to_string error)
            | Ok result ->
              (match result.usage with
               | Some
                   (Runtime_codex_turn.Thread_count
                     { last = Runtime_codex_turn.Request_usage last; thread_total; _ }) ->
                 check token_usage (label ^ ": last breakdown") expected_last last;
                 check token_usage (label ^ ": thread total") expected_thread_total thread_total
               | Some (Runtime_codex_turn.Thread_count { last = Runtime_codex_turn.Context_estimate _; _ })
               | Some Runtime_codex_turn.Thread_count_replaced
               | None -> fail (label ^ ": the turn's request frame was not kept as its count"))))
    [ ( "partition exactly fills the largest input"
      , boundary_frame ~last_write:1 ~total_write:1, exact, exact )
    ; ( "no cacheWriteInputTokens"
      , unreported_cache_write_token_usage_updated
      , { fixture_last_usage with cache_write_input_tokens = None }
      , { fixture_thread_total with cache_write_input_tokens = None } )
    ; ( "cacheWriteInputTokens in the thread total only"
      , thread_only_cache_write_token_usage_updated
      , { fixture_last_usage with cache_write_input_tokens = None }
      , { fixture_thread_total with cache_write_input_tokens = Some 600 } )
    ; ( "counted cacheWriteInputTokens"
      , counted_cache_write_token_usage_updated
      , { fixture_last_usage with cache_write_input_tokens = Some 150 }
      , { fixture_thread_total with cache_write_input_tokens = Some 600 } )
    ]
;;

let test_token_usage_of_another_turn_is_not_ours () =
  with_fixture
    [ init_result
    ; account_chatgpt
    ; thread_result
    ; turn_result
    ; other_turn_token_usage_updated
    ; item_completed
    ; turn_completed
    ]
    (fun path ->
      match run_fixture path with
      | Error error -> fail (Runtime_codex_error.error_to_string error)
      | Ok result ->
        check bool "foreign frame ignored" true (Option.is_none result.usage))
;;

let test_turn_without_token_usage_reports_none () =
  with_fixture
    [ init_result; account_chatgpt; thread_result; turn_result; item_completed; turn_completed ]
    (fun path ->
      match run_fixture path with
      | Error error -> fail (Runtime_codex_error.error_to_string error)
      | Ok result -> check bool "no frame, no count" true (Option.is_none result.usage))
;;

(* A compaction estimate is the size of the new history, not a request: it
   stays the turn's newest [last] as occupancy, and the thread count it rode
   with is still the spend. *)
let test_a_compaction_estimate_is_occupancy_not_a_request () =
  with_fixture
    [ init_result
    ; account_chatgpt
    ; thread_result
    ; turn_result
    ; token_usage_updated
    ; compaction_estimate_token_usage_updated
    ; item_completed
    ; turn_completed
    ]
    (fun path ->
      match run_fixture path with
      | Error error -> fail (Runtime_codex_error.error_to_string error)
      | Ok result ->
        (match result.usage with
         | Some
             (Runtime_codex_turn.Thread_count
               { last = Runtime_codex_turn.Context_estimate { estimated_tokens }
               ; thread_total
               ; opening
               }) ->
           (match opening with
            | Some { first; next_distinct } ->
              check bool "an estimate is not a measured successor" true (Option.is_none next_distinct);
              check token_usage "compaction preserves the measured opening" fixture_last_usage first.request;
              check token_usage "and that frame's counter" fixture_thread_total first.cumulative
            | None -> fail "compaction discarded the opening request");
           check int "the estimate is kept" 45000 estimated_tokens;
           check token_usage "the thread count did not move" fixture_thread_total thread_total
         | Some (Runtime_codex_turn.Thread_count { last = Runtime_codex_turn.Request_usage _; _ })
         | Some Runtime_codex_turn.Thread_count_replaced
         | None -> fail "a compaction estimate was read as a request"))
;;

(* A fill replaced the running count mid-turn, so the count read after it
   restarts from zero and cannot stand for the turn; the fold keeps that
   instead of the newest count. *)
let test_a_context_window_fill_replaces_the_turns_count () =
  with_fixture
    [ init_result
    ; account_chatgpt
    ; thread_result
    ; turn_result
    ; token_usage_updated
    ; context_window_filled_token_usage_updated
    ; second_token_usage_updated
    ; item_completed
    ; turn_completed
    ]
    (fun path ->
      match run_fixture path with
      | Error error -> fail (Runtime_codex_error.error_to_string error)
      | Ok result ->
        (match result.usage with
         | Some Runtime_codex_turn.Thread_count_replaced -> ()
         | Some (Runtime_codex_turn.Thread_count _) | None ->
           fail "a count read after a fill stood for the turn"))
;;

let test_opening_after_empty_and_repeated_counters () =
  let module C = Runtime_codex_turn in
  let usage input read : C.token_usage =
    { input_tokens = input; cached_input_tokens = read; cache_write_input_tokens = None
    ; output_tokens = 0; reasoning_output_tokens = 0; total_tokens = input }
  in
  let add last thread_total prior =
    Some (C.fold_turn_usage prior (C.frame_usage_of_breakdowns ~last ~thread_total))
  in
  let empty = usage 0 0 and cursor = usage 1000 600 in
  let echo = usage 200 130 and actual = usage 120 0 in
  let accumulated = usage 1120 600 in
  let seen = None |> add empty empty |> add echo cursor |> add echo cursor
      |> add actual accumulated |> add (usage 500 500) (usage 1620 1100) in
  match seen with
  | Some (C.Thread_count { opening = Some { first; next_distinct = Some next }; thread_total; _ }) ->
    check token_usage "an empty report cannot consume the first measurement" echo first.request;
    check token_usage "the first candidate keeps the repeated cursor" cursor first.cumulative;
    check token_usage "a later response cannot replace the first increase" actual next.request;
    check token_usage "that increase stays bound to its own frame" accumulated next.cumulative;
    check token_usage "the last count still measures the turn" (usage 1620 1100) thread_total
  | _ -> fail "lost the measured frame after a replay"
;;

let test_frame_shapes_parse_by_their_counts () =
  let usage ~input ~cached ~output ~total : Runtime_codex_turn.token_usage =
    { input_tokens = input
    ; cached_input_tokens = cached
    ; cache_write_input_tokens = Some 0
    ; output_tokens = output
    ; reasoning_output_tokens = 0
    ; total_tokens = total
    }
  in
  let request = usage ~input:1200 ~cached:0 ~output:80 ~total:1280 in
  let label = function
    | Runtime_codex_turn.Counted { last = Runtime_codex_turn.Request_usage _; _ } -> "request"
    | Runtime_codex_turn.Counted { last = Runtime_codex_turn.Context_estimate _; _ } -> "estimate"
    | Runtime_codex_turn.Context_window_filled _ -> "fill"
  in
  check string "an uncached request is a request" "request"
    (label (Runtime_codex_turn.frame_usage_of_breakdowns ~last:request ~thread_total:request));
  check string "a thread with nothing counted yet is a count, not a fill" "request"
    (label
       (Runtime_codex_turn.frame_usage_of_breakdowns
          ~last:(usage ~input:0 ~cached:0 ~output:0 ~total:0)
          ~thread_total:(usage ~input:0 ~cached:0 ~output:0 ~total:0)));
  check string "only a total in last is an estimate" "estimate"
    (label
       (Runtime_codex_turn.frame_usage_of_breakdowns
          ~last:(usage ~input:0 ~cached:0 ~output:0 ~total:45000)
          ~thread_total:request));
  check string "only a total in the thread count is a fill" "fill"
    (label
       (Runtime_codex_turn.frame_usage_of_breakdowns
          ~last:(usage ~input:0 ~cached:0 ~output:0 ~total:262300)
          ~thread_total:(usage ~input:0 ~cached:0 ~output:0 ~total:272000)))
;;

let test_truncated_token_usage_of_this_turn_fails_closed () =
  with_fixture
    [ init_result
    ; account_chatgpt
    ; thread_result
    ; turn_result
    ; item_completed
    ; truncated_token_usage_updated
    ; turn_completed
    ]
    (fun path ->
      match run_fixture path with
      | Error (Runtime_codex_error.Protocol_error { stage; _ }) ->
        check string "stage" "thread/tokenUsage/updated" stage
      | Error error -> fail (Runtime_codex_error.error_to_string error)
      | Ok _ -> fail "a half-read breakdown was admitted")
;;

let test_a_breakdown_whose_counts_do_not_nest_fails_closed () =
  List.iter
    (fun (label, frame) ->
       with_fixture
         [ init_result
         ; account_chatgpt
         ; thread_result
         ; turn_result
         ; item_completed
         ; frame
         ; turn_completed
         ]
         (fun path ->
            match run_fixture path with
            | Error (Runtime_codex_error.Protocol_error { stage; _ }) ->
              check string label "thread/tokenUsage/updated" stage
            | Error error -> fail (Runtime_codex_error.error_to_string error)
            | Ok _ -> fail (label ^ " was admitted")))
    [ "an estimate with cached input", estimate_with_cached_input_token_usage_updated
    ; "more reasoning than output", reasoning_over_output_token_usage_updated
    ; "output without input", output_without_input_token_usage_updated
    ; "cache reads and writes above the input", cache_over_input_token_usage_updated
    ; "last overflows by one", boundary_frame ~last_write:2 ~total_write:1
    ; "thread total overflows by one", boundary_frame ~last_write:1 ~total_write:2
    ; "a thread total with more reasoning than output"
    , total_reasoning_over_output_token_usage_updated
    ]
;;

(* These two sizes are the only report of what a turn actually sends: the
   keeper log's [system_and_user_bytes] sums the prompt strings and omits both
   the history and the tool declarations (#28071). The expectations are computed
   literals, not a second call to the function under test — that would pass for
   any implementation. *)
let test_history_bytes_sums_text_only () =
  let messages =
    [ { Runtime_codex_turn.role = Runtime_codex_turn.User
      ; text = "abcde"
      }
    ; { Runtime_codex_turn.role = Runtime_codex_turn.Assistant
      ; text = "fghijklmno"
      }
    ]
  in
  check int "sum of both texts" 15 (Runtime_codex_turn.history_bytes messages);
  check int "empty history is zero" 0 (Runtime_codex_turn.history_bytes []);
  (* The role is not part of the payload size: two messages differing only in
     role must measure the same, or the number would drift with the split
     between user and assistant turns rather than with the bytes sent. *)
  check
    int
    "role does not change the size"
    (Runtime_codex_turn.history_bytes
       [ { Runtime_codex_turn.role = Runtime_codex_turn.User
         ; text = "same"
         }
       ])
    (Runtime_codex_turn.history_bytes
       [ { Runtime_codex_turn.role = Runtime_codex_turn.Assistant
         ; text = "same"
         }
       ])
;;

let test_dynamic_tool_bytes_counts_name_description_and_schema () =
  let tool name description schema =
    { Runtime_codex_turn.name
    ; description
    ; input_schema = schema
    ; loading = Runtime_official_client_tool.On_demand
    ; result_bound = Runtime_official_client_tool.Unbounded
    ; execution_mode = (fun _ -> Agent_core.Tool_contract.Serial)
    ; call_effect = Agent_core.Tool.(Always Effect_possible)
    ; call =
        (fun ~call_id:_ _ ->
          { Runtime_codex_turn.success = true
          ; content = ""
          ; content_blocks = None; abort_turn = None; on_response_sent = None
          })
    }
  in
  (* {"type":"object"} serializes to 17 bytes; name 2 + description 3 + 17 = 22. *)
  let schema = `Assoc [ "type", `String "object" ] in
  check
    int
    "one tool: name + description + serialized schema"
    22
    (Runtime_codex_turn.dynamic_tool_bytes [ tool "ab" "cde" schema ]);
  check int "no tools is zero" 0 (Runtime_codex_turn.dynamic_tool_bytes []);
  check
    int
    "two tools add up"
    44
    (Runtime_codex_turn.dynamic_tool_bytes
       [ tool "ab" "cde" schema; tool "xy" "zzz" schema ])
;;

let test_tool_outbox_reaches_the_next_keeper_turn ?(refuse_input = false) ~refuse_dispatch () =
  let base_path = temp_workspace "codex-tool-outbox-" in
  let capture_path = Filename.concat base_path "next-client.jsonl" in
  let keeper_name = "outbox-fixture" in
  let get = function Ok value -> value | Error detail -> fail detail in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    run_undelivered_fixture ~eof:false
      ~retain:(fun (receipt : Runtime_codex_turn.undelivered_tool_result) ->
        Keeper_client_tool_outbox.retain ~origin:(Keeper_continuation_channel.unrouted "test receipt") ~base_path ~keeper_name
          {thread_id=receipt.thread_id;turn_id=receipt.turn_id;call_id=receipt.call_id;
           tool_name=receipt.tool_name;arguments=Keeper_client_tool_outbox.Known receipt.arguments;response=receipt.response}) ();
    let pending = get (Keeper_client_tool_outbox.load ~base_path ~keeper_name ~viewer:Keeper_client_tool_outbox.Every_receipt) in
    check int "one retained context batch" 1
      (List.length (Keeper_client_tool_outbox.developer_context pending));
    with_fixture ~capture_path ~inject_items:true ~close_after_injection:refuse_dispatch
      ([init_result; account_chatgpt; thread_result; {|{"id":4,"result":{}}|};
       {|{"id":5,"result":{"turn":{"id":"turn-1"}}}|}]
       @ (if refuse_input then
           [{|{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-1","items":[],"status":"failed","error":{"message":"input context rejected","codexErrorInfo":"contextWindowExceeded"}}}}|}]
          else [item_completed; turn_completed]))
      (fun cli_path ->
        let result = run_keeper_turn ~base_path ~keeper_name ~cli_path ~model:"gpt-fixture" () in
        (match (refuse_dispatch || refuse_input), result with
         | false, Ok _ | true, Error _ -> ()
         | false, Error error -> fail (Agent_core.Error.to_string error)
         | true, Ok _ -> fail "a refused input cannot acknowledge receipt delivery");
        let pending = get (Keeper_client_tool_outbox.load ~base_path ~keeper_name ~viewer:Keeper_client_tool_outbox.Every_receipt) in
        check int "ACK follows successful dispatch only" (if refuse_dispatch || refuse_input then 1 else 0)
          (List.length (Keeper_client_tool_outbox.developer_context pending));
        let frames = In_channel.with_open_bin capture_path In_channel.input_lines
          |> List.map Yojson.Safe.from_string in
        let open Yojson.Safe.Util in
        let injected = List.find (fun json -> member "method" json = `String "thread/inject_items") frames in
        let text = injected |> member "params" |> member "items" |> to_list |> List.hd
          |> member "content" |> to_list |> List.hd |> member "text" |> to_string in
        check bool "new client receives the completed result" true
          (String_util.contains_substring text "persisted-effect-receipt")))
;;

let test_tool_outbox_acknowledges_only_its_snapshot () =
  let base_path = temp_workspace "codex-tool-outbox-identity-" in
  let keeper_name = "outbox-fixture" in
  let get = function Ok value -> value | Error detail -> fail detail in
  let first : Keeper_client_tool_outbox.receipt =
    {thread_id = "thread-1"; turn_id = "turn-1"; call_id = "call-1";
     tool_name = "probe"; arguments = Keeper_client_tool_outbox.Known `Null; response = `String "first-result"} in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    get (Keeper_client_tool_outbox.retain ~origin:(Keeper_continuation_channel.unrouted "test receipt") ~base_path ~keeper_name first);
    let session_path = get (Keeper_official_client_session_store.path ~base_path ~keeper_name) in
    let staging = Filename.concat (Filename.dirname session_path) ".undelivered-tools-staging" in
    Fs_compat.save_file (Filename.concat staging "interrupted-write.tmp") "{partial";
    let original = get (Keeper_client_tool_outbox.load ~base_path ~keeper_name ~viewer:Keeper_client_tool_outbox.Unowned_only) in
    get (Keeper_client_tool_outbox.retain ~origin:(Keeper_continuation_channel.unrouted "test receipt") ~base_path ~keeper_name
      {first with turn_id = "turn-2"; response = `String "later-result"});
    get (Keeper_client_tool_outbox.acknowledge original);
    let remaining = get (Keeper_client_tool_outbox.load ~base_path ~keeper_name ~viewer:Keeper_client_tool_outbox.Every_receipt)
      |> Keeper_client_tool_outbox.developer_context in
    match remaining with
    | [text] -> check bool "same call id in a newer turn remains pending" true
        (String_util.contains_substring text "later-result")
    | _ -> fail "ACK deleted a receipt outside its original snapshot")
;;

let suites =
  [ ( "tools and usage"
    , [ test_case "history bytes sum text only" `Quick
            test_history_bytes_sums_text_only
      ; test_case "dynamic tool bytes count name, description, schema" `Quick
            test_dynamic_tool_bytes_counts_name_description_and_schema
      ; test_case "serial tool fences concurrent calls" `Quick
            test_serial_tool_fences_concurrent_calls
      ; test_case "fixture exposes isolated stream observer failure" `Quick
            test_fixture_exposes_stream_observer_failure
      ; test_case "fixture preserves stream observer interrupt" `Quick
            test_fixture_preserves_stream_observer_interrupt
      ; test_case "fixture preserves stream observer cancellation" `Quick
            test_fixture_preserves_stream_observer_cancellation
      ; test_case "provider terminal drains tools and retry progress stays live" `Quick
            test_provider_error_settles_tools_and_retry_progress_does_not_close
      ; test_case "queued effect is not started after vendor terminal" `Quick
            test_queued_effect_is_not_started_after_vendor_terminal
      ; test_case "retained tool receipt reaches next Keeper client" `Quick
            (test_tool_outbox_reaches_the_next_keeper_turn ~refuse_dispatch:false)
      ; test_case "input overflow retains receipt after complete input write" `Quick
            (test_tool_outbox_reaches_the_next_keeper_turn ~refuse_input:true ~refuse_dispatch:false)
      ; test_case "failed dispatch retains tool receipt" `Quick
            (test_tool_outbox_reaches_the_next_keeper_turn ~refuse_dispatch:true)
      ; test_case "tool receipt ACK preserves newer snapshot entries" `Quick
            test_tool_outbox_acknowledges_only_its_snapshot
      ; test_case "worker encoded dynamic tool callback" `Quick
            (fun () -> test_dynamic_tool_callback ~worker_pool:true ())
      ; test_case
            "token usage of this turn reaches the result"
            `Quick
            test_token_usage_of_this_turn_reaches_the_result
      ; test_case
            "cache write stays unreported unless the frame sends it"
            `Quick
            test_cache_write_stays_unreported_unless_the_frame_sends_it
      ; test_case
            "token usage of another turn is not ours"
            `Quick
            test_token_usage_of_another_turn_is_not_ours
      ; test_case
            "a turn without token usage reports none"
            `Quick
            test_turn_without_token_usage_reports_none
      ; test_case
            "a compaction estimate is occupancy, not a request"
            `Quick
            test_a_compaction_estimate_is_occupancy_not_a_request
      ; test_case
            "a context-window fill replaces the turn's count"
            `Quick
            test_a_context_window_fill_replaces_the_turns_count
      ; test_case
            "frame shapes parse by their counts"
            `Quick
            test_frame_shapes_parse_by_their_counts
      ; test_case "an empty opening or replay does not mask the first measured increase" `Quick
            test_opening_after_empty_and_repeated_counters
      ; test_case
            "a truncated token usage of this turn fails closed"
            `Quick
            test_truncated_token_usage_of_this_turn_fails_closed
      ; test_case
            "a breakdown whose counts do not nest fails closed"
            `Quick
            test_a_breakdown_whose_counts_do_not_nest_fails_closed
      ; test_case
            "native command stays distinct from dynamic tools"
            `Quick
            test_native_command_events_stay_distinct_from_dynamic_tools
      ; test_case
            "turn returns before a background child releases the pipes"
            `Quick
            test_turn_returns_before_a_background_child_releases_the_pipes
      ; test_case
            "context error records prior tool effect"
            `Quick
            test_context_error_records_prior_tool_effect
      ; test_case "read-only contract controls both overflow terminals" `Quick
            test_read_only_overflow_contract
      ; test_case "completed compaction emits a typed witness" `Quick
            test_completed_compaction_has_a_typed_event
      ; test_case "native effects remain fenced before overflow" `Quick
            test_native_effect_before_overflow
      ] )
  ]

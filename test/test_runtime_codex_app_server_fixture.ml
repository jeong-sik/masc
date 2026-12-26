open Alcotest
open Masc

let init_result =
  {|{"id":1,"result":{"userAgent":"fixture/0.147.0","codexHome":"/tmp/codex","platformFamily":"unix","platformOs":"linux"}}|}
;;

let account_chatgpt =
  {|{"id":2,"result":{"account":{"type":"chatgpt","email":"fixture@example.test","planType":"pro"},"requiresOpenaiAuth":true}}|}
;;

let thread_result =
  {|{"id":3,"result":{"thread":{"id":"thread-1"},"model":"gpt-fixture"}}|}
;;

(* The answer of a Codex that took the thread as an isolated one. *)
let isolated_thread_result =
  {|{"id":3,"result":{"thread":{"id":"thread-1"},"model":"gpt-fixture","isolatedDynamicTools":true}}|}
;;

let turn_result = {|{"id":4,"result":{"turn":{"id":"turn-1"}}}|}

let agent_message_delta =
  {|{"method":"item/agentMessage/delta","params":{"threadId":"thread-1","turnId":"turn-1","itemId":"message-1","delta":"MASC_"}}|}
;;

let item_completed =
  {|{"method":"item/completed","params":{"threadId":"thread-1","turnId":"turn-1","completedAtMs":1,"item":{"type":"agentMessage","id":"message-1","text":"MASC_SUBSCRIPTION_OK","phase":"final_answer"}}}|}
;;

let turn_completed =
  {|{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-1","items":[{"type":"agentMessage","id":"message-1","text":"MASC_SUBSCRIPTION_OK","phase":"final_answer"}],"status":"completed"}}}|}
;;

let turn_failed =
  {|{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-1","items":[],"status":"failed","error":{"message":"fixture provider rejection"}}}}|}
;;

(* The app-server's per-turn count frame: [total] is the thread's running
   sum, [last] is this turn. *)
let token_usage_updated =
  {|{"method":"thread/tokenUsage/updated","params":{"threadId":"thread-1","turnId":"turn-1","tokenUsage":{"total":{"inputTokens":9000,"cachedInputTokens":8000,"cacheWriteInputTokens":0,"outputTokens":700,"reasoningOutputTokens":300,"totalTokens":9700},"last":{"inputTokens":1200,"cachedInputTokens":1000,"cacheWriteInputTokens":0,"outputTokens":80,"reasoningOutputTokens":30,"totalTokens":1280},"modelContextWindow":272000}}}|}
;;

(* The same frame with cache writes counted in the thread total only. *)
let thread_only_cache_write_token_usage_updated =
  {|{"method":"thread/tokenUsage/updated","params":{"threadId":"thread-1","turnId":"turn-1","tokenUsage":{"total":{"inputTokens":9000,"cachedInputTokens":8000,"cacheWriteInputTokens":600,"outputTokens":700,"reasoningOutputTokens":300,"totalTokens":9700},"last":{"inputTokens":1200,"cachedInputTokens":1000,"outputTokens":80,"reasoningOutputTokens":30,"totalTokens":1280},"modelContextWindow":272000}}}|}
;;

(* The same frame for a turn this call is not awaiting. *)
let other_turn_token_usage_updated =
  {|{"method":"thread/tokenUsage/updated","params":{"threadId":"thread-1","turnId":"turn-9","tokenUsage":{"total":{"inputTokens":5,"cachedInputTokens":0,"cacheWriteInputTokens":0,"outputTokens":5,"reasoningOutputTokens":0,"totalTokens":10},"last":{"inputTokens":5,"cachedInputTokens":0,"cacheWriteInputTokens":0,"outputTokens":5,"reasoningOutputTokens":0,"totalTokens":10}}}}|}
;;

(* The frame after the turn's second model response: [total] moved on and
   [last] is that response alone. *)
let second_token_usage_updated =
  {|{"method":"thread/tokenUsage/updated","params":{"threadId":"thread-1","turnId":"turn-1","tokenUsage":{"total":{"inputTokens":11000,"cachedInputTokens":9500,"cacheWriteInputTokens":0,"outputTokens":740,"reasoningOutputTokens":310,"totalTokens":11740},"last":{"inputTokens":2000,"cachedInputTokens":1500,"cacheWriteInputTokens":0,"outputTokens":40,"reasoningOutputTokens":10,"totalTokens":2040},"modelContextWindow":272000}}}|}
;;

(* After a compaction replaces the history, Codex re-estimates the context
   (recompute_token_usage): [last] carries only the estimate as its total,
   and the thread's running count does not move. *)
let compaction_estimate_token_usage_updated =
  {|{"method":"thread/tokenUsage/updated","params":{"threadId":"thread-1","turnId":"turn-1","tokenUsage":{"total":{"inputTokens":9000,"cachedInputTokens":8000,"cacheWriteInputTokens":0,"outputTokens":700,"reasoningOutputTokens":300,"totalTokens":9700},"last":{"inputTokens":0,"cachedInputTokens":0,"cacheWriteInputTokens":0,"outputTokens":0,"reasoningOutputTokens":0,"totalTokens":45000},"modelContextWindow":272000}}}|}
;;

(* The weekly limit ends the turn after it has already paid for responses. *)
let usage_limit_terminal =
  {|{"method":"error","params":{"threadId":"thread-1","turnId":"turn-1","willRetry":false,"error":{"message":"You've hit your usage limit. Try again later.","codexErrorInfo":"usageLimitExceeded","additionalDetails":null}}}|}
;;

let wrapped_context_error_body =
  `Assoc
    [ "type", `String "error"
    ; "error", `Assoc
        [ "message", `String "Your input exceeds the context window of this model."
        ; "type", `String "invalid_request_error"
        ; "param", `String "input"
        ; "code", `String "context_length_exceeded"
        ]
    ; "status", `Int 400
    ; "sequence_number", `Int 3
    ]
;;

let failed_turn_terminal ~notification ~message ~info =
  let error = `Assoc ([ "message", `String message ]
    @ Option.to_list (Option.map (fun info -> "codexErrorInfo", info) info)) in
  let method_, params =
    if notification then
      "error", `Assoc [ "threadId", `String "thread-1"; "turnId", `String "turn-1"
                      ; "willRetry", `Bool false; "error", error ]
    else
      "turn/completed", `Assoc
        [ "threadId", `String "thread-1"
        ; "turn", `Assoc [ "id", `String "turn-1"; "items", `List []
                         ; "status", `String "failed"; "error", error ] ]
  in
  Yojson.Safe.to_string (`Assoc [ "method", `String method_; "params", params ])
;;

let wrapped_context_terminal ~notification =
  failed_turn_terminal ~notification
    ~message:(Yojson.Safe.to_string wrapped_context_error_body)
    ~info:(Some (`String "other"))
;;

let resumed_turn_result = {|{"id":4,"result":{"turn":{"id":"turn-2"}}}|}

let resumed_item_completed =
  {|{"method":"item/completed","params":{"threadId":"thread-1","turnId":"turn-2","completedAtMs":2,"item":{"type":"agentMessage","id":"message-2","text":"MASC_RESUMED_OK","phase":"final_answer"}}}|}
;;

let resumed_turn_completed =
  {|{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-2","items":[{"type":"agentMessage","id":"message-2","text":"MASC_RESUMED_OK","phase":"final_answer"}],"status":"completed"}}}|}
;;

let shell_quote value =
  "'" ^ String.concat "'\"'\"'" (String.split_on_char '\'' value) ^ "'"
;;

let rec drop count values =
  if count <= 0
  then values
  else
    match values with
    | [] -> []
    | _ :: rest -> drop (count - 1) rest
;;

(* macOS charges a one-time check on the first exec of every freshly written
   executable — measured at 0.26-0.33s (tail past 0.5s under load) on the
   reference machine, against 5-16ms for a re-run of the same file. The
   sub-100ms admission timeouts in this suite sat under that cost and timed
   out during the handshake (#31220). Every fixture script therefore takes a
   [--masc-warmup] first argument that exits before touching stdin, and is
   executed once with it right after creation, so the measured run pays only
   the re-run cost. *)

(* Two orders of magnitude above the measured first-exec cost. Only a wedged
   system check should ever reach it. *)
let warmup_deadline_s = 10.0

(* The warmup must be bounded: under full-suite load the first-exec check
   itself can wedge — a stack sample of this binary stuck for 5+ minutes
   showed 100% of samples inside [Sys.command]'s wait4 on the warmup child
   (#32181), so the unbounded wait turned a latency workaround into a
   suite-wide hang. The warmup is best-effort by design: on deadline the
   child is killed and the measured run pays the first-exec cost itself,
   which costs accuracy on one admission timing, not the whole suite. The
   child is spawned directly rather than through [Sys.command]'s shell so
   the deadline kill reaches the script, not an intermediate [sh]. *)
let warm_fresh_executable path =
  match
    Unix.create_process
      path
      [| path; "--masc-warmup" |]
      Unix.stdin
      Unix.stdout
      Unix.stderr
  with
  | exception Unix.Unix_error _ -> ()
  | pid ->
    let deadline = Unix.gettimeofday () +. warmup_deadline_s in
    let rec reap_blocking () =
      match Unix.waitpid [] pid with
      | _ -> ()
      | exception Unix.Unix_error (Unix.EINTR, _, _) -> reap_blocking ()
      | exception Unix.Unix_error _ -> ()
    in
    let rec wait () =
      match Unix.waitpid [ Unix.WNOHANG ] pid with
      | 0, _ ->
        if Unix.gettimeofday () >= deadline
        then begin
          (try Unix.kill pid Sys.sigkill with Unix.Unix_error _ -> ());
          reap_blocking ()
        end
        else begin
          Unix.sleepf 0.01;
          wait ()
        end
      | _, _ -> ()
      | exception Unix.Unix_error (Unix.EINTR, _, _) -> wait ()
      | exception Unix.Unix_error _ -> ()
    in
    wait ()
;;

let fixture_script ?(await_dynamic_tools = true) ?(close_before_turn = false) ?(stall_before_turn = false) ?stall_read_bytes ?partial_capture_path ?(close_after_injection = false) ?(inject_items = false) ?(model_pages = []) ?(model_pages_before_thread = false) ?capture_path ?initial_line_delay_s ?terminal_line_delay_s
    ?(terminal_line_delay_start_index = 0) ?(line_delays = []) ?stall_after_final_line_s
    ?pipe_holder_s lines =
  (* [stall_read_bytes] and [partial_capture_path] come as a pair: the
     fixture reads exactly that many stdin bytes into the capture file, then
     stalls (see [stall_before_turn] below). *)
  (match stall_read_bytes, partial_capture_path with
   | Some _, Some _ | None, None -> ()
   | _ -> invalid_arg "stall_read_bytes and partial_capture_path must be given together");
  let path = Filename.temp_file "masc-codex-app-server-" ".sh" in
  let output = open_out_bin path in
  let read_request ?(expect_version = false) () =
    output_string output "IFS= read -r request || exit 98\n";
    if expect_version
    then
      output_string output
        (Printf.sprintf
           "printf '%%s' \"$request\" | grep -F %s >/dev/null || exit 97\n"
           (shell_quote (Printf.sprintf {|"version":"%s"|} Build_version.current)));
    Option.iter
      (fun capture_path ->
         output_string
           output
           ("printf '%s\\n' \"$request\" >> " ^ shell_quote capture_path ^ "\n"))
      capture_path
  in
  let capture_request () =
    output_string output "IFS= read -r request || exit 98\n";
    Option.iter
      (fun capture_path ->
         output_string
           output
           ("printf '%s\\n' \"$request\" >> " ^ shell_quote capture_path ^ "\n"))
      capture_path
  in
  output_string output "#!/bin/sh\n";
  output_string output "case \"$1\" in --masc-warmup) exit 0 ;; esac\n";
  read_request ~expect_version:true ();
  Option.iter
    (fun seconds -> output_string output (Printf.sprintf "sleep %.3f\n" seconds))
    initial_line_delay_s;
  output_string output ("printf '%s\\n' " ^ shell_quote (List.nth lines 0) ^ "\n");
  read_request ();
  read_request ();
  output_string output ("printf '%s\\n' " ^ shell_quote (List.nth lines 1) ^ "\n");
  if model_pages_before_thread then List.iter (fun page ->
    read_request ();
    output_string output ("printf '%s\\n' " ^ shell_quote page ^ "\n")) model_pages;
  read_request ();
  if close_before_turn then output_string output "exec 0<&-\n";
  output_string output ("printf '%s\\n' " ^ shell_quote (List.nth lines 2) ^ "\n");
  if close_before_turn then output_string output "exit 62\n";
  (* Unlike [close_before_turn] above (stdin closed, so the write fails at
     once with EPIPE), a stall keeps stdin open but stops reading: a
     turn/start larger than the pipe buffer blocks inside the client's
     admission-bounded write. With [stall_read_bytes] the fixture first
     drains exactly that many bytes to [partial_capture_path] -- proof the
     client really wrote that far -- and only then stalls. *)
  (match stall_read_bytes, partial_capture_path with
   | Some count, Some capture ->
     output_string output
       (Printf.sprintf "head -c %d > %s\n" count (shell_quote capture));
     output_string output "exec sleep 5\n"
   | None, None ->
     if stall_before_turn then output_string output "exec sleep 5\n"
   | _ -> assert false);
  capture_request ();
  if not model_pages_before_thread then List.iter (fun page ->
    output_string output ("printf '%s\\n' " ^ shell_quote page ^ "\n");
    capture_request ()) model_pages;
  let remaining_lines =
    if inject_items then (
      (* Acknowledge thread/inject_items before reading/capturing turn/start.
         Sending all replies up front lets the host finish before the fixture
         has observed the request whose exact bytes the test asserts. *)
      if close_after_injection then output_string output "exec 0<&-\n";
      output_string output ("printf '%s\\n' " ^ shell_quote (List.nth lines 3) ^ "\n");
      if close_after_injection then output_string output "exit 63\n";
      read_request ();
      drop 4 lines)
    else drop 3 lines
  in
  List.iter
    (fun (index, _) ->
       if index < 0 || index >= List.length remaining_lines
       then
         invalid_arg
           (Printf.sprintf
              "line_delays index %d is outside the %d lines after the handshake"
              index
              (List.length remaining_lines)))
    line_delays;
  (* A background child that inherits stdout and stderr and outlives the
     CLI, the shape an orphaned MCP server leaves behind. It starts before
     the terminal lines so the race with termination cannot skip it. *)
  Option.iter
    (fun seconds -> output_string output (Printf.sprintf "sleep %.3f &\n" seconds))
    pipe_holder_s;
  List.iteri
    (fun index line ->
       (* A pause before one chosen line, by its index among the lines after
          the handshake, so one silent gap can sit inside or after an item. *)
       Option.iter
         (fun seconds -> output_string output (Printf.sprintf "sleep %.3f\n" seconds))
         (List.assoc_opt index line_delays);
       if index >= terminal_line_delay_start_index
       then
         Option.iter
           (fun seconds ->
              output_string output (Printf.sprintf "sleep %.3f\n" seconds))
           terminal_line_delay_s;
       output_string output ("printf '%s\\n' " ^ shell_quote line ^ "\n");
       if await_dynamic_tools then
         match (try Some (Yojson.Safe.from_string line) with Yojson.Json_error _ -> None) with
         | Some (`Assoc fields) when List.assoc_opt "method" fields = Some (`String "item/tool/call") ->
           output_string output "IFS= read -r tool_result || exit 98\n"
         | Some _ | None -> ())
    remaining_lines;
  (match stall_after_final_line_s with
   | None -> output_string output "while IFS= read -r ignored; do :; done\n"
   | Some seconds ->
     (* Keep stdin open and unread. Exit after a bounded wait if the client
        fails to time out and terminate the fixture. *)
     output_string output (Printf.sprintf "exec sleep %.3f\n" seconds));
  close_out output;
  Unix.chmod path 0o700;
  warm_fresh_executable path;
  path
;;

let with_fixture ?await_dynamic_tools ?close_before_turn ?stall_before_turn ?stall_read_bytes ?partial_capture_path ?close_after_injection ?inject_items ?model_pages ?model_pages_before_thread ?capture_path ?initial_line_delay_s ?terminal_line_delay_s
    ?terminal_line_delay_start_index ?line_delays ?stall_after_final_line_s ?pipe_holder_s lines f =
  let path =
    fixture_script
      ?await_dynamic_tools
      ?close_before_turn
      ?stall_before_turn
      ?stall_read_bytes
      ?partial_capture_path
      ?close_after_injection
      ?inject_items
      ?model_pages
      ?model_pages_before_thread
      ?capture_path
      ?initial_line_delay_s
      ?terminal_line_delay_s
      ?terminal_line_delay_start_index
      ?line_delays
      ?stall_after_final_line_s
      ?pipe_holder_s
      lines
  in
  Fun.protect ~finally:(fun () -> Sys.remove path) (fun () -> f path)
;;

let with_fixture_sequence ?capture_path first_lines second_lines f =
  let first_path = fixture_script ?capture_path first_lines in
  let second_path = fixture_script ?capture_path second_lines in
  let counter_path = Filename.temp_file "masc-codex-fixture-count-" ".txt" in
  Sys.remove counter_path;
  let path = Filename.temp_file "masc-codex-fixture-sequence-" ".sh" in
  let output = open_out_bin path in
  output_string output "#!/bin/sh\n";
  output_string output "case \"$1\" in --masc-warmup) exit 0 ;; esac\n";
  output_string output "count=0\n";
  output_string output
    ("if [ -f " ^ shell_quote counter_path ^ " ]; then\n"
     ^ "  IFS= read -r count < " ^ shell_quote counter_path ^ "\n"
     ^ "fi\n");
  output_string output "count=$((count + 1))\n";
  output_string output
    ("printf '%s\\n' \"$count\" > " ^ shell_quote counter_path ^ "\n");
  output_string output
    ("if [ \"$count\" -eq 1 ]; then\n"
     ^ "  exec " ^ shell_quote first_path ^ "\n"
     ^ "else\n"
     ^ "  exec " ^ shell_quote second_path ^ "\n"
     ^ "fi\n");
  close_out output;
  Unix.chmod path 0o700;
  warm_fresh_executable path;
  Fun.protect
    ~finally:(fun () ->
      List.iter
        (fun candidate ->
           if Sys.file_exists candidate then Sys.remove candidate)
        [ path; first_path; second_path; counter_path ])
    (fun () -> f path)
;;

(* The account a fixture app-server starts on: the declared home, or the home
   of the process environment when none is declared, authorized for an
   operator call. *)
let fixture_account ?account_home () =
  match
    Runtime_official_account.capture ~client:Runtime_official_account.Codex
      ~declaration:account_home
  with
  | Ok captured -> Masc_test_deps.authorized_account (Runtime_account_access.seal captured)
  | Error detail -> failwith detail
;;

(* The folders a full posture's shell may not read and the HOME its commands
   have, for a fixture turn. The client never runs a shell here; the argv
   carries them. *)
let fixture_full_shell_boundary =
  { Runtime_codex_config.refused = [ "/fixture/refused" ]; home = "/fixture/home" }
;;

let full_shell_boundary_of_posture = function
  | Runtime_native_tools.Native_full -> Some fixture_full_shell_boundary
  | Runtime_native_tools.Native_read | Runtime_native_tools.Native_none -> None
;;

let run_fixture ?on_protocol_result ?account_home ?(worker_pool = false) ?isolated_home ?(dynamic_tools = []) ?model ?speed ?reasoning_effort
    ?(thread = Runtime_codex_config.Persistent Runtime_codex_config.Start) ?(history = [])
    ?(developer_context = []) ?developer_instructions ?context_window ?(cwd = "/tmp")
    ?(admission_timeout_s = 2.0)
    ?on_thread_ready ?on_thread_ready_delay_s ?authorize_input ?on_turn_started_delay_s ?on_stream_event
    ?on_prompt_sent ?on_terminal_http_failure ?on_context_submission ?on_context_submission_delay_s ?on_reasoning_effort_resolved ?on_speed_resolved ?on_undelivered_tool_result ?(prompt = "Return the fixture marker")
    ?(images = []) ?output_schema ?(native = Runtime_native_tools.codex_default)
    ?(full_shell_boundary = full_shell_boundary_of_posture native)
    ?(git_author_environment = []) path =
  let observer_failure = ref None in
  let on_stream_event = Option.map (fun callback event ->
    try callback event with
    | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | exn ->
      let backtrace = Printexc.get_raw_backtrace () in
      if Option.is_none !observer_failure then observer_failure := Some (exn, backtrace);
      Printexc.raise_with_backtrace exn backtrace) on_stream_event in
  let result = Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
    let previous_pool = Domain_pool_ref.get () in
    Eio.Switch.on_release sw (fun () ->
      match previous_pool with
      | None -> Domain_pool_ref.clear_for_tests ()
      | Some pool -> Domain_pool_ref.set pool);
    if worker_pool then
      Domain_pool_ref.set (Domain_pool.create ~sw ~domain_count:1 env#domain_mgr)
    else Domain_pool_ref.clear_for_tests ();
    let clock = Eio.Stdenv.clock env in
    let config =
      { (Runtime_codex_config.default_config ()) with
        cli_path = path
      ; model
      ; speed
      ; isolated_home
      ; context_window
      ; native
      ; developer_instructions
      ; admission_timeout_s
      ; git_author_environment
      ; full_shell_boundary
      }
    in
    let config = { config with output_schema } in
    let on_thread_ready ~thread_id =
      Option.iter (Eio.Time.sleep clock) on_thread_ready_delay_s;
      match on_thread_ready with None -> Ok () | Some callback -> callback ~thread_id
    in
    let on_turn_started =
      Option.map
        (fun delay_s ~thread_id:_ ~turn_id:_ ->
           Eio.Time.sleep clock delay_s;
           Ok ())
        on_turn_started_delay_s
    in
    Runtime_codex_app_server.run_turn
      ?on_protocol_result
      ~mgr:(Eio.Stdenv.process_mgr env)
      ~clock
      ~cwd:Eio.Path.(Eio.Stdenv.fs env / cwd)
      ~dynamic_tools
      ?on_undelivered_tool_result
      ?reasoning_effort
      ~thread
      ~history
      ~developer_context
      ~on_thread_ready
      ?authorize_input
      ?on_turn_started
      ?on_stream_event
      ?on_prompt_sent
      ?on_terminal_http_failure
      ~on_context_submission:(fun event ->
        Option.iter (Eio.Time.sleep clock) on_context_submission_delay_s;
        Option.iter (fun callback -> callback event) on_context_submission)
      ?on_reasoning_effort_resolved
      ?on_speed_resolved
      ~account:(fixture_account ?account_home ())
      config
      ~prompt
      ~images)) in
  (* Runtime stream observers are isolated from the provider turn. Fixture
     assertions still belong to the test, even when the adapter logs them. *)
  match !observer_failure with
  | None -> result
  | Some (exn, backtrace) -> Printexc.raise_with_backtrace exn backtrace
;;

let dispatch_request index step =
  Yojson.Safe.to_string (`Assoc ["id", `String ("request-" ^ string_of_int index);
    "method", `String "item/tool/call"; "params", `Assoc
      ["threadId", `String "thread-1"; "turnId", `String "turn-1";
       "callId", `String ("call-" ^ string_of_int index); "tool", `String "masc_probe";
       "arguments", `Assoc ["step", `Int step]]])
;;

let dispatch_tool ~execution_mode ~call_effect call : Runtime_codex_turn.dynamic_tool =
  {name = "masc_probe"; description = "Dispatch fixture";
   input_schema = `Assoc ["type", `String "object"];
   loading = Runtime_official_client_tool.Upfront;
   result_bound = Runtime_official_client_tool.Unbounded;
   execution_mode; call_effect; call}
;;

let tool_response content : Runtime_codex_turn.dynamic_tool_result =
  {success = true; content; content_blocks = None; abort_turn = None; on_response_sent = None}
;;

let before_fixture_terminal path requests =
  let original = In_channel.with_open_bin path In_channel.input_all in
  let terminal = "printf '%s\\n' " ^ shell_quote item_completed in
  let reads = List.init requests (fun _ -> "IFS= read -r result || exit 98") in
  Out_channel.with_open_bin path (fun output ->
    output_string output (original |> String.split_on_char '\n'
      |> List.concat_map (fun line -> if line = terminal then reads @ [line] else [line])
      |> String.concat "\n"))
;;

let run_undelivered_fixture ?(queued_effect = false) ?(provider_error = false) ?(retry_progress = false) ~eof ~retain () =
  let started, signal_started = Eio.Promise.create () in
  let closed, signal_closed = Eio.Promise.create () in
  let effects = ref 0 in
  let response_writes = ref 0 in
  let tool = dispatch_tool
    ~execution_mode:(fun input ->
      if Yojson.Safe.Util.(input |> member "step" |> to_int) = 2
      then Agent_core.Tool_contract.Serial else Concurrent)
    ~call_effect:Agent_core.Tool.(Always Effect_possible)
    (fun ~call_id _ ->
      check string "queued effect cannot enter its handler" "call-1" call_id;
      Eio.Promise.resolve signal_started ();
      Eio.Promise.await closed;
      incr effects;
      { (tool_response "persisted-effect-receipt") with
        on_response_sent = Some (fun () -> incr response_writes) }) in
  with_fixture ~await_dynamic_tools:false
    ([init_result; account_chatgpt; thread_result; turn_result; dispatch_request 1 1]
      @ (if queued_effect then [dispatch_request 2 2] else [])
      @ (if retry_progress then
          [{|{"method":"error","params":{"willRetry":true,"error":{"message":"upstream retry"}}}|}] else [])
      @ [agent_message_delta]
      @ (if eof then [] else if provider_error then [usage_limit_terminal]
         else [item_completed; turn_completed]))
    (fun path ->
      if eof then begin
        let original = In_channel.with_open_bin path In_channel.input_all in
        Out_channel.with_open_bin path (fun output ->
          output_string output (original |> String.split_on_char '\n'
            |> List.map (fun line -> if line = "while IFS= read -r ignored; do :; done"
              then "exit 0" else line) |> String.concat "\n"))
      end;
      let on_stream_event = function
        | Runtime_codex_turn.Text_delta _ -> Eio.Promise.await started
        | Runtime_codex_turn.Tool_delivery_closed _ -> Eio.Promise.resolve signal_closed ()
        | _ -> () in
      let result = run_fixture ~dynamic_tools:[tool] ~on_stream_event
        ~on_undelivered_tool_result:retain path in
      check int "buffered original was not written after vendor close" 0 !response_writes;
      check int "effect is executed once" 1 !effects;
      match eof, provider_error, result with
      | false, false, Ok _ -> ()
      | true, _, Error (Runtime_codex_error.Process_exited _) -> ()
      | false, true, Error _ -> ()
      | _, _, Error error -> fail (Runtime_codex_error.error_to_string error)
      | _, _, Ok _ -> fail "provider termination cannot claim a successful vendor turn")
;;

let tool_call_request =
  {|{"id":"tool-request-1","method":"item/tool/call","params":{"threadId":"thread-1","turnId":"turn-1","callId":"call-1","tool":"masc_probe","arguments":{"marker":"from-codex"}}}|}
;;

let native_command_started =
  {|{"method":"item/started","params":{"threadId":"thread-1","turnId":"turn-1","startedAtMs":1,"item":{"type":"commandExecution","id":"native-command-1","command":"pwd","commandActions":[],"cwd":"/tmp","status":"inProgress"}}}|}
;;

let native_command_completed =
  {|{"method":"item/completed","params":{"threadId":"thread-1","turnId":"turn-1","completedAtMs":2,"item":{"type":"commandExecution","id":"native-command-1","command":"pwd","commandActions":[],"cwd":"/tmp","status":"completed","aggregatedOutput":"/tmp"}}}|}
;;

let test_dynamic_tool_callback ?(worker_pool = false) ?(content = "MASC_TOOL_RESULT")
    ?content_blocks ?(expected_writes = 1) ?(observer_raises = false) () =
  let response_writes = ref 0 in
  let owner = Domain.self () in
  let call_id = ref None in
  let arguments = ref `Null in
  let stream_events = ref [] in
  let tool : Runtime_codex_turn.dynamic_tool =
    { name = "masc_probe"
    ; description = "Return a deterministic fixture marker"
    ; input_schema =
        `Assoc
          [ "type", `String "object"
          ; "properties", `Assoc [ "marker", `Assoc [ "type", `String "string" ] ]
          ; "required", `List [ `String "marker" ]
          ]
    ; loading = Runtime_official_client_tool.On_demand
    ; result_bound = Runtime_official_client_tool.Unbounded
    ; execution_mode = (fun _ -> Agent_core.Tool_contract.Serial)
    ; call_effect = Agent_core.Tool.(Always Effect_possible)
    ; call =
        (fun ~call_id:id input ->
          check bool "tool callback remains on the protocol owner" true
            (Domain.self () = owner);
          call_id := Some id;
          arguments := input;
          { success = true; content; content_blocks; abort_turn = None;
            on_response_sent = Some (fun () ->
              incr response_writes;
              if observer_raises then invalid_arg "delivery fixture observer failure") })
    }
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
    (fun path ->
       match
         run_fixture
           ~worker_pool
           ~dynamic_tools:[ tool ]
           ~on_stream_event:(fun event ->
             (match event with
              | Runtime_codex_turn.Dynamic_tool_finished _ ->
                check int "settled worker has not written its buffered result" 0 !response_writes
              | _ -> ());
             stream_events := event :: !stream_events)
           path
       with
       | Error error -> fail (Runtime_codex_error.error_to_string error)
       | Ok result ->
         check int "only the exact projectable response records its complete write" expected_writes !response_writes;
         check int "measured tool calls" 1 result.dynamic_tool_calls;
         check (option string) "call id" (Some "call-1") !call_id;
         check string
           "arguments"
           {|{"marker":"from-codex"}|}
           (Yojson.Safe.to_string !arguments);
         let open Runtime_codex_turn in
         (match List.rev !stream_events with
          | [ Turn_started { turn_id = "turn-1"; model = "gpt-fixture" }
            ; Text_delta { item_id = Some "message-1"; delta = "MASC_" }
            ; Dynamic_tool_started
                { call_id = "call-1"; tool_name = "masc_probe"; arguments }
            ; Dynamic_tool_finished { call_id = "call-1" }
            ; Text_delta {item_id=Some "message-1"; delta="SUBSCRIPTION_OK"}
            ; Text_completed { item_id = Some "message-1"; source = Item_content }
            ; Turn_finished { text = "MASC_SUBSCRIPTION_OK" }
            ] ->
            check string
              "stream arguments"
              {|{"marker":"from-codex"}|}
              (Yojson.Safe.to_string arguments)
          | _ -> fail "Codex live stream events were not projected in wire order"))
;;

let captured_requests path =
  In_channel.with_open_bin path In_channel.input_all
  |> String.split_on_char '\n' |> List.filter (fun line -> line <> "")
  |> List.map Yojson.Safe.from_string
;;

let failed_http_terminal ~turn_id ~status =
  Printf.sprintf
    {|{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"%s","items":[],"status":"failed","error":{"message":"fixture terminal","codexErrorInfo":{"responseStreamDisconnected":{"httpStatusCode":%d}}}}}}|}
    turn_id status
;;

let native_mcp_call_started =
  {|{"method":"item/started","params":{"threadId":"thread-1","turnId":"turn-1","startedAtMs":1,"item":{"type":"mcpToolCall","id":"native-mcp-1","server":"fixture","tool":"probe","status":"inProgress"}}}|}
;;

let native_mcp_call_completed =
  {|{"method":"item/completed","params":{"threadId":"thread-1","turnId":"turn-1","completedAtMs":2,"item":{"type":"mcpToolCall","id":"native-mcp-1","server":"fixture","tool":"probe","status":"completed"}}}|}
;;

let codex_runtime_toml ~model cli_path =
  Printf.sprintf
    "[providers.codex]\n\
     protocol = \"codex-app-server\"\n\
     command = %S\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"codex\", model = %S }]\n\
     \n\
     [runtime.services.codex.models.%S]\n\
     max-context = 400000\n"
    cli_path
    model
    model
;;

let with_runtime_config ~model cli_path f =
  let path = Filename.temp_file "masc-codex-runtime-" ".toml" in
  let output = open_out_bin path in
  output_string output (codex_runtime_toml ~model cli_path);
  close_out output;
  Fun.protect ~finally:(fun () -> Sys.remove path) (fun () -> f path)
;;

let keeper_response_text (result : Runtime_agent.run_result) =
  result.response.content
  |> List.filter_map (function Llm_provider.Types.Text text -> Some text | _ -> None)
  |> String.concat ""
;;

let temp_workspace prefix =
  let path = Filename.temp_file prefix "" in
  Unix.unlink path;
  Unix.mkdir path 0o755;
  path
;;

let cleanup_tree root =
  try Fs_compat.remove_tree root with
  | _ -> ()
;;

let write_fixture_file path content =
  let output = open_out_bin path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr output)
    (fun () -> output_string output content)
;;

let fixture_tool ?descriptor ?(parameters = []) ~name ~description () =
  Agent_core.Tool.create
    ?descriptor
    ~name
    ~description
    ~parameters
    (fun _ -> Ok { Agent_core.Types.content = "fixture"; content_blocks = None; _meta = None })
;;

let production_keeper_meta ~base_path ~trace_id =
  let name = "codex-production-fixture" in
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
         [ "name", `String name
         ; "trace_id", `String trace_id
         ])
  with
  | Ok meta -> meta
  | Error detail -> fail ("production Keeper meta fixture failed: " ^ detail)
;;

(* The steps a turn walks, each a service and the model asked of it. An account
   here has the name of its service, so a step's runtime is the two joined. *)
type production_http_fixture =
  { candidates : (string * string) list
  ; respond : Yojson.Safe.t -> Cohttp.Code.status_code * string
  }

let first_http = "projection", "projection-http-fixture"

let codex_step = "codex", "gpt-fixture"

let projection_http_fixture requests =
  { candidates=[first_http;codex_step]
  ; respond=(fun _ ->
      incr requests;
      (* Empty HTTP completion is rejected before AfterTurn. *)
      `OK,
      {|{"id":"projection-a","model":"projection-http-fixture","choices":[{"index":0,"message":{"role":"assistant","content":""},"finish_reason":"stop"}]}|}) }

(* The sources of a turn's input and of its answer, which decide the history
   file each is written to ({!Keeper_context_core_history}). A direct turn
   writes both to the main file. A turn the Keeper started itself writes its
   answer to the internal file and does not write its wake cue. *)
let direct_history = Keeper_types_support.Direct_user, Keeper_types_support.Direct_assistant

(* Where the fixture's turns keep their sessions, one directory for a trace. *)
let production_fixture_session_base ~base_path = Filename.concat base_path "keeper-sessions"

let run_production_keeper_turn_as ?on_produced_checkpoint ?(with_turn = fun run -> run ()) ~keeper_turn_id
    ~history:(history_user_source, history_assistant_source)
    ~after_turn
    ~dynamic_context_for_tools
    ~http_fixture ~base_path ~trace_id
    ~user_message ~cli_path ~model ~turn_instructions () =
  Masc_test_deps.declare_fixture_keeper
    ~base_path ~sandbox_profile:None "codex-production-fixture";
  let runtime_snapshot = Runtime_config_commit.For_testing.snapshot () in
  (* The Keeper's Codex folder is made in the user config directory. *)
  Masc_test_deps.with_user_config_dir @@ fun _ ->
  Fun.protect
    ~finally:(fun () ->
      Keeper_tool_call_log.reset_for_testing ();
      Runtime_config_commit.For_testing.restore runtime_snapshot)
    (fun () ->
       with_runtime_config ~model cli_path (fun runtime_path ->
         Eio_main.run (fun env ->
                Eio.Switch.run (fun sw ->
                  Fs_compat.set_fs (Eio.Stdenv.fs env);
                  Eio_context.set_env env;
                  (match Runtime_agent_execution_runtime.initialize
                     ~sw ~domain_mgr:env#domain_mgr ~domain_count:1 with
                   | Ok () -> ()
                   | Error error ->
                     fail (Runtime_agent_execution_runtime.initialization_error_to_string error));
                  Eio_context.with_test_env
                    ~net:(Eio.Stdenv.net env)
                    ~clock:(Eio.Stdenv.clock env)
                    ~mono_clock:(Eio.Stdenv.mono_clock env)
                    ~sw
                    (fun () ->
                       let runtime_id = match http_fixture with
                         | None -> "main"
                         | Some fixture ->
                           let callback _connection _request body =
                             let request=Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all)
                               |> Yojson.Safe.from_string in
                             let status,body=fixture.respond request in
                             Cohttp_eio.Server.respond_string ~status ~body ()
                           in
                           let socket = Eio.Net.listen env#net ~sw ~backlog:1
                             (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0)) in
                           let port = match Eio.Net.listening_addr socket with
                             | `Tcp (_, port) -> port
                             | `Unix _ -> fail "expected loopback TCP socket" in
                           Eio.Fiber.fork_daemon ~sw (fun () ->
                             Cohttp_eio.Server.run socket
                               (Cohttp_eio.Server.make ~callback ()) ~on_error:raise);
                           let step (service, model) =
                             Printf.sprintf "{ service = %S, model = %S }" service model in
                           write_fixture_file runtime_path
                             (codex_runtime_toml ~model cli_path ^ Printf.sprintf {|
[providers.projection]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:%d"
[runtime.services.projection.models.projection-http-fixture]
max-context = 400000
tools-support = true
streaming = false
[runtime.services.projection.models.projection-last-fixture]
max-context = 400000
tools-support = true
streaming = false
[runtime.orders.projection_then_codex]
steps = [%s]
|} port (String.concat ", " (List.map step fixture.candidates)));
                           "projection_then_codex"
                       in
                       match Runtime.init_default ~config_path:runtime_path with
                       | Error error -> fail error
                       | Ok () ->
                         let config = Workspace.default_config base_path in
                         (* The call ledger is initialized by the server
                            bootstrap, which this fixture does not run; initialize it to
                            capture the fixture's actual tool receipts. *)
                         Keeper_tool_call_log.init ~base_path ();
                         let meta = production_keeper_meta ~base_path ~trace_id in
                         (match Keeper_meta_store.replace_snapshot config meta with
                          | Ok () -> ()
                          | Error detail -> fail detail);
                         (match Keeper_owner_registry.install_from_store ~sw
                            ~operation_runner:None config with
                          | Ok _ -> ()
                          | Error _ -> fail "production fixture Owner installation failed");
                         ignore
                           (Keeper_registry.For_testing.register
                              ~base_path
                              meta.name
                              meta);
                         Eio.Switch.on_release sw (fun () ->
                           Keeper_registry.For_testing.unregister
                             ~base_path
                             meta.name);
                         Masc_test_deps.with_publication_recovery_registry
                           ~sw
                           ~fs:(Eio.Stdenv.fs env)
                           ~registry_root:base_path
                           (fun publication_recovery_registry ->
                              let publication_recovery =
                                { Keeper_publication_recovery_availability.provider =
                                    Masc_test_deps.publication_recovery_provider
                                      publication_recovery_registry
                                ; keeper_name = meta.name
                                }
                              in
                              let run () = Keeper_agent_run.run_turn ~keeper_turn_id ~chat_writer:(Lazy.from_val Slack_turn_admission_laws.Not_slack)
                                ~release_post:(fun _ ~draft:_ -> Ok ())
                                ~history_user_source ~history_assistant_source
                                ?on_produced_checkpoint
                                ~approval_admission:Keeper_approval_origin.Unavailable
                                ~config
                                ~meta
                                ~publication_recovery
                                ~profile_defaults:
                                  Keeper_types_profile_defaults.empty_keeper_profile_defaults
                                ~turn_ctx_cell:
                                  (Keeper_tool_call_log.create_turn_ctx_cell ())
                                ~base_dir:(production_fixture_session_base ~base_path)
                                ~max_context:400_000
                                ~build_turn_prompt:
                                  (fun ~base_system_prompt:_ ~messages:_ ->
                                    { Keeper_agent_run.dynamic_context_for_tools
                                    ; dynamic_context =
                                        (match turn_instructions with
                                         | None -> ""
                                         | Some ti ->
                                           "--- Turn-specific instructions ---\n" ^ ti)
                                    })
                                ~user_message
                                ~speaker:(Keeper_turn_principal.Spoke (Person Owner))
                                ~opening:(Keeper_turn_opening.Message
                                  { person_caller = None; dashboard_sender = None })
                                ~resume:Keeper_turn_resume.Admitted_input
                                ~skill_snapshot:
                                  (Skill_catalog_snapshot.config_unreadable
                                     ~detail:"test fixture has no Skill publication")
                                ~tool_authority:
                                  (Keeper_turn_tool_authority.capture ~config
                                     ~keeper_name:meta.name
                                     ~snapshot:
                                       (Skill_catalog_snapshot.config_unreadable
                                          ~detail:"test fixture has no Skill publication"))
                                ~runtime_id
                                () in
                              let settlement = match Keeper_owner_registry.run_autonomous_turn
                                  ~base_path ~keeper_name:meta.name (fun () -> with_turn run) with
                                | Ok (`Ran settlement) -> settlement
                                | Ok (`Busy block) -> fail (Keeper_turn_slot.autonomous_block_to_string block)
                                | Ok `Interrupted -> fail "production fixture Owner child was interrupted"
                                | Error error -> fail (Keeper_owner_registry.command_error_to_string error) in
                              (* Read while the turn's runtime catalog is
                                 still the published one. *)
                              after_turn settlement;
                              settlement.Keeper_agent_run.result))))))
;;

let run_production_keeper_turn_with_projection ~after_turn
    ~dynamic_context_for_tools ~http_requests ~base_path ~trace_id
    ~user_message ~cli_path ~model ~turn_instructions =
  run_production_keeper_turn_as ~keeper_turn_id:1 ~history:direct_history
    ~after_turn ~dynamic_context_for_tools
    ~http_fixture:(Option.map projection_http_fixture http_requests)
    ~base_path ~trace_id ~user_message ~cli_path ~model ~turn_instructions ()
;;

let run_production_keeper_turn_with_predecessor ~http_requests ~base_path ~trace_id
    ~user_message ~cli_path ~model ~turn_instructions =
  run_production_keeper_turn_with_projection ~after_turn:ignore ~dynamic_context_for_tools:None
    ~http_requests ~base_path ~trace_id ~user_message ~cli_path ~model ~turn_instructions
;;

let run_production_keeper_turn ~base_path ~trace_id ~user_message ~cli_path ~model
    ~turn_instructions =
  run_production_keeper_turn_with_predecessor ~http_requests:None ~base_path
    ~trace_id ~user_message ~cli_path ~model ~turn_instructions
;;

(* [system_prompt] is what the production keeper path always supplies
   ([Keeper_agent_run]'s call passes the composed turn prompt), and
   [Keeper_official_client_host.prepare_turn] refuses a blank one: a blank
   composition would run the turn under Codex's built-in instructions with
   masc's tool surface attached (#33165). The sibling suites for the other two
   official clients name a fixture prompt the same way. *)
(* A session trace whose boundary store holds no completed turn: the
   official-client lanes read the turn boundary as atom 0, so the whole
   offered history is the carried range. This Keeper fixture always declares
   that history owner, including calls without an explicit test trace. *)
let fixture_trace_with_no_completed_turn = "fixture-trace-no-completed-turn"

let run_keeper_turn ?(tools = []) ?hooks ?context_injector ?model_input_projection
    ?runtime_manifest_context ?official_client_composed_context
    ?on_memory_capacity_refusal
    ?(initial_messages = []) ?base_path ?raw_trace_path ?session_id
    ?on_client_event ?on_event ?on_request_attribution ?(keeper_name = "codex-fixture")
    ?(walk_owner = Masc.Keeper_walk_owner.One_shot_walk) ?input_source ?on_checkpoint_prepared
    ?(system_prompt = "pre-dispatch fixture system prompt")
    ?(goal = "Reply with exactly MASC_SUBSCRIPTION_OK and do not use tools.") ~cli_path
    ~model ?accept () =
  let input_source =
    Option.value input_source
      ~default:(Masc.Keeper_request_source.Keeper_history
        { trace_id = Option.value session_id ~default:fixture_trace_with_no_completed_turn }) in
  let owns_base_path = Option.is_none base_path in
  let base_path =
    Option.value base_path ~default:(temp_workspace "masc-codex-session-")
  in
  Masc_test_deps.declare_fixture_keeper ~base_path ~sandbox_profile:None keeper_name;
  let runtime_snapshot = Runtime_config_commit.For_testing.snapshot () in
  (* The Keeper's Codex folder is made in the user config directory. *)
  Masc_test_deps.with_user_config_dir @@ fun _ ->
  Fun.protect
    ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore runtime_snapshot;
      if owns_base_path then cleanup_tree base_path)
    (fun () ->
       with_runtime_config ~model cli_path (fun runtime_path ->
         Eio_main.run (fun env ->
           Eio.Switch.run (fun sw ->
             Fs_compat.set_fs (Eio.Stdenv.fs env);
             Eio.Switch.on_release sw Fs_compat.clear_fs;
             Eio_context.set_env env;
             Eio_context.with_test_env
               ~net:(Eio.Stdenv.net env)
               ~clock:(Eio.Stdenv.clock env)
               ~mono_clock:(Eio.Stdenv.mono_clock env)
               ~sw
               (fun () ->
                  match Runtime.init_default ~config_path:runtime_path with
                  | Error error -> fail error
                  | Ok () ->
                    let raw_trace =
                      Option.map
                        (fun path ->
                           match
                             Agent_core.Raw_trace.create
                               ~session_id:"codex-fixture-session"
                               ~path
                               ()
                           with
                           | Ok sink -> sink
                           | Error error -> fail (Agent_core.Error.to_string error))
                        raw_trace_path
                    in
                    let context =
                      match tools with
                      | [] -> None
                      | _ :: _ -> Some (Agent_core.Context.create ())
                    in
                    Keeper_turn_driver.run_named ~input_source ~walk_owner ?on_checkpoint_prepared
                      ~runtime_id:"main"
                      ~keeper_name
                      ~base_path ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
                      ~goal
                      ~system_prompt
                      ~tools
                      ~agent_core_tools:tools
                      ~initial_messages
                      ?model_input_projection
                      ?runtime_manifest_context
                      ?official_client_composed_context
                      ?on_memory_capacity_refusal
                      ?accept
                      ?hooks
                      ?context_injector
                      ?context
                      ~raw_trace
                      ?on_client_event ?on_event
                      ?on_request_attribution
                      ~sw
                      ~net:(Eio.Stdenv.net env)
                      ()
                    |> Result.map (fun selected ->
                      selected.Keeper_turn_driver.run_result))))))
;;

(* A commentary item and the final answer after it: two agentMessage items,
   each under its own itemId. The final answer streams "완" and completes as
   "완료", so the end of the turn still owes "료". *)
let commentary_delta =
  {|{"method":"item/agentMessage/delta","params":{"threadId":"thread-1","turnId":"turn-1","itemId":"commentary-1","delta":"확인할게요."}}|}
;;

let commentary_completed =
  {|{"method":"item/completed","params":{"threadId":"thread-1","turnId":"turn-1","completedAtMs":1,"item":{"type":"agentMessage","id":"commentary-1","text":"확인할게요.","phase":"commentary"}}}|}
;;

let assert_production_keeper_result result =
  check string
    "production Keeper response"
    "MASC_SUBSCRIPTION_OK"
    result.Keeper_agent_run.response_text;
  check int "production Keeper turn count" 1 result.turn_count;
  check (option int) "production after-turn ordinal" (Some 1) result.final_agent_core_turn_ordinal;
  check bool "production measured observation" true
    (Option.is_some result.runtime_observation);
  check bool "official client does not fabricate AGENT_CORE checkpoint" true
    (Option.is_none result.history)
;;

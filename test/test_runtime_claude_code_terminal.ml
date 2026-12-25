open Alcotest
open Test_runtime_claude_code_fixture

let result_with_partial_usage =
  {|{"type":"result","subtype":"success","is_error":false,"session_id":"__SESSION__","uuid":"turn-usage-2","result":"MASC_CLAUDE_OK","api_error_status":null,"usage":{"output_tokens":789}}|}
;;

(* [dynamic_tool_bytes] measures what the tool declarations add to a request.
   The request-side check #27427 needs is a comparison against a declared
   window, and a size that silently ignores part of what it sends is what made
   the old system_and_user_bytes report 6,971 bytes for a turn the provider
   refused as full. Each field the request carries has to be in the sum. *)
let test_dynamic_tool_bytes_counts_every_field () =
  let tool =
    { Runtime_claude_turn.name = "ab"
    ; description = "cde"
    ; input_schema = `Assoc [ "f", `String "g" ]
    ; loading = Runtime_official_client_tool.On_demand
    ; result_bound = Runtime_official_client_tool.Unbounded
    ; execution_mode = (fun _ -> Agent_core.Tool_contract.Serial)
    ; call_effect = Agent_core.Tool.(Always Effect_possible)
    ; call =
        (fun ~call_id:_ _ ->
          { Runtime_claude_turn.success = true; content = ""; content_blocks = None; abort_turn = None; on_response_sent = None })
    }
  in
  let schema_bytes = String.length (Yojson.Safe.to_string tool.Runtime_claude_turn.input_schema) in
  check int "single tool sums name, description and schema"
    (2 + 3 + schema_bytes)
    (Runtime_claude_tool_calls.dynamic_tool_bytes [ tool ]);
  check int "empty list is zero" 0 (Runtime_claude_tool_calls.dynamic_tool_bytes []);
  check int "two tools sum"
    (2 * (2 + 3 + schema_bytes))
    (Runtime_claude_tool_calls.dynamic_tool_bytes [ tool; tool ])
;;

(* A tool whose declaration carries [_meta] sends those bytes too, so the
   surface size has to count them (#39471 review P3). *)
let test_dynamic_tool_bytes_counts_meta () =
  let tool loading result_bound =
    { Runtime_claude_turn.name = "ab"
    ; description = "cde"
    ; input_schema = `Assoc [ "f", `String "g" ]
    ; loading
    ; result_bound
    ; execution_mode = (fun _ -> Agent_core.Tool_contract.Serial)
    ; call_effect = Agent_core.Tool.(Always Effect_possible)
    ; call =
        (fun ~call_id:_ _ ->
          { Runtime_claude_turn.success = true; content = ""; content_blocks = None; abort_turn = None; on_response_sent = None })
    }
  in
  let bare = tool Runtime_official_client_tool.On_demand Runtime_official_client_tool.Unbounded in
  let declared =
    tool Runtime_official_client_tool.Upfront (Runtime_official_client_tool.Bounded_bytes 32768)
  in
  let meta_bytes =
    String.length
      (Yojson.Safe.to_string
         (`Assoc
            [ "anthropic/alwaysLoad", `Bool true
            ; "anthropic/maxResultSizeChars", `Int 32768
            ]))
  in
  check int "_meta bytes are added to a declared tool"
    (Runtime_claude_tool_calls.dynamic_tool_bytes [ bare ] + meta_bytes)
    (Runtime_claude_tool_calls.dynamic_tool_bytes [ declared ]);
  let spec_meta =
    match Runtime_claude_tool_calls.dynamic_tool_spec declared with
    | `Assoc fields -> List.assoc_opt "_meta" fields
    | _ -> None
  in
  check int "counted _meta is the one the declaration sends"
    meta_bytes
    (Option.fold ~none:0 ~some:(fun m -> String.length (Yojson.Safe.to_string m)) spec_meta)
;;

(* The turn log reports the [Upfront] share beside the total, because the total
   also counts the tools behind Claude Code's tool search. The share is sized
   by the same function as the total, so the two parts add up to it. *)
let test_upfront_tools_split_the_surface_bytes () =
  let tool name loading =
    { Runtime_claude_turn.name
    ; description = "cde"
    ; input_schema = `Assoc [ "f", `String "g" ]
    ; loading
    ; result_bound = Runtime_official_client_tool.Unbounded
    ; execution_mode = (fun _ -> Agent_core.Tool_contract.Serial)
    ; call_effect = Agent_core.Tool.(Always Effect_possible)
    ; call =
        (fun ~call_id:_ _ ->
          { Runtime_claude_turn.success = true; content = ""; content_blocks = None; abort_turn = None; on_response_sent = None })
    }
  in
  let first = tool "a" Runtime_official_client_tool.Upfront in
  let deferred = tool "bb" Runtime_official_client_tool.On_demand in
  let last = tool "ccc" Runtime_official_client_tool.Upfront in
  let tools = [ first; deferred; last ] in
  let upfront = Runtime_official_client_tool.upfront_tools tools in
  check (list string) "only Upfront tools, in order" [ "a"; "ccc" ]
    (List.map (fun (t : Runtime_claude_turn.dynamic_tool) -> t.name) upfront);
  check int "upfront and on-demand bytes add up to the total"
    (Runtime_claude_tool_calls.dynamic_tool_bytes tools)
    (Runtime_claude_tool_calls.dynamic_tool_bytes upfront
     + Runtime_claude_tool_calls.dynamic_tool_bytes [ deferred ]);
  check int "no tools gives no upfront tools" 0
    (List.length (Runtime_official_client_tool.upfront_tools []))
;;

(* A usage block the CLI shapes differently must not fail the turn: the text is
   the turn's product and the counts are an observation of it. An absent value
   after this lands means the CLI sent nothing usable, which is the measurement
   #27427 needs. *)
let test_partial_result_usage_does_not_fail_the_turn () =
  with_fixture [ Emit assistant; Emit result_with_partial_usage ] (fun path ->
    match run_fixture path with
    | Error error -> fail (Runtime_claude_error.error_to_string error)
    | Ok turn ->
      check string "text survives" "MASC_CLAUDE_OK" turn.text;
      check bool "partial usage yields none" true (Option.is_none turn.usage.turn_total))
;;

let rate_limit_rejected =
  {|{"type":"rate_limit_event","session_id":"__SESSION__","uuid":"limit-1","rate_limit_info":{"status":"rejected","rateLimitType":"seven_day","resetsAt":1786356000,"overageStatus":"rejected","overageDisabledReason":"org_level_disabled_until"}}|}
;;

let quota_result =
  {|{"type":"result","subtype":"success","is_error":true,"session_id":"__SESSION__","uuid":"turn-quota-1","result":"not inspected","api_error_status":429,"terminal_reason":"api_error"}|}
;;

let quota_result_with_success_flag =
  {|{"type":"result","subtype":"success","is_error":false,"session_id":"__SESSION__","uuid":"turn-quota-flag-1","result":"must not settle","api_error_status":null}|}
;;

let generic_400_result =
  {|{"type":"result","subtype":"success","is_error":true,"session_id":"__SESSION__","uuid":"turn-400-generic","result":"request rejected by the provider","api_error_status":400}|}
;;

let prompt_too_long_typed_result =
  {|{"type":"result","subtype":"success","is_error":true,"session_id":"__SESSION__","uuid":"turn-413-1","result":"Input is too long for requested model","api_error_status":413,"terminal_reason":"prompt_too_long"}|}
;;

let non_overflow_reason_result =
  {|{"type":"result","subtype":"success","is_error":true,"session_id":"__SESSION__","uuid":"turn-400-api-error","result":"request rejected by the provider","api_error_status":400,"terminal_reason":"api_error"}|}
;;

let statusless_generic_error_result =
  {|{"type":"result","subtype":"success","is_error":true,"session_id":"__SESSION__","uuid":"turn-nostatus-3","result":"stream closed before completion"}|}
;;

(* The reason a turn failed is carried in the error value, and the log call
   that ends [run_turn] passed only [error_kind] for every failure that did
   not stop at a host boundary. A turn that ran 184s before failing and one
   that failed at once both reached the operator as "kind=turn_failed"
   (2026-09-12 17:08:06 KST), so this pins the detail to the entry that is
   actually read rather than to the value that was already correct. *)
let test_turn_failure_reason_reaches_the_log () =
  let cursor =
    match Log.Ring.recent ~limit:1 () with
    | entry :: _ -> entry.Log.Ring.seq
    | [] -> -1
  in
  with_fixture [ Emit generic_400_result ] (fun path ->
    match run_fixture path with
    | Error (Runtime_claude_error.Turn_failed_with_observation _) -> ()
    | Error error -> fail (Runtime_claude_error.error_to_string error)
    | Ok _ -> fail "an unrelated 400 terminal was reported as completion");
  let failure_entries =
    Log.Ring.recent
      ~since_seq:cursor
      ~module_filter:"runtime_agent"
      ~order:`Oldest_first
      ()
    |> List.filter (fun (entry : Log.Ring.entry) ->
         Astring.String.is_infix
           ~affix:"Claude Code turn failed"
           entry.Log.Ring.message)
  in
  match failure_entries with
  | [] -> fail "a failed turn logged no failure entry"
  | entries ->
    check
      bool
      "the failure reason reaches the log entry"
      true
      (List.exists
         (fun (entry : Log.Ring.entry) ->
           Astring.String.is_infix
             ~affix:"request rejected by the provider"
             entry.Log.Ring.message)
         entries)
;;

let test_statusless_generic_error_remains_turn_failed () =
  with_fixture [ Emit statusless_generic_error_result ] (fun path ->
    match run_fixture path with
    | Error (Runtime_claude_error.Turn_failed_with_observation { detail; _ }) ->
      check
        bool
        "generic rejection reason survives"
        true
        (Astring.String.is_infix ~affix:"stream closed" detail)
    | Error error -> fail (Runtime_claude_error.error_to_string error)
    | Ok _ -> fail "a statusless generic error was reported as completion")
;;

(* CLI 2.1.228+ states the loop outcome as [terminal_reason]; a live forced
   overflow emitted "prompt_too_long" while the sentence and status took the
   413 shape. *)
let test_terminal_reason_prompt_too_long_is_typed () =
  with_fixture [ Emit prompt_too_long_typed_result ] (fun path ->
    match run_fixture path with
    | Error
        (Runtime_claude_error.Context_window_exceeded
          { message; tool_effect_attempted = false; response_emitted = false }) ->
      check
        bool
        "provider sentence survives into the typed failure"
        true
        (Astring.String.is_infix ~affix:"Input is too long" message)
    | Error error -> fail (Runtime_claude_error.error_to_string error)
    | Ok _ -> fail "a typed overflow terminal was reported as completion")
;;

(* Only three terminal_reason values name an overflow. Any other value the
   CLI states is its verdict too: the turn failed for that reason, and the
   reason stays on the failure line. *)
let test_non_overflow_terminal_reason_is_a_turn_failure () =
  with_fixture [ Emit non_overflow_reason_result ] (fun path ->
    match run_fixture path with
    | Error (Runtime_claude_error.Turn_failed_with_observation { detail; _ }) ->
      check
        bool
        "the stated reason stays on the failure line"
        true
        (Astring.String.is_infix ~affix:"reason=api_error" detail)
    | Error error -> fail (Runtime_claude_error.error_to_string error)
    | Ok _ -> fail "a failed terminal was reported as completion")
;;

(* The measured Claude Code 2.1.280 line
   (test/fixtures/claude-code-2.1.280-rate-limit-event.jsonl) with the fixture
   session, followed by one whose window cannot be read. The readable one is
   recorded for the account and reaches the host; the unreadable one is logged,
   and neither changes how the turn ends. *)
let rate_limit_with_windows =
  {|{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","resetsAt":1790187000,"rateLimitType":"five_hour","overageStatus":"rejected","overageDisabledReason":"org_level_disabled","isUsingOverage":false,"unifiedWindows":{"five_hour":{"utilization":0.67,"resetsAt":1790187000},"seven_day":{"utilization":0.44,"resetsAt":1790640000}}},"uuid":"30a86046-da90-41bd-a609-ef1641070ebd","session_id":"__SESSION__"}|}
;;

let rate_limit_with_unreadable_window =
  {|{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","unifiedWindows":{"five_hour":{"utilization":"67%"}}},"uuid":"limit-bad","session_id":"__SESSION__"}|}
;;

let test_usage_windows_are_reported_without_changing_the_turn () =
  let reports = ref [] in
  let on_stream_event = function
    | Runtime_claude_stream_event.Usage_windows_reported report -> reports := report :: !reports
    | Turn_started _ | Text_delta _ | Thinking_delta _ | Child_content_observed _ | Content_block_stopped _ | Dynamic_tool_started _ | Dynamic_tool_finished _
    | Native_tool_started _ | Native_tool_finished _ | Native_tool_progress _ | Native_task_observed _ | Provider_retry_observed _ | Conversation_compacted
    | Usage_reported _ | Turn_finished _ -> ()
  in
  with_fixture
    [ Emit rate_limit_with_windows
    ; Emit rate_limit_with_unreadable_window
    ; Emit assistant
    ; Emit result
    ]
    (fun path ->
       let account_home = "/tmp/claude-account-usage" in
       match run_fixture ~account_home ~on_stream_event path with
       | Error error -> fail (Runtime_claude_error.error_to_string error)
       | Ok turn ->
         check string "turn completes" "MASC_CLAUDE_OK" turn.text;
         (match
            Runtime_provider_usage_window.state
              ~scope:
                (Runtime_account_access.claude_quota_scope_of_location ~home:account_home
                   ~key_file:None)
          with
          | Reported ({ window = { kind = Five_hour; _ }; _ }, _) -> ()
          | Reported _ | Reported_no_windows _ | Not_reported_since_start ->
            fail "the account has no usage of its own turn");
         (match !reports with
          | [ { Runtime_provider_usage_window.source = Claude_code_rate_limit_event
              ; windows =
                  [ { kind = Five_hour; utilization = Fraction five; resets_at = Some 1790187000; _ }
                  ; { kind = Seven_day; utilization = Fraction seven; resets_at = Some 1790640000; _ }
                  ; { kind = Provider_label "overage credits"; utilization = Credit_retracted; _ }
                  ]
              }
            ] ->
            check (float 0.0) "five-hour utilization as reported" 0.67 five;
            check (float 0.0) "seven-day utilization as reported" 0.44 seven
          | reports ->
            failf "expected one readable usage report, got %d" (List.length reports)))
;;

(* Claude Code 2.1.296 reports the fate of a queued inbound command as a
   top-level `command_lifecycle` frame (schema: its SDK output types). The
   turn must end with its own result frame whether the frames arrive before
   admission or in the middle of the turn. *)
let command_lifecycle_frame state =
  Printf.sprintf
    {|{"type":"command_lifecycle","command_uuid":"cmd-1","state":"%s","uuid":"life-%s","session_id":"__SESSION__"}|}
    state state
;;

let test_command_lifecycle_frames_do_not_fail_the_turn () =
  with_fixture
    ~before_initialize_response:[ Emit (command_lifecycle_frame "queued") ]
    [ Emit (command_lifecycle_frame "started")
    ; Emit assistant
    ; Emit (command_lifecycle_frame "refused")
    ; Emit result
    ]
    (fun path ->
       match run_fixture path with
       | Error error -> fail (Runtime_claude_error.error_to_string error)
       | Ok turn -> check string "turn completes" "MASC_CLAUDE_OK" turn.text)
;;

(* A tag no dispatch arm decodes fails closed, before admission and inside the
   turn, and a tag this client does read but does not accept in that phase is
   reported under its own name. The details are compared whole: they come from
   the parsed frame kind, so a wrong round trip of any tag shows here. *)
let unknown_frame = {|{"type":"brand_new_frame","session_id":"__SESSION__"}|}

let expect_protocol_error ~stage ~detail = function
  | Error (Runtime_claude_error.Protocol_error { stage = actual_stage; detail = actual; _ }) ->
    check string "protocol error stage" stage actual_stage;
    check string "protocol error detail" detail actual
  | Error error -> fail (Runtime_claude_error.error_to_string error)
  | Ok _ -> fail "the frame was accepted"
;;

let test_unknown_frame_types_fail_closed_in_both_phases () =
  with_fixture
    ~before_initialize_response:[ Emit unknown_frame ]
    [ Emit assistant; Emit result ]
    (fun path ->
       expect_protocol_error
         ~stage:"initialize"
         ~detail:
           (Printf.sprintf "unexpected message type %S before control response" "brand_new_frame")
         (run_fixture path));
  with_fixture
    [ Emit unknown_frame; Emit assistant; Emit result ]
    (fun path ->
       expect_protocol_error
         ~stage:"turn"
         ~detail:(Printf.sprintf "unsupported stream message type %S" "brand_new_frame")
         (run_fixture path))
;;

let test_a_known_frame_out_of_phase_is_named_by_its_own_tag () =
  with_fixture
    ~before_initialize_response:[ Emit assistant ]
    [ Emit assistant; Emit result ]
    (fun path ->
       expect_protocol_error
         ~stage:"initialize"
         ~detail:(Printf.sprintf "unexpected message type %S before control response" "assistant")
         (run_fixture path))
;;

(* Claude Code can end its start-up with a result frame before it answers
   initialize. Fourteen turns of six Keepers ended that way on 2026-11-13,
   while another turn of the same lane read "Can't reach the API server" in
   its result (#51901). The frame is read as a turn's result is, so the
   failure keeps its status and sentence, and no turn input was sent. A
   successful result, or one of another session, is still not part of the
   start-up. *)
let startup_auth_failure_result =
  {|{"type":"result","subtype":"success","is_error":true,"session_id":"__SESSION__","uuid":"startup-auth-1","result":"Invalid API key · Please run /login","api_error_status":401,"terminal_reason":"api_error"}|}
;;

let startup_unreachable_api_result =
  {|{"type":"result","subtype":"success","is_error":true,"session_id":"__SESSION__","uuid":"startup-net-1","result":"API Error: Can't reach the API server — check your internet or DNS (ENOTFOUND)","api_error_status":null,"terminal_reason":"api_error"}|}
;;

let startup_result_of_another_session =
  {|{"type":"result","subtype":"success","is_error":true,"session_id":"another-session","uuid":"startup-other-1","result":"Invalid API key · Please run /login","api_error_status":401}|}
;;

(* Measured on Claude Code 2.1.332 (2026-11-27, #54540): a pre-initialize
   startup refusal on [--resume] runs before the CLI adopts the resumed session
   ID, so [session_id] is a freshly minted UUID and the message sits in
   [errors] with no [result] field. *)
let startup_org_config_unavailable_result =
  {|{"type":"result","subtype":"error_during_execution","duration_ms":0,"duration_api_ms":0,"is_error":true,"num_turns":0,"stop_reason":null,"session_id":"fresh-startup-uuid","total_cost_usd":0,"usage":{},"modelUsage":{},"permission_denials":[],"uuid":"startup-org-unavail-1","errors":["Claude Code couldn't load your organization's settings, which it requires before a session can start."],"startup_failure_reason":"org_config_required_unavailable","result_index":0}|}
;;

let startup_org_config_refused_result =
  {|{"type":"result","subtype":"error_during_execution","duration_ms":0,"duration_api_ms":0,"is_error":true,"num_turns":0,"stop_reason":null,"session_id":"fresh-startup-uuid","total_cost_usd":0,"usage":{},"modelUsage":{},"permission_denials":[],"uuid":"startup-org-refused-1","errors":["Anthropic refused organization settings for this sign-in."],"startup_failure_reason":"org_config_refused","result_index":0}|}
;;

let run_with_startup_frame ?session_mode frame =
  let prompt_sent = ref false in
  let outcome =
    with_fixture
      ~before_initialize_response:[ Emit frame ]
      [ Emit assistant; Emit result ]
      (fun path ->
         run_fixture ?session_mode ~on_prompt_sent:(fun () -> prompt_sent := true) path)
  in
  check bool "no turn input was sent" false !prompt_sent;
  outcome
;;

let test_a_startup_failure_result_keeps_its_typed_reason () =
  (match run_with_startup_frame startup_auth_failure_result with
   | Error
       (Runtime_claude_error.Turn_failed_with_observation
         { api_error_status = Some 401
         ; api_error_cause = None
         ; tool_effect_attempted = false
         ; response_emitted = false
         ; detail
         }) ->
     check bool "the login refusal survives" true
       (Astring.String.is_infix ~affix:"Invalid API key" detail)
   | Error error -> fail (Runtime_claude_error.error_to_string error)
   | Ok _ -> fail "a start-up failure was reported as completion");
  match run_with_startup_frame startup_unreachable_api_result with
  | Error
      (Runtime_claude_error.Turn_failed_with_observation
        { api_error_status = None
        ; api_error_cause = None
        ; tool_effect_attempted = false
        ; response_emitted = false
        ; detail
        }) ->
    check bool "the connection failure survives" true
      (Astring.String.is_infix ~affix:"ENOTFOUND" detail)
  | Error error -> fail (Runtime_claude_error.error_to_string error)
  | Ok _ -> fail "a start-up failure was reported as completion"
;;

let test_resume_startup_failure_preserves_reason_and_errors () =
  let resume = Runtime_claude_turn.Resume { session_id = "resumed-session-1" } in
  (match run_with_startup_frame ~session_mode:resume startup_org_config_unavailable_result with
   | Error
       (Runtime_claude_error.Startup_refused
          { reason = Runtime_claude_error.Org_config_required_unavailable
          ; api_error_status = None
          ; detail
          } as error) ->
     check bool "startup_refused prefix formatted" true
       (Astring.String.is_prefix
          ~affix:"Claude Code startup refused: "
          (Runtime_claude_error.error_to_string error));
     check bool "startup_failure field recorded" true
       (Astring.String.is_infix
          ~affix:"startup_failure=org_config_required_unavailable"
          detail);
     check bool "errors sentence preserved when result field is absent" true
       (Astring.String.is_infix
          ~affix:"couldn't load your organization's settings"
          detail)
   | Error error -> fail (Runtime_claude_error.error_to_string error)
   | Ok _ -> fail "a resumed start-up failure was reported as completion");
  (match run_with_startup_frame ~session_mode:resume startup_org_config_refused_result with
   | Error
       (Runtime_claude_error.Startup_refused
          { reason = Runtime_claude_error.Org_config_refused
          ; api_error_status = None
          ; detail
          }) ->
     check bool "org_config_refused reason recorded" true
       (Astring.String.is_infix ~affix:"startup_failure=org_config_refused" detail);
     check bool "refusal message preserved" true
       (Astring.String.is_infix ~affix:"refused organization settings" detail)
   | Error error -> fail (Runtime_claude_error.error_to_string error)
   | Ok _ -> fail "a resumed org_config_refused was reported as completion");
  (* Unknown startup_failure_reason values stay typed via [Other_startup_failure]. *)
  let startup_other_reason =
    {|{"type":"result","subtype":"error_during_execution","is_error":true,"session_id":"fresh-startup-uuid","uuid":"startup-cfg-1","errors":["Invalid settings.json"],"startup_failure_reason":"config_file_invalid"}|}
  in
  (match run_with_startup_frame ~session_mode:resume startup_other_reason with
   | Error
       (Runtime_claude_error.Startup_refused
          { reason = Runtime_claude_error.Other_startup_failure "config_file_invalid"
          ; api_error_status = None
          ; detail
          }) ->
     check bool "other startup_failure recorded" true
       (Astring.String.is_infix ~affix:"startup_failure=config_file_invalid" detail);
     check bool "other startup_failure message preserved" true
       (Astring.String.is_infix ~affix:"Invalid settings.json" detail)
   | Error error -> fail (Runtime_claude_error.error_to_string error)
   | Ok _ -> fail "a resumed Other_startup_failure was reported as completion");
  (* Pre-initialize startup refusals stay [Startup_refused] even if a frame
     also carries [api_error_status = 429] or [terminal_reason = "prompt_too_long"],
     so a foreign-session startup refusal never triggers quota cooldowns or
     context-overflow shrink retries. *)
  let startup_with_429 =
    {|{"type":"result","subtype":"error_during_execution","is_error":true,"session_id":"fresh-startup-uuid","uuid":"startup-429-1","api_error_status":429,"errors":["Org settings unavailable"],"startup_failure_reason":"org_config_required_unavailable"}|}
  in
  (match run_with_startup_frame ~session_mode:resume startup_with_429 with
   | Error
       (Runtime_claude_error.Startup_refused
          { reason = Runtime_claude_error.Org_config_required_unavailable
          ; api_error_status = Some 429
          ; detail = _
          }) -> ()
   | Error error -> fail ("expected Startup_refused, got: " ^ Runtime_claude_error.error_to_string error)
   | Ok _ -> fail "pre-initialize startup refusal with 429 completed");
  let startup_with_overflow =
    {|{"type":"result","subtype":"error_during_execution","is_error":true,"session_id":"fresh-startup-uuid","uuid":"startup-ovf-1","terminal_reason":"prompt_too_long","errors":["Org settings unavailable"],"startup_failure_reason":"org_config_required_unavailable"}|}
  in
  (match run_with_startup_frame ~session_mode:resume startup_with_overflow with
   | Error
       (Runtime_claude_error.Startup_refused
          { reason = Runtime_claude_error.Org_config_required_unavailable
          ; api_error_status = None
          ; detail = _
          }) -> ()
   | Error error -> fail ("expected Startup_refused, got: " ^ Runtime_claude_error.error_to_string error)
   | Ok _ -> fail "pre-initialize startup refusal with prompt_too_long completed");
  (* A regular error_during_execution frame with [errors] and no [result] also
     keeps its error sentence instead of dropping it, and post-initialize
     frames never produce [Startup_refused]. *)
  let turn_errors_only =
    {|{"type":"result","subtype":"error_during_execution","is_error":true,"session_id":"__SESSION__","uuid":"turn-err-1","errors":["first error","second error"],"startup_failure_reason":"org_config_required_unavailable"}|}
  in
  with_fixture [ Emit turn_errors_only ] (fun path ->
    match run_fixture path with
    | Error (Runtime_claude_error.Turn_failed_with_observation { detail; _ }) ->
      check bool "errors array joined into detail" true
        (Astring.String.is_infix ~affix:"first error; second error" detail);
      check bool "post-initialize startup_failure_reason omitted from detail" false
        (Astring.String.is_infix ~affix:"startup_failure=" detail)
    | Error error -> fail (Runtime_claude_error.error_to_string error)
    | Ok _ -> fail "errors-only failure completed")
;;

let test_a_startup_result_outside_the_protocol_fails_closed () =
  let resume = Runtime_claude_turn.Resume { session_id = "resumed-session-1" } in
  expect_protocol_error
    ~stage:"initialize"
    ~detail:(Printf.sprintf "unexpected message type %S before control response" "result")
    (run_with_startup_frame result);
  (match run_with_startup_frame startup_result_of_another_session with
   | Error (Runtime_claude_error.Protocol_error { stage; detail }) ->
     check string "protocol error stage" "result message" stage;
     check bool "mismatch names received and expected" true
       (Astring.String.is_prefix
          ~affix:{|session_id does not match the active Claude session (received="another-session" expected="|}
          detail)
   | Error error -> fail (Runtime_claude_error.error_to_string error)
   | Ok _ -> fail "foreign start-up result was accepted");
  (* Without [startup_failure_reason], a foreign [session_id] still fails closed
     on [Resume] too, and names both session IDs. *)
  expect_protocol_error
    ~stage:"result message"
    ~detail:
      {|session_id does not match the active Claude session (received="another-session" expected="resumed-session-1")|}
    (run_with_startup_frame ~session_mode:resume startup_result_of_another_session);
  (* Under [Start], [--session-id] is on argv, so a foreign [session_id] fails
     closed even when [startup_failure_reason] is present. *)
  (match run_with_startup_frame ~session_mode:Start startup_org_config_unavailable_result with
   | Error (Runtime_claude_error.Protocol_error { stage; detail }) ->
     check string "start mismatch stage" "result message" stage;
     check bool "start mismatch names received uuid" true
       (Astring.String.is_prefix
          ~affix:{|session_id does not match the active Claude session (received="fresh-startup-uuid" expected="|}
          detail)
   | Error error -> fail (Runtime_claude_error.error_to_string error)
   | Ok _ -> fail "Start launch accepted foreign startup_failure_reason session_id");
  (* A non-error frame on [Resume] never bypasses the session check, even if it
     stamps [startup_failure_reason]. *)
  let non_error_startup_result =
    {|{"type":"result","subtype":"success","is_error":false,"session_id":"fresh-startup-uuid","uuid":"startup-ok-1","result":"spoofed","startup_failure_reason":"org_config_required_unavailable"}|}
  in
  expect_protocol_error
    ~stage:"result message"
    ~detail:
      {|session_id does not match the active Claude session (received="fresh-startup-uuid" expected="resumed-session-1")|}
    (run_with_startup_frame ~session_mode:resume non_error_startup_result);
  (* An error frame with a subtype other than [error_during_execution] or a
     whitespace-only [startup_failure_reason] also fails closed on [Resume]. *)
  let wrong_subtype_startup_result =
    {|{"type":"result","subtype":"success","is_error":true,"session_id":"fresh-startup-uuid","uuid":"startup-sub-1","result":"spoofed","startup_failure_reason":"org_config_required_unavailable"}|}
  in
  expect_protocol_error
    ~stage:"result message"
    ~detail:
      {|session_id does not match the active Claude session (received="fresh-startup-uuid" expected="resumed-session-1")|}
    (run_with_startup_frame ~session_mode:resume wrong_subtype_startup_result);
  let blank_reason_startup_result =
    {|{"type":"result","subtype":"error_during_execution","is_error":true,"session_id":"fresh-startup-uuid","uuid":"startup-blank-1","errors":["blank"],"startup_failure_reason":"   "}|}
  in
  expect_protocol_error
    ~stage:"result message"
    ~detail:
      {|session_id does not match the active Claude session (received="fresh-startup-uuid" expected="resumed-session-1")|}
    (run_with_startup_frame ~session_mode:resume blank_reason_startup_result);
  (* After initialize completes, a foreign [session_id] fails closed even on
     [Resume] with [startup_failure_reason]. *)
  with_fixture [ Emit startup_org_config_unavailable_result ] (fun path ->
    expect_protocol_error
      ~stage:"result message"
      ~detail:
        {|session_id does not match the active Claude session (received="fresh-startup-uuid" expected="resumed-session-1")|}
      (run_fixture ~session_mode:resume path));
  (* Malformed [errors] and [startup_failure_reason] types fail closed in both
     pre-initialize and post-initialize phases. *)
  let bad_errors_frame =
    {|{"type":"result","subtype":"error_during_execution","is_error":true,"session_id":"__SESSION__","uuid":"bad-err-1","errors":"not-a-list"}|}
  in
  expect_protocol_error
    ~stage:"result message"
    ~detail:{|field "errors" must be a list of strings|}
    (run_with_startup_frame bad_errors_frame);
  let bad_errors_element_frame =
    {|{"type":"result","subtype":"error_during_execution","is_error":true,"session_id":"__SESSION__","uuid":"bad-err-elem-1","errors":["ok",123]}|}
  in
  expect_protocol_error
    ~stage:"result message"
    ~detail:{|field "errors" must be a list of strings|}
    (run_with_startup_frame bad_errors_element_frame);
  let bad_reason_frame =
    {|{"type":"result","subtype":"error_during_execution","is_error":true,"session_id":"__SESSION__","uuid":"bad-reason-1","startup_failure_reason":123}|}
  in
  expect_protocol_error
    ~stage:"result message"
    ~detail:{|field "startup_failure_reason" must be a string or null|}
    (run_with_startup_frame bad_reason_frame);
  with_fixture [ Emit bad_reason_frame ] (fun path ->
    expect_protocol_error
      ~stage:"result message"
      ~detail:{|field "startup_failure_reason" must be a string or null|}
      (run_fixture path))
;;

let test_quota_is_structurally_classified () =
  with_fixture [ Emit rate_limit_rejected; Emit quota_result ] (fun path ->
    match run_fixture path with
    | Error
        (Runtime_claude_error.Quota_blocked
          { api_error_status = Some 429
          ; block =
              Runtime_claude_turn.Quota_spent
                { resets_at = Some 1786356000
                ; windows = [ Runtime_claude_turn.Named_window "seven_day" ]
                }
          ; tool_effect_attempted = false
          ; response_emitted = false
          }) -> ()
    | Error error -> fail (Runtime_claude_error.error_to_string error)
    | Ok _ -> fail "typed quota rejection was reported as completion")
;;

let test_quota_after_native_tool_records_effect () =
  with_fixture
    [ Emit native_tool_assistant
    ; Emit native_tool_result
    ; Emit rate_limit_rejected
    ; Emit quota_result
    ]
    (fun path ->
      match run_fixture path with
      | Error
          (Runtime_claude_error.Quota_blocked
            { tool_effect_attempted = true; response_emitted = false; _ }) ->
        ()
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok _ -> fail "post-native-tool quota rejection was reported as completion")
;;

(* The quota refusal ends a turn that already ran a tool and paid for the
   model response that asked for it. The result frame carries that spend,
   and it is reported before the frame is judged a quota refusal. *)
let quota_result_with_usage =
  {|{"type":"result","subtype":"success","is_error":true,"session_id":"__SESSION__","uuid":"turn-quota-usage-1","result":"not inspected","api_error_status":429,"terminal_reason":"api_error","usage":{"input_tokens":5000,"output_tokens":30,"cache_read_input_tokens":4000}}|}
;;

let test_quota_refusal_still_reports_the_turns_spend () =
  let reported = ref [] in
  let on_stream_event = function
    | Runtime_claude_stream_event.Usage_reported { turn_id; model; usage; _ } ->
      reported :=
        (turn_id, model, usage.input_tokens, usage.output_tokens, usage.cache_read_input_tokens)
        :: !reported
    | Turn_started _ | Text_delta _ | Thinking_delta _ | Child_content_observed _ | Content_block_stopped _ | Dynamic_tool_started _ | Dynamic_tool_finished _
    | Native_tool_started _ | Native_tool_finished _ | Native_tool_progress _ | Native_task_observed _ | Usage_windows_reported _
    | Provider_retry_observed _ | Conversation_compacted | Turn_finished _ -> ()
  in
  with_fixture
    [ Emit parent_tool_assistant
    ; Emit child_tool_assistant
    ; Emit child_tool_result
    ; Emit rate_limit_rejected
    ; Emit quota_result_with_usage
    ]
    (fun path ->
      (match run_fixture ~on_stream_event path with
       | Error (Runtime_claude_error.Quota_blocked {tool_effect_attempted=true; _}) -> ()
       | Error error -> fail (Runtime_claude_error.error_to_string error)
       | Ok _ -> fail "quota refusal was reported as completion");
      match !reported with
      | [ ("turn-quota-usage-1", "claude-fixture", 5000, 30, 4000) ] -> ()
      | reports ->
        failf "expected the result frame's usage reported once, got %d reports"
          (List.length reports))
;;

let quota_result_with_zero_usage =
  {|{"type":"result","subtype":"success","is_error":true,"session_id":"__SESSION__","uuid":"turn-quota-zero-usage-1","result":"not inspected","api_error_status":429,"terminal_reason":"api_error","usage":{"input_tokens":0,"output_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}|}
;;

(* A refusal before any model response has no model to attribute a spend
   to, so nothing is reported; non-zero usage is still warned, while an
   all-zero pre-model refusal logs no spurious unattributed-usage warning. *)
let test_quota_refusal_before_any_response_reports_no_spend () =
  let latest_seq () =
    match Log.Ring.recent ~limit:1 () with
    | entry :: _ -> entry.Log.Ring.seq
    | [] -> -1
  in
  let has_unattributed_warn since_seq turn_id =
    Log.Ring.recent ~limit:Log.Ring.capacity ~since_seq ()
    |> List.exists (fun (entry : Log.Ring.entry) ->
      String_util.contains_substring entry.message turn_id
      && String_util.contains_substring entry.message "with no measured model response")
  in
  let reported = ref 0 in
  let on_stream_event = function
    | Runtime_claude_stream_event.Usage_reported _ -> incr reported
    | Turn_started _ | Text_delta _ | Thinking_delta _ | Child_content_observed _ | Content_block_stopped _ | Dynamic_tool_started _ | Dynamic_tool_finished _
    | Native_tool_started _ | Native_tool_finished _ | Native_tool_progress _ | Native_task_observed _ | Usage_windows_reported _
    | Provider_retry_observed _ | Conversation_compacted | Turn_finished _ -> ()
  in
  let before_nonzero = latest_seq () in
  with_fixture [ Emit rate_limit_rejected; Emit quota_result_with_usage ] (fun path ->
    (match run_fixture ~on_stream_event path with
     | Error (Runtime_claude_error.Quota_blocked _) -> ()
     | Error error -> fail (Runtime_claude_error.error_to_string error)
     | Ok _ -> fail "quota refusal was reported as completion");
    check int "no usage report without a model response" 0 !reported;
    check bool "non-zero usage without a model response still logs a warning" true
      (has_unattributed_warn before_nonzero "turn-quota-usage-1"));
  let before_zero = latest_seq () in
  with_fixture [ Emit rate_limit_rejected; Emit quota_result_with_zero_usage ] (fun path ->
    (match run_fixture ~on_stream_event path with
     | Error (Runtime_claude_error.Quota_blocked _) -> ()
     | Error error -> fail (Runtime_claude_error.error_to_string error)
     | Ok _ -> fail "zero-usage quota refusal was reported as completion");
    check int "no usage report for zero-usage refusal" 0 !reported;
    check bool "all-zero pre-model refusal does not log unattributed-usage warning" false
      (has_unattributed_warn before_zero "turn-quota-zero-usage-1"))
;;

(* A result frame naming another session is a protocol error, and what it
   carries is not this turn's spend: nothing is reported. *)
let test_result_of_another_session_reports_no_spend () =
  let reported = ref 0 in
  let on_stream_event = function
    | Runtime_claude_stream_event.Usage_reported _ -> incr reported
    | Turn_started _ | Text_delta _ | Thinking_delta _ | Child_content_observed _ | Content_block_stopped _ | Dynamic_tool_started _ | Dynamic_tool_finished _
    | Native_tool_started _ | Native_tool_finished _ | Native_tool_progress _ | Native_task_observed _ | Usage_windows_reported _
    | Provider_retry_observed _ | Conversation_compacted | Turn_finished _ -> ()
  in
  with_fixture
    [ Emit native_tool_assistant
    ; Emit native_tool_result
    ; Emit
        {|{"type":"result","subtype":"success","is_error":false,"session_id":"another-session","uuid":"turn-foreign-1","result":"MASC_CLAUDE_OK","api_error_status":null,"usage":{"input_tokens":700,"output_tokens":9}}|}
    ]
    (fun path ->
      (match run_fixture ~on_stream_event path with
       | Error (Runtime_claude_error.Protocol_error _) -> ()
       | Error error -> fail (Runtime_claude_error.error_to_string error)
       | Ok _ -> fail "a foreign result completed the turn");
      check int "no usage report for another session's frame" 0 !reported)
;;

let test_rejected_rate_limit_overrides_success_flag () =
  with_fixture [ Emit rate_limit_rejected; Emit quota_result_with_success_flag ] (fun path ->
    match run_fixture path with
    | Error
        (Runtime_claude_error.Quota_blocked
          { api_error_status = None
          ; block = Runtime_claude_turn.Quota_spent _
          ; tool_effect_attempted = false
          ; response_emitted = false
          }) -> ()
    | Error error -> fail (Runtime_claude_error.error_to_string error)
    | Ok _ -> fail "typed quota rejection was overridden by is_error=false")
;;

(* Each rate-limit window counts by the last event the turn saw for it. An
   event with no [window] names no rateLimitType. *)
let rate_limit_event ~uuid ~status ?window ?resets_at () =
  Yojson.Safe.to_string
    (`Assoc
       [ "type", `String "rate_limit_event"
       ; "session_id", `String "__SESSION__"
       ; "uuid", `String uuid
       ; ( "rate_limit_info"
         , `Assoc
             ([ "status", `String status ]
              @ (match window with
                 | None -> []
                 | Some window -> [ "rateLimitType", `String window ])
              @
              match resets_at with
              | None -> []
              | Some at -> [ "resetsAt", `Int at ]) )
       ])
;;

let window_event ~uuid ~status ~window ?resets_at () =
  rate_limit_event ~uuid ~status ~window ?resets_at ()
;;

let named = List.map (fun name -> Runtime_claude_turn.Named_window name)

let quota_block =
  Alcotest.testable
    (fun ppf -> function
       | Runtime_claude_turn.Quota_spent { resets_at; windows } ->
         Format.fprintf ppf "spent %s until %s"
           (Runtime_claude_turn.quota_windows_label windows)
           (Option.fold ~none:"unknown" ~some:string_of_int resets_at)
       | Runtime_claude_turn.Rate_throttled -> Format.pp_print_string ppf "throttled")
    ( = )
;;

let block_after events =
  with_fixture (List.map (fun event -> Emit event) events @ [ Emit quota_result ]) (fun path ->
    match run_fixture path with
    | Error (Runtime_claude_error.Quota_blocked { block; _ }) -> block
    | Error error -> fail (Runtime_claude_error.error_to_string error)
    | Ok _ -> fail "a 429 completed the turn")
;;

let five_hour_reset = 1786356000

let seven_day_reset = 1786960800

(* An allowed event's reset is when a still-open window ends. It is set after
   every rejected reset here, so a reading that counted it would move the
   reopening time and fail the check. *)
let allowed_window_reset = seven_day_reset + 86_400

let test_a_window_is_spent_only_while_its_last_event_is_rejected () =
  let rejected window resets_at =
    window_event ~uuid:("rejected-" ^ window) ~status:"rejected" ~window ~resets_at ()
  in
  let allowed window =
    window_event ~uuid:("allowed-" ^ window) ~status:"allowed" ~window
      ~resets_at:allowed_window_reset ()
  in
  check quota_block "a 429 with no event is a throttle" Runtime_claude_turn.Rate_throttled
    (block_after []);
  check quota_block "a window rejected and then allowed again is not spent"
    Runtime_claude_turn.Rate_throttled
    (block_after [ rejected "five_hour" five_hour_reset; allowed "five_hour" ]);
  check quota_block "an allowed event of another window does not hide a rejected one"
    (Runtime_claude_turn.Quota_spent
       { resets_at = Some seven_day_reset; windows = named [ "seven_day" ] })
    (block_after [ rejected "seven_day" seven_day_reset; allowed "five_hour" ]);
  List.iter
    (fun (label, events) ->
       check quota_block label
         (Runtime_claude_turn.Quota_spent
            { resets_at = Some seven_day_reset; windows = named [ "five_hour"; "seven_day" ] })
         (block_after events))
    [ ( "two rejected windows reopen at the later reset"
      , [ rejected "seven_day" seven_day_reset; rejected "five_hour" five_hour_reset ] )
    ; ( "the later reset wins in either order"
      , [ rejected "five_hour" five_hour_reset; rejected "seven_day" seven_day_reset ] )
    ];
  let rejected_without_reset window =
    window_event ~uuid:("rejected-" ^ window) ~status:"rejected" ~window ()
  in
  List.iter
    (fun (label, events) ->
       check quota_block label
         (Runtime_claude_turn.Quota_spent
            { resets_at = None; windows = named [ "five_hour"; "seven_day" ] })
         (block_after events))
    [ ( "a rejected window with no reset leaves the time unknown"
      , [ rejected "five_hour" five_hour_reset; rejected_without_reset "seven_day" ] )
    ; ( "a millisecond timestamp is outside the representable Unix seconds range"
      , [ rejected "seven_day" (seven_day_reset * 1000); rejected "five_hour" five_hour_reset ] )
    ; ( "the unknown time holds when the window with no reset came first"
      , [ rejected_without_reset "seven_day"; rejected "five_hour" five_hour_reset ] )
    ];
  let unnamed ~uuid ~status =
    rate_limit_event ~uuid ~status ~resets_at:five_hour_reset ()
  in
  check quota_block "events without a type speak for one window"
    Runtime_claude_turn.Rate_throttled
    (block_after
       [ unnamed ~uuid:"unnamed-rejected" ~status:"rejected"
       ; unnamed ~uuid:"unnamed-allowed" ~status:"allowed"
       ]);
  check quota_block "a rejected window with no type is listed after the named ones"
    (Runtime_claude_turn.Quota_spent
       { resets_at = Some seven_day_reset
       ; windows = named [ "seven_day" ] @ [ Runtime_claude_turn.Unnamed_window ]
       })
    (block_after
       [ unnamed ~uuid:"unnamed-rejected" ~status:"rejected"
       ; rejected "seven_day" seven_day_reset
       ]);
  check string "the label joins the windows the operator reads"
    "seven_day+unnamed"
    (Runtime_claude_turn.quota_windows_label
       (named [ "seven_day" ] @ [ Runtime_claude_turn.Unnamed_window ]))
;;

(* A window still rejected from earlier in the turn does not decide a turn
   whose last event allowed it: the result frame does. A last event that
   rejected decides it, whatever the frame says. *)
let test_the_result_frame_decides_a_turn_its_last_event_allowed () =
  let earlier_rejection =
    [ Emit
        (window_event ~uuid:"rejected-seven_day" ~status:"rejected" ~window:"seven_day"
           ~resets_at:seven_day_reset ())
    ; Emit
        (window_event ~uuid:"allowed-five_hour" ~status:"allowed" ~window:"five_hour"
           ~resets_at:allowed_window_reset ())
    ]
  in
  with_fixture (earlier_rejection @ [ Emit assistant; Emit result ]) (fun path ->
    match run_fixture path with
    | Ok turn -> check string "the answer is kept" "MASC_CLAUDE_OK" turn.text
    | Error error -> fail (Runtime_claude_error.error_to_string error));
  with_fixture
    [ Emit
        (window_event ~uuid:"rejected-seven_day" ~status:"rejected" ~window:"seven_day"
           ~resets_at:seven_day_reset ())
    ; Emit
        (window_event ~uuid:"warning-five_hour" ~status:"allowed_warning" ~window:"five_hour"
           ~resets_at:allowed_window_reset ())
    ; Emit assistant
    ; Emit result
    ]
    (fun path ->
       match run_fixture path with
       | Ok turn -> check string "a warning last event keeps the answer" "MASC_CLAUDE_OK" turn.text
       | Error error -> fail (Runtime_claude_error.error_to_string error));
  with_fixture (earlier_rejection @ [ Emit prompt_too_long_typed_result ]) (fun path ->
    match run_fixture path with
    | Error (Runtime_claude_error.Context_window_exceeded _) -> ()
    | Error error -> fail (Runtime_claude_error.error_to_string error)
    | Ok _ -> fail "an overflow completed the turn");
  with_fixture
    [ Emit
        (window_event ~uuid:"allowed-five_hour" ~status:"allowed" ~window:"five_hour"
           ~resets_at:allowed_window_reset ())
    ; Emit
        (window_event ~uuid:"rejected-seven_day" ~status:"rejected" ~window:"seven_day"
           ~resets_at:seven_day_reset ())
    ; Emit quota_result_with_success_flag
    ]
    (fun path ->
       match run_fixture path with
       | Error
           (Runtime_claude_error.Quota_blocked
             { block = Runtime_claude_turn.Quota_spent { resets_at; windows }; _ }) ->
         check string "the last event's window is spent" "seven_day"
           (Runtime_claude_turn.quota_windows_label windows);
         check (option int) "it reopens at its own reset, not the allowed window's"
           (Some seven_day_reset) resets_at
       | Error error -> fail (Runtime_claude_error.error_to_string error)
       | Ok _ -> fail "a rejected last event completed the turn")
;;

let test_a_withdrawn_control_request_does_not_fail_the_turn () =
  let call_count = ref 0 in
  with_fixture
    ~before_initialize_response:
      [ Emit_and_read mcp_initialize
      ; Emit_and_read mcp_initialized_notification
      ; Emit (control_cancel_request "mcp-init-1")
      ]
    [ Emit_and_read mcp_call
    ; Emit (control_cancel_request "mcp-call-1")
    ; Emit assistant
    ; Emit result
    ]
    (fun path ->
       match run_fixture ~dynamic_tools:[ probe_tool call_count ] path with
       | Error error -> fail (Runtime_claude_error.error_to_string error)
       | Ok turn ->
         check string "turn completes" "MASC_CLAUDE_OK" turn.text;
         check int "withdrawn tool call ran once" 1 !call_count)
;;

let test_a_withdrawal_without_its_request_id_fails_closed () =
  with_fixture
    [ Emit {|{"type":"control_cancel_request"}|}; Emit assistant; Emit result ]
    (fun path ->
       expect_protocol_error
         ~stage:"control cancel request"
         ~detail:(Printf.sprintf "missing field %S" "request_id")
         (run_fixture path))
;;

(* Producer contract measured in Claude Code 2.1.263: Yct emits the
   optional envelope boolean from isApiErrorMessage, outside message. *)
let api_error_assistant =
  {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"assistant-api-error-1","is_api_error_message":true,"message":{"role":"assistant","model":"<synthetic>","content":[{"type":"text","text":"You've hit your limit"}]}}|}
;;

let api_error_with_native_tool =
  {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"assistant-api-error-native-1","is_api_error_message":true,"message":{"role":"assistant","model":"<synthetic>","content":[{"type":"text","text":"You've hit your limit"},{"type":"tool_use","id":"native-call-1","name":"Read","input":{}}]}}|}
;;

let api_error_with_mcp_tool =
  {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"assistant-api-error-mcp-1","is_api_error_message":true,"message":{"role":"assistant","model":"<synthetic>","content":[{"type":"text","text":"You've hit your limit"},{"type":"tool_use","id":"mcp-observation-1","name":"mcp__masc__masc_probe","input":{}}]}}|}
;;

let check_quota_observation ~tool_effect_attempted ~response_emitted = function
  | Error
      (Runtime_claude_error.Quota_blocked
         { api_error_status = Some 429
         ; block =
             Quota_spent
               { resets_at = Some 1786356000; windows = [ Named_window "seven_day" ] }
         ; tool_effect_attempted = actual_effect
         ; response_emitted = actual_response
         }) ->
    check bool "tool effect" tool_effect_attempted actual_effect;
    check bool "response emitted" response_emitted actual_response
  | Error error -> fail (Runtime_claude_error.error_to_string error)
  | Ok _ -> fail "quota rejection completed the turn"
;;

(* [rate_limit_rejected] carries [overageStatus = "rejected"], so the client
   reads it as one usage report that retracts the held overage row
   ([Runtime_provider_usage_window.decode_claude_rate_limit_event], #56386).
   The Keeper books that report as quota and never as reply text, so the
   cases below expect it exactly once, where the frame arrives, after the
   response events they pin. *)
let is_overage_retraction (report : Runtime_provider_usage_window.report) =
  match report with
  | { Runtime_provider_usage_window.source = Claude_code_rate_limit_event
    ; windows =
        [ { kind = Provider_label "overage credits"; utilization = Credit_retracted; _ } ]
    } -> true
  | _ -> false
;;

let test_api_diagnostic_quota_keeps_failover_safe () =
  let events = ref [] in
  with_fixture
    [ Emit api_error_assistant; Emit rate_limit_rejected; Emit quota_result ]
    (fun path ->
       run_fixture ~on_stream_event:(fun event -> events := event :: !events) path
       |> check_quota_observation ~tool_effect_attempted:false ~response_emitted:false;
       match List.rev !events with
       | [ Usage_windows_reported report ] when is_overage_retraction report -> ()
       | _ -> fail "diagnostic starts no response stream")
;;

let test_child_body_is_not_root_response_evidence () =
  let child =
    {|{"type":"assistant","parent_tool_use_id":"parent-agent","session_id":"__SESSION__","uuid":"child-evidence","message":{"role":"assistant","model":"child-model","content":[{"type":"text","text":"CHILD_ONLY"},{"type":"thinking","thinking":"CHILD_REASONING"}]}}|} in
  let events = ref [] in
  with_fixture [Emit empty_assistant; Emit child; Emit rate_limit_rejected; Emit quota_result]
    (fun path ->
      run_fixture ~on_stream_event:(fun event -> events := event :: !events) path
      |> check_quota_observation ~tool_effect_attempted:false ~response_emitted:false;
      check int "child bodies retain absent message id" 2
        (List.length (List.filter (function
          | Runtime_claude_stream_event.Child_content_observed {message_id=None; _} -> true
          | _ -> false) !events));
      check bool "child reasoning/text cannot become root evidence" true
        (List.for_all (function
          | Runtime_claude_stream_event.Text_delta _ | Thinking_delta _ -> false
          | _ -> true) !events))
;;

(* Partial frames as Claude Code sends them when the client forwards child
   text: same root session, stamped with the child's parent tool call. *)
let scoped_partial ~parent event =
  Yojson.Safe.to_string (`Assoc ["type", `String "stream_event";
    "parent_tool_use_id", parent; "session_id", `String "__SESSION__"; "event", event])

let partial_start message = `Assoc ["type", `String "message_start";
  "message", `Assoc ["id", `String message; "model", `String "claude-fixture"]]

let partial_block index kind = `Assoc ["type", `String "content_block_start"; "index", `Int index;
  "content_block", `Assoc ["type", `String kind; kind, `String ""]]

let partial_piece index kind text = `Assoc ["type", `String "content_block_delta";
  "index", `Int index; "delta", `Assoc ["type", `String (kind ^ "_delta"); kind, `String text]]

let partial_stop index = `Assoc ["type", `String "content_block_stop"; "index", `Int index]

let child_partial_frames =
  let child = scoped_partial ~parent:(`String "parent-agent") in
  [child (partial_start "child-partial-message"); child (partial_block 0 "thinking");
   child (partial_piece 0 "thinking" "CHILD_REASONING"); child (partial_stop 0);
   child (partial_block 1 "text"); child (partial_piece 1 "text" "CHILD_ONLY");
   child (partial_stop 1)]

let test_child_partial_frames_are_not_root_response_evidence () =
  let events = ref [] in
  with_fixture
    (List.map (fun frame -> Emit frame) child_partial_frames
     @ [Emit rate_limit_rejected; Emit quota_result])
    (fun path ->
      run_fixture ~on_stream_event:(fun event -> events := event :: !events) path
      |> check_quota_observation ~tool_effect_attempted:false ~response_emitted:false;
      check bool "child partial body publishes no root stream event" true
        (List.for_all (function
          | Runtime_claude_stream_event.Turn_started _ | Text_delta _ | Thinking_delta _
          | Content_block_stopped _ -> false
          | _ -> true) !events))
;;

let test_child_partial_frames_leave_root_stream_intact () =
  let root = scoped_partial ~parent:`Null in
  let child_complete =
    {|{"type":"assistant","parent_tool_use_id":"parent-agent","session_id":"__SESSION__","uuid":"child-partial-complete","message":{"id":"child-partial-message","role":"assistant","model":"child-model","content":[{"type":"text","text":"CHILD_ONLY"}]}}|} in
  let root_complete =
    {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"root-partial-complete","message":{"id":"root-partial-message","role":"assistant","model":"claude-fixture","content":[{"type":"text","text":"MASC_CLAUDE_OK"}]}}|} in
  let events = ref [] in
  (* The child stream opens between the root block's start and its text. *)
  let frames = [root (partial_start "root-partial-message"); root (partial_block 0 "text")]
    @ child_partial_frames
    @ [root (partial_piece 0 "text" "MASC_CLAUDE_OK"); root (partial_stop 0);
       child_complete; root_complete; result] in
  with_fixture (List.map (fun frame -> Emit frame) frames) (fun path ->
    (match run_fixture ~on_stream_event:(fun event -> events := event :: !events) path with
     | Ok turn -> check string "root reply is the root text" "MASC_CLAUDE_OK" turn.text
     | Error error -> fail (Runtime_claude_error.error_to_string error));
    let events = List.rev !events in
    check (list string) "root stream carries only root text" ["MASC_CLAUDE_OK"]
      (List.filter_map (function
        | Runtime_claude_stream_event.Text_delta {text; _} | Thinking_delta {text; _} -> Some text
        | _ -> None) events);
    check (list (pair string string)) "child body is published once, from its complete envelope"
      ["parent-agent", "CHILD_ONLY"]
      (List.filter_map (function
        | Runtime_claude_stream_event.Child_content_observed {parent_tool_use_id; text; _} ->
            Some (parent_tool_use_id, text)
        | _ -> None) events))
;;

let test_partial_frame_parent_must_be_null_or_nonblank () =
  with_fixture
    [Emit (scoped_partial ~parent:(`String " ") (partial_start "blank-parent")); Emit result]
    (fun path -> match run_fixture path with
      | Error (Runtime_claude_error.Protocol_error {stage="partial stream event"; _}) -> ()
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok _ -> fail "a blank partial parent was read as root")
;;

let test_child_diagnostic_body_is_excluded_but_tools_survive () =
  let child_diagnostic = match Yojson.Safe.from_string child_body_assistant with
    | `Assoc fields -> Yojson.Safe.to_string
        (`Assoc (("is_api_error_message", `Bool true) :: fields))
    | _ -> fail "child fixture is not an object" in
  let terminal =
    {|{"type":"result","subtype":"success","is_error":false,"session_id":"__SESSION__","uuid":"child-diagnostic-terminal","result":""}|} in
  let events = ref [] in
  with_fixture [Emit parent_tool_assistant; Emit child_diagnostic;
    Emit child_tool_result; Emit terminal]
    (fun path ->
      (match run_fixture ~on_stream_event:(fun event -> events := event :: !events) path with
       | Ok turn -> check string "diagnostic cannot supply root reply" "" turn.text
       | Error error -> fail (Runtime_claude_error.error_to_string error));
      check bool "diagnostic body cannot publish child or root content" true
        (List.for_all (function
          | Runtime_claude_stream_event.Child_content_observed _ | Text_delta _ | Thinking_delta _ -> false
          | _ -> true) !events);
      check bool "child diagnostic native start still observed" true
        (List.exists (function Runtime_claude_stream_event.Native_tool_started
          {identity=Some (Runtime_native_tools.Call_id "child-read"); _} -> true
          | _ -> false) !events);
      check bool "child diagnostic native completion still observed" true
        (List.exists (function Runtime_claude_stream_event.Native_tool_finished
          {observation={identity=Some (Runtime_native_tools.Call_id "child-read"); _}; _} -> true
          | _ -> false) !events))
;;

let test_api_diagnostic_preserves_prior_text () =
  let events = ref [] in
  with_fixture
    [ Emit assistant
    ; Emit api_error_assistant
    ; Emit rate_limit_rejected
    ; Emit quota_result
    ]
    (fun path ->
       run_fixture ~on_stream_event:(fun event -> events := event :: !events) path
       |> check_quota_observation ~tool_effect_attempted:false ~response_emitted:true;
       match List.rev !events with
       | [ Turn_started { model = "claude-fixture"; _ }
         ; Text_delta { message_id = None; text = "MASC_CLAUDE_OK"; _ }
         ; Content_block_stopped {channel=Text_content; _}
         ; Usage_windows_reported report
         ] when is_overage_retraction report ->
         ()
       | _ -> fail "diagnostic changed the real response stream")
;;

let test_api_diagnostic_preserves_native_effects () =
  List.iter
    (fun (frames, expected_stream_starts) ->
       let events = ref [] in
       with_fixture
         (frames @ [ Emit rate_limit_rejected; Emit quota_result ])
         (fun path ->
            run_fixture ~on_stream_event:(fun event -> events := event :: !events) path
            |> check_quota_observation ~tool_effect_attempted:true ~response_emitted:false;
            let starts =
              List.filter
                (function
                  | Runtime_claude_stream_event.Turn_started _ -> true
                  | _ -> false)
                !events
            in
            check
              int
              "only real assistant starts stream"
              expected_stream_starts
              (List.length starts);
            let native_events =
              List.filter
                (function
                  | Runtime_claude_stream_event.Native_tool_started _ | Native_tool_finished _ ->
                    true
                  | Turn_started _ | Usage_windows_reported _ | Provider_retry_observed _ | Conversation_compacted
                  | Native_tool_progress _ | Native_task_observed _ | Usage_reported _ -> false
                  | Text_delta _ | Thinking_delta _ | Child_content_observed _ | Content_block_stopped _
                  | Dynamic_tool_started _
                  | Dynamic_tool_finished _
                  | Turn_finished _ -> fail "native-only turn emitted response content")
                (List.rev !events)
            in
            match native_events with
            | [ Native_tool_started
                  { identity = Some (Runtime_native_tools.Call_id "native-call-1"); _ }
              ; Native_tool_finished
                  { observation = { identity = Some (Runtime_native_tools.Call_id "native-call-1"); _ }; completion = _ }
              ] -> ()
            | _ -> fail "diagnostic lost native tool start or completion"))
    [ [ Emit native_tool_assistant; Emit native_tool_result; Emit api_error_assistant ], 1
    ; [ Emit api_error_with_native_tool; Emit native_tool_result ], 0
    ]
;;

let test_api_diagnostic_preserves_mcp_effects () =
  List.iter
    (fun (diagnostic, expected_wrapper) ->
       let calls = ref 0 in
       let events = ref [] in
       with_fixture
         [ Emit_and_read mcp_initialize
         ; Emit_and_read mcp_initialized_notification
         ; Emit_and_read mcp_call
         ; Emit diagnostic
         ; Emit rate_limit_rejected
         ; Emit quota_result
         ]
         (fun path ->
            run_fixture
              ~dynamic_tools:[ probe_tool calls ]
              ~on_stream_event:(fun event -> events := event :: !events)
              path
            |> check_quota_observation ~tool_effect_attempted:true ~response_emitted:false;
            check int "MCP effect ran exactly once" 1 !calls;
            match List.rev !events with
            | [ Dynamic_tool_started _; Dynamic_tool_finished _; Usage_windows_reported report ]
              when is_overage_retraction report ->
              check bool "no wrapper observation expected" false expected_wrapper
            | [ Dynamic_tool_started _
              ; Dynamic_tool_finished _
              ; Native_tool_started { origin = Runtime_native_tools.Mcp_wrapper; _ }
              ; Usage_windows_reported report
              ] when is_overage_retraction report ->
              check bool "wrapper observation retained" true expected_wrapper
            | _ -> fail "diagnostic changed MCP observation or emitted text"))
    [ api_error_assistant, false; api_error_with_mcp_tool, true ]
;;

let test_api_diagnostic_overflow_keeps_retry_safe () =
  let events = ref [] in
  with_fixture [ Emit api_error_assistant; Emit prompt_too_long_result ] (fun path ->
    match run_fixture ~on_stream_event:(fun event -> events := event :: !events) path with
    | Error
        (Runtime_claude_error.Context_window_exceeded
           { message; tool_effect_attempted = false; response_emitted = false }) ->
      check int "no diagnostic stream to close" 0 (List.length !events);
      check
        bool
        "terminal detail retained"
        true
        (String.ends_with
           ~suffix:"Prompt is too long · the request is ~250000 tokens (limit 200000)"
           message)
    | Error error -> fail (Runtime_claude_error.error_to_string error)
    | Ok _ -> fail "diagnostic overflow completed")
;;

let test_api_diagnostic_preserves_terminal_error_detail () =
  with_fixture [ Emit api_error_assistant; Emit generic_400_result ] (fun path ->
    match run_fixture path with
    | Error
        (Runtime_claude_error.Turn_failed_with_observation
           { detail; api_error_status = Some 400; api_error_cause = None
           ; tool_effect_attempted = false; response_emitted = false }) ->
      check
        string
        "terminal detail retained"
        "terminal subtype=success api_status=400 reason=none: request rejected by \
         the provider"
        detail
    | Error error -> fail (Runtime_claude_error.error_to_string error)
    | Ok _ -> fail "diagnostic generic failure completed")
;;

(* The result frame is read with the cause of the root diagnostic that ended
   the turn. A model response after the diagnostic means the client went on,
   so the earlier cause no longer says how the turn ended. *)
let test_api_diagnostic_cause_reaches_the_terminal_error () =
  let named_cause wire =
    match Yojson.Safe.from_string api_error_assistant with
    | `Assoc fields ->
      Yojson.Safe.to_string (`Assoc (("error", `String wire) :: fields))
    | _ -> fail "assistant fixture must be an object"
  in
  let cause_of frames =
    with_fixture frames (fun path ->
      match run_fixture path with
      | Error (Runtime_claude_error.Turn_failed_with_observation { api_error_cause; _ }) ->
        api_error_cause
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok _ -> fail "a refused turn completed")
  in
  (match cause_of [ Emit (named_cause "authentication_failed"); Emit generic_400_result ] with
   | Some Runtime_claude_turn.Authentication_failed -> ()
   | Some
       ( Runtime_claude_turn.Billing_error
       | Runtime_claude_turn.Oauth_org_not_allowed
       | Runtime_claude_turn.Rate_limit
       | Runtime_claude_turn.Other_api_error_cause )
   | None ->
     fail "the authentication_failed cause did not reach the terminal error");
  (match cause_of [ Emit (named_cause "billing_error"); Emit generic_400_result ] with
   | Some Runtime_claude_turn.Billing_error -> ()
   | Some
       ( Runtime_claude_turn.Authentication_failed
       | Runtime_claude_turn.Oauth_org_not_allowed
       | Runtime_claude_turn.Rate_limit
       | Runtime_claude_turn.Other_api_error_cause )
   | None ->
     fail "the billing_error cause did not reach the terminal error");
  (match cause_of [ Emit (named_cause "rate_limit"); Emit generic_400_result ] with
   | Some Runtime_claude_turn.Rate_limit -> ()
   | Some
       ( Runtime_claude_turn.Authentication_failed
       | Runtime_claude_turn.Billing_error
       | Runtime_claude_turn.Oauth_org_not_allowed
       | Runtime_claude_turn.Other_api_error_cause )
   | None ->
     fail "the rate_limit cause did not reach the terminal error");
  (match cause_of [ Emit api_error_assistant; Emit generic_400_result ] with
   | None -> ()
   | Some
       ( Runtime_claude_turn.Authentication_failed
       | Runtime_claude_turn.Billing_error
       | Runtime_claude_turn.Oauth_org_not_allowed
       | Runtime_claude_turn.Rate_limit
       | Runtime_claude_turn.Other_api_error_cause )
     -> fail "a diagnostic that named no cause produced one");
  match cause_of [ Emit (named_cause "authentication_failed"); Emit assistant; Emit generic_400_result ] with
  | None -> ()
  | Some
      ( Runtime_claude_turn.Authentication_failed
      | Runtime_claude_turn.Billing_error
      | Runtime_claude_turn.Oauth_org_not_allowed
      | Runtime_claude_turn.Rate_limit
      | Runtime_claude_turn.Other_api_error_cause )
    -> fail "a cause outlived the model response that followed it"
;;

let test_oauth_org_not_allowed_and_api_error_code () =
  (* Sanitized Claude Code 2.1.352 subscription 403 diagnostic envelope. *)
  let subscription_403_assistant =
    {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"assistant-oauth-org-1","is_api_error_message":true,"error":"oauth_org_not_allowed","api_error_status":403,"api_error_code":"oauth_not_allowed_for_organization","message":{"role":"assistant","model":"<synthetic>","content":[{"type":"text","text":"Claude Code can't use your Claude subscription, usually because your plan has ended or a payment is past due · Pay or renew at https://claude.ai/settings/billing (if you just paid, try again shortly)"}]}}|}
  in
  let subscription_403_result =
    {|{"type":"result","subtype":"success","is_error":true,"session_id":"__SESSION__","uuid":"turn-403-oauth-org","result":"Claude Code can't use your Claude subscription, usually because your plan has ended or a payment is past due · Pay or renew at https://claude.ai/settings/billing (if you just paid, try again shortly)","api_error_status":403,"api_error_code":"oauth_not_allowed_for_organization","terminal_reason":"api_error"}|}
  in
  let unknown_error_with_code_assistant =
    {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"assistant-oauth-org-2","is_api_error_message":true,"error":"unknown","api_error_code":"oauth_not_allowed_for_organization","message":{"role":"assistant","model":"<synthetic>","content":[{"type":"text","text":"subscription denied"}]}}|}
  in
  let invalid_code_assistant =
    {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"assistant-oauth-org-bad","is_api_error_message":true,"api_error_code":403,"message":{"role":"assistant","model":"<synthetic>","content":[{"type":"text","text":"subscription denied"}]}}|}
  in
  let billing_error_assistant =
    match Yojson.Safe.from_string api_error_assistant with
    | `Assoc fields ->
      Yojson.Safe.to_string (`Assoc (("error", `String "billing_error") :: fields))
    | _ -> fail "assistant fixture must be an object"
  in
  let billing_429_result =
    {|{"type":"result","subtype":"success","is_error":true,"session_id":"__SESSION__","uuid":"turn-429-billing","result":"billing error","api_error_status":429,"terminal_reason":"api_error"}|}
  in
  let assert_oauth_org ~label ~expected_status frames =
    with_fixture frames (fun path ->
      match run_fixture path with
      | Error
          (Runtime_claude_error.Turn_failed_with_observation
             { api_error_status; api_error_cause = Some Runtime_claude_turn.Oauth_org_not_allowed; _ }) ->
        check (option int) (label ^ " status") (Some expected_status) api_error_status
      | Error error -> failf "%s: unexpected error: %s" label (Runtime_claude_error.error_to_string error)
      | Ok _ -> failf "%s: refused turn completed" label)
  in
  assert_oauth_org ~label:"subscription 403 envelope" ~expected_status:403
    [ Emit subscription_403_assistant; Emit subscription_403_result ];
  assert_oauth_org ~label:"unknown error with oauth api_error_code" ~expected_status:400
    [ Emit unknown_error_with_code_assistant; Emit generic_400_result ];
  assert_oauth_org ~label:"result frame promotes api_error_code" ~expected_status:403
    [ Emit api_error_assistant; Emit subscription_403_result ];
  (with_fixture [ Emit invalid_code_assistant; Emit generic_400_result ] (fun path ->
     match run_fixture path with
     | Error (Runtime_claude_error.Protocol_error _) -> ()
     | Error error ->
       failf "non-string api_error_code must fail protocol_error, got: %s"
         (Runtime_claude_error.error_to_string error)
     | Ok _ -> fail "non-string api_error_code completed"));
  with_fixture [ Emit billing_error_assistant; Emit billing_429_result ] (fun path ->
    match run_fixture path with
    | Error
        (Runtime_claude_error.Turn_failed_with_observation
           { api_error_status = Some 429
           ; api_error_cause = Some Runtime_claude_turn.Billing_error
           ; tool_effect_attempted = false
           ; response_emitted = false
           ; _
           }) -> ()
    | Error error ->
      failf "pre-effect billing_error 429 must preserve Turn_failed_with_observation, got: %s"
        (Runtime_claude_error.error_to_string error)
    | Ok _ -> fail "pre-effect billing_error 429 completed")
;;

let assistant_api_flag flag =
  match Yojson.Safe.from_string api_error_assistant with
  | `Assoc fields ->
    let fields = List.remove_assoc "is_api_error_message" fields in
    Yojson.Safe.to_string
      (`Assoc
          (Option.fold
             ~none:fields
             ~some:(fun value -> ("is_api_error_message", value) :: fields)
             flag))
  | _ -> fail "invalid assistant fixture"
;;

let test_real_identical_prose_is_still_response () =
  List.iter
    (fun flag ->
       let events = ref [] in
       with_fixture
         [ Emit (assistant_api_flag flag); Emit rate_limit_rejected; Emit quota_result ]
         (fun path ->
            run_fixture ~on_stream_event:(fun event -> events := event :: !events) path
            |> check_quota_observation ~tool_effect_attempted:false ~response_emitted:true;
            match List.rev !events with
            | [ Turn_started _
              ; Text_delta { message_id = None; text = "You've hit your limit"; _ }
              ; Content_block_stopped {channel=Text_content; _}
              ; Usage_windows_reported report
              ] when is_overage_retraction report -> ()
            | _ -> fail "ordinary assistant prose was hidden"))
    [ None; Some (`Bool false) ]
;;

let test_malformed_api_error_flag_fails_closed () =
  List.iter
    (fun value ->
       let events = ref [] in
       with_fixture
         [ Emit (assistant_api_flag (Some value)); Emit result ]
         (fun path ->
            match
              run_fixture ~on_stream_event:(fun event -> events := event :: !events) path
            with
            | Error
                (Runtime_claude_error.Protocol_error
                   { stage = "assistant message"; detail }) ->
              check
                string
                "typed field failure"
                "field \"is_api_error_message\" must be a boolean"
                detail;
              check int "malformed frame emits nothing" 0 (List.length !events)
            | Error error -> fail (Runtime_claude_error.error_to_string error)
            | Ok _ -> fail "malformed diagnostic flag admitted"))
    [ `Null; `String "true"; `Int 1; `Assoc []; `List [] ]
;;

let test_valid_response_after_api_diagnostic () =
  let events = ref [] in
  with_fixture [ Emit api_error_assistant; Emit assistant; Emit result ] (fun path ->
    match run_fixture ~on_stream_event:(fun event -> events := event :: !events) path with
    | Ok turn ->
      check string "measured model" "claude-fixture" turn.model;
      check string "real response" "MASC_CLAUDE_OK" turn.text;
      (match List.rev !events with
       | [ Turn_started { turn_id = "assistant-fixture-1"; model = "claude-fixture" }
         ; Text_delta { message_id = None; text = "MASC_CLAUDE_OK"; _ }
         ; Content_block_stopped {channel=Text_content; _}
         ; Turn_finished { text = "MASC_CLAUDE_OK" }
         ] -> ()
       | _ -> fail "diagnostic started or polluted response stream")
    | Error error -> fail (Runtime_claude_error.error_to_string error))
;;

let test_api_diagnostic_does_not_replace_measured_model_or_text () =
  let empty_result =
    {|{"type":"result","subtype":"success","is_error":false,"session_id":"__SESSION__","uuid":"turn-after-diagnostic","result":""}|}
  in
  with_fixture
    [ Emit assistant; Emit api_error_assistant; Emit empty_result ]
    (fun path ->
       match run_fixture path with
       | Ok turn ->
         check string "measured model survives diagnostic" "claude-fixture" turn.model;
         check string "fallback contains only real text" "MASC_CLAUDE_OK" turn.text
       | Error error -> fail (Runtime_claude_error.error_to_string error))
;;

let test_malformed_json_fails_closed () =
  with_fixture [ Emit "not-json" ] (fun path ->
    match run_fixture path with
    | Error (Runtime_claude_error.Protocol_error _) -> ()
    | Error error -> fail (Runtime_claude_error.error_to_string error)
    | Ok _ -> fail "malformed stream JSON was admitted")
;;

let test_duplicate_keys_fail_closed () =
  let duplicate =
    {|{"type":"assistant","parent_tool_use_id":null,"type":"result","session_id":"__SESSION__","uuid":"duplicate-1"}|}
  in
  List.iter (fun frame ->
    with_fixture [ Emit frame ] (fun path ->
      match run_fixture path with
      | Error (Runtime_claude_error.Protocol_error _) -> ()
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok _ -> fail "duplicate stream JSON key was admitted"))
    [ duplicate
    ; {|{"type":"system","subtype":"task_started","subtype":"init","session_id":"__SESSION__","uuid":"mixed-root"}|}
    ; {|{"type":"system","type":"result","subtype":"task_started","session_id":"__SESSION__","uuid":"mixed-type"}|}
    ]
;;

let suites =
  [ ( "terminal"
    , [ test_case
            "terminal_reason prompt_too_long is typed"
            `Quick
            test_terminal_reason_prompt_too_long_is_typed
      ; test_case
            "a non-overflow terminal_reason is a turn failure"
            `Quick
            test_non_overflow_terminal_reason_is_a_turn_failure
      ; test_case
            "turn failure reason reaches the log"
            `Quick
            test_turn_failure_reason_reaches_the_log
      ; test_case
            "statusless generic error remains turn failed"
            `Quick
            test_statusless_generic_error_remains_turn_failed
      ; test_case
            "quota is structurally classified"
            `Quick
            test_quota_is_structurally_classified
      ; test_case "a window is spent only while its last event is rejected" `Quick
            test_a_window_is_spent_only_while_its_last_event_is_rejected
      ; test_case "the result frame decides a turn its last event allowed" `Quick
            test_the_result_frame_decides_a_turn_its_last_event_allowed
      ; test_case "quota after native tool records effect" `Quick
            test_quota_after_native_tool_records_effect
      ; test_case "quota refusal still reports the turn's spend" `Quick
            test_quota_refusal_still_reports_the_turns_spend
      ; test_case "quota refusal before any response reports no spend" `Quick
            test_quota_refusal_before_any_response_reports_no_spend
      ; test_case "result of another session reports no spend" `Quick
            test_result_of_another_session_reports_no_spend
      ; test_case "usage windows are reported without changing the turn" `Quick
            test_usage_windows_are_reported_without_changing_the_turn
      ; test_case "command_lifecycle frames do not fail the turn" `Quick
            test_command_lifecycle_frames_do_not_fail_the_turn
      ; test_case "a withdrawn control request does not fail the turn" `Quick
            test_a_withdrawn_control_request_does_not_fail_the_turn
      ; test_case "a withdrawal without its request id fails closed" `Quick
            test_a_withdrawal_without_its_request_id_fails_closed
      ; test_case "unknown frame types fail closed in both phases" `Quick
            test_unknown_frame_types_fail_closed_in_both_phases
      ; test_case "a known frame out of phase is named by its own tag" `Quick
            test_a_known_frame_out_of_phase_is_named_by_its_own_tag
      ; test_case "a start-up failure result keeps its typed reason" `Quick
            test_a_startup_failure_result_keeps_its_typed_reason
      ; test_case "a resumed start-up failure preserves reason and errors" `Quick
            test_resume_startup_failure_preserves_reason_and_errors
      ; test_case "a start-up result outside the protocol fails closed" `Quick
            test_a_startup_result_outside_the_protocol_fails_closed
      ; test_case
            "rejected rate limit overrides success flag"
            `Quick
            test_rejected_rate_limit_overrides_success_flag
      ; test_case "malformed JSON fails closed" `Quick test_malformed_json_fails_closed
      ; test_case "duplicate keys fail closed" `Quick test_duplicate_keys_fail_closed
      ; test_case
            "dynamic tool bytes counts every field"
            `Quick
            test_dynamic_tool_bytes_counts_every_field
      ; test_case
            "dynamic tool bytes counts _meta"
            `Quick
            test_dynamic_tool_bytes_counts_meta
      ; test_case
            "upfront tools split the surface bytes"
            `Quick
            test_upfront_tools_split_the_surface_bytes
      ; test_case
            "partial usage does not fail the turn"
            `Quick
            test_partial_result_usage_does_not_fail_the_turn
      ; test_case
            "quota remains failover safe"
            `Quick
            test_api_diagnostic_quota_keeps_failover_safe
      ; test_case "child body is not root response evidence" `Quick
            test_child_body_is_not_root_response_evidence
      ; test_case "child partial frames are not root response evidence" `Quick
            test_child_partial_frames_are_not_root_response_evidence
      ; test_case "child partial frames leave the root stream intact" `Quick
            test_child_partial_frames_leave_root_stream_intact
      ; test_case "partial frame parent must be null or nonblank" `Quick
            test_partial_frame_parent_must_be_null_or_nonblank
      ; test_case "child diagnostic body excluded and native tools retained" `Quick
            test_child_diagnostic_body_is_excluded_but_tools_survive
      ; test_case
            "prior text remains emitted"
            `Quick
            test_api_diagnostic_preserves_prior_text
      ; test_case
            "prior and mixed native effects survive"
            `Quick
            test_api_diagnostic_preserves_native_effects
      ; test_case
            "prior and mixed MCP effects survive"
            `Quick
            test_api_diagnostic_preserves_mcp_effects
      ; test_case
            "overflow remains retry safe"
            `Quick
            test_api_diagnostic_overflow_keeps_retry_safe
      ; test_case
            "terminal error detail survives"
            `Quick
            test_api_diagnostic_preserves_terminal_error_detail
      ; test_case
            "the named cause reaches the terminal error"
            `Quick
            test_api_diagnostic_cause_reaches_the_terminal_error
      ; test_case
            "oauth_org_not_allowed, api_error_code, and billing 429 precedence"
            `Quick
            test_oauth_org_not_allowed_and_api_error_code
      ; test_case
            "identical ordinary prose remains response"
            `Quick
            test_real_identical_prose_is_still_response
      ; test_case
            "malformed flag fails closed"
            `Quick
            test_malformed_api_error_flag_fails_closed
      ; test_case
            "valid response follows diagnostic"
            `Quick
            test_valid_response_after_api_diagnostic
      ; test_case
            "diagnostic preserves measured model and text"
            `Quick
            test_api_diagnostic_does_not_replace_measured_model_or_text
      ] )
  ]

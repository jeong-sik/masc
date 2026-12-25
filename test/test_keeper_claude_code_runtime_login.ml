open Alcotest
open Masc
open Test_keeper_claude_code_runtime_fixture

let check_pre_dispatch_attempt label ~expected_error attempt =
  (match attempt.Keeper_official_client_attempt.result with
   | Error error -> expected_error error
   | Ok _ -> fail (label ^ " unexpectedly ran"));
  check string
    (label ^ " is proven pre-dispatch")
    "no_effect_observed"
    (Keeper_provider_attempt_effect.to_string attempt.effect_disposition)
;;

let test_signed_out_attempt_does_not_claim_the_next_turn () =
  let base_path = temp_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       let projected = ref 0 and sent = ref 0 in
       let turn cli_path =
         run_direct_attempt ~base_path ~cli_path ~goal:"AUTH_RECOVERY" ~tools:[]
           ~initial_messages:[Agent_core.Types.user_msg "Previous request"]
           ~model_input_projection:(fun messages -> incr projected; Ok messages)
           ~on_transmitted_model_input:(fun _ -> incr sent) ()
       in
       with_fixture ~auth_first_body:{|{"loggedIn":false}|}
         [ Emit (assistant ~turn_id:"after-login" "ANSWER")
         ; Emit (result ~turn_id:"after-login" "ANSWER") ]
         (fun cli_path ->
            (* A local refusal must leave the first status response untouched. *)
            let blank =
              run_direct_attempt ~base_path ~cli_path ~system_prompt:" "
                ~goal:"AUTH_RECOVERY" ~tools:[] ()
            in
            (match blank.result with
             | Error (Agent_core.Error.Config
                 (Agent_core.Error.InvalidConfig { field = "system_prompt"; _ })) -> ()
             | Error error -> fail (Agent_core.Error.to_string error)
             | Ok _ -> fail "a blank Keeper prompt ran");
            let denied = turn cli_path in
            check_pre_dispatch_attempt "signed out" denied
              ~expected_error:(function
                | Agent_core.Error.Provider (Llm_provider.Error.AuthError _) -> ()
                | error -> fail (Agent_core.Error.to_string error));
            check int "signed-out history was not projected" 0 !projected;
            check int "no input was sent" 0 !sent;
            let module Store = Keeper_official_client_session_store in
            (match Store.load ~base_path ~keeper_name:"claude-pre-dispatch" with
             | Ok None -> ()
             | Ok (Some _) -> fail "signed-out attempt claimed a session"
             | Error error -> fail (Store.read_error_to_string error));
            let admitted = turn cli_path in
            (match admitted.result with
             | Error error -> fail (Agent_core.Error.to_string error)
             | Ok _ -> ());
            check int "the admitted attempt projected history once" 1 !projected;
            check int "the next attempt sent one input" 1 !sent;
            check bool "the admitted turn settled" true
              (Option.is_some admitted.settled_session)))
;;

let test_admitted_turn_uses_its_first_login_check () =
  let base_path = temp_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       (* Only the first probe admits this turn. Probing again in [run_turn]
          would discard an admitted, fully projected input. *)
       with_fixture ~auth_first_body:auth_subscription
         ~auth_body:{|{"loggedIn":false}|} ~auth_exit:1
         [ Emit (assistant ~turn_id:"one-probe" "ANSWER")
         ; Emit (result ~turn_id:"one-probe" "ANSWER") ]
         (fun cli_path ->
            let attempt =
              run_direct_attempt ~base_path ~cli_path ~goal:"ONE_CHECK" ~tools:[] ()
            in
            match attempt.result with
            | Error error -> fail (Agent_core.Error.to_string error)
            | Ok _ -> check bool "admitted input settled" true
                        (Option.is_some attempt.settled_session)))
;;

let test_subscription_spawn_failure_is_pre_dispatch () =
  let base_path = temp_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       let missing_cli = Filename.concat base_path "missing-claude" in
       run_direct_attempt
         ~base_path
         ~cli_path:missing_cli
         ~goal:"subscription probe should fail"
         ~tools:[]
         ()
       |> check_pre_dispatch_attempt "subscription probe spawn failure"
            ~expected_error:(function
              | Agent_core.Error.Api
                  (Llm_provider.Retry.InvalidRequest
                     { reason = Llm_provider.Retry.Attempt_rejected; _ }) -> ()
              | error -> fail (Agent_core.Error.to_string error)))
;;

(* A CLI that dies mid-status leaves its reason on stderr: the probe keeps
   an excerpt with the parse failure instead of only the cut. *)
let test_truncated_auth_probe_keeps_cli_stderr () =
  let base_path = temp_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture ~auth_body:"{\"loggedIn\":true," ~auth_exit:1
         ~auth_stderr:"boom:\tkeychain denied" []
         (fun cli_path ->
            match run_keeper_turn ~base_path ~cli_path ~goal:"AUTH_PROBE" () with
            | Error (Agent_core.Error.Api (Llm_provider.Retry.InvalidRequest { reason = Llm_provider.Retry.Attempt_rejected; message = detail })) ->
                check bool "truncated probe names the stage" true
                  (String.starts_with ~prefix:"auth status: invalid JSON: " detail);
                check bool "truncated probe keeps the cli stderr" true
                  (Astring.String.is_infix ~affix:"; stderr: boom: keychain denied" detail)
            | Error error -> fail (Agent_core.Error.to_string error)
            | Ok _ -> fail "truncated auth probe completed the Keeper turn"))
;;

let test_cut_auth_probe_is_retried_once () =
  let base_path = temp_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture ~auth_first_body:"{\"loggedIn\":true,"
         [Emit (assistant ~turn_id:"auth-retry-complete" "AUTH_RETRY_COMPLETE");
          Emit (result ~turn_id:"auth-retry-complete" "AUTH_RETRY_COMPLETE")]
         (fun cli_path ->
         match run_keeper_turn ~base_path ~cli_path ~goal:"AUTH_PROBE" () with
         | Error error -> fail (Agent_core.Error.to_string error)
         | Ok turn ->
             check string "successful auth retry reaches actual provider terminal"
               "AUTH_RETRY_COMPLETE" (keeper_response_text turn);
             (* The fixture leaves this marker on its first, cut answer. *)
             check bool "the cut first probe ran" true
               (Sys.file_exists (cli_path ^ ".auth-first"))))
;;

let test_cut_auth_probe_reports_stdout_bytes () =
  let base_path = temp_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture ~auth_body:"{\"loggedIn\":true," ~auth_exit:1 [] (fun cli_path ->
         match run_keeper_turn ~base_path ~cli_path ~goal:"AUTH_PROBE" () with
         | Error (Agent_core.Error.Api (Llm_provider.Retry.InvalidRequest { reason = Llm_provider.Retry.Attempt_rejected; message = detail })) ->
             check bool "persistent cut names the byte count" true
               (Astring.String.is_infix ~affix:"(stdout 18 bytes)" detail)
         | Error error -> fail (Agent_core.Error.to_string error)
         | Ok _ -> fail "cut auth probe completed the Keeper turn"))
;;

(* Only this binding reads its CLI's auth document, before any request is
   built. A cut one is that binding refusing the turn (#47787): nothing was
   sent, and the lane walk moves to its next candidate instead of ending the
   turn on the first one. *)
let test_cut_auth_probe_rotates_the_lane_before_dispatch () =
  let base_path = temp_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture ~auth_body:"{\"loggedIn\":true," ~auth_exit:1 [] (fun cli_path ->
         let attempt =
           run_direct_attempt ~base_path ~cli_path ~goal:"AUTH_PROBE" ~tools:[] ()
         in
         (match attempt.Keeper_official_client_attempt.result with
          | Error
              (Agent_core.Error.Api
                 (Llm_provider.Retry.InvalidRequest
                    { reason = Llm_provider.Retry.Attempt_rejected; _ }) as error) ->
              check bool "the lane walk moves to the next candidate" true
                (Keeper_turn_driver.For_testing.lane_should_retry
                   ~dispatch:Masc.Keeper_attempt_dispatch.Rejected_before_dispatch
                   ~is_last:false ~allow_retry:true ~allow_accept_no_progress_retry:true
                   error);
              check string "the walk records no dispatch" "rejected_before_dispatch"
                (Keeper_attempt_dispatch.to_string
                   (Masc.Keeper_official_client_attempt.dispatch_evidence attempt ~finalized:(Error error)))
          | Error error -> fail (Agent_core.Error.to_string error)
          | Ok _ -> fail "cut auth probe completed the Keeper turn");
         check string "cut auth probe is proven pre-dispatch" "no_effect_observed"
           (Keeper_provider_attempt_effect.to_string attempt.effect_disposition)))
;;

let test_truncated_auth_probe_without_stderr_keeps_detail () =
  let base_path = temp_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture ~auth_body:"{\"loggedIn\":true," ~auth_exit:1 [] (fun cli_path ->
         match run_keeper_turn ~base_path ~cli_path ~goal:"AUTH_PROBE" () with
         | Error (Agent_core.Error.Api (Llm_provider.Retry.InvalidRequest { reason = Llm_provider.Retry.Attempt_rejected; message = detail })) ->
             check bool "truncated probe names the stage" true
               (String.starts_with ~prefix:"auth status: invalid JSON: " detail);
             check bool "no stderr marker without stderr" false
               (Astring.String.is_infix ~affix:"; stderr:" detail)
         | Error error -> fail (Agent_core.Error.to_string error)
         | Ok _ -> fail "truncated auth probe completed the Keeper turn"))
;;

let test_truncated_auth_probe_truncates_long_stderr () =
  let base_path = temp_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture ~auth_body:"{\"loggedIn\":true," ~auth_exit:1
         ~auth_stderr:(String.make 400 'a') []
         (fun cli_path ->
            match run_keeper_turn ~base_path ~cli_path ~goal:"AUTH_PROBE" () with
            | Error (Agent_core.Error.Api (Llm_provider.Retry.InvalidRequest { reason = Llm_provider.Retry.Attempt_rejected; message = detail })) ->
                check bool "long stderr is capped with an ellipsis" true
                  (Astring.String.is_infix
                     ~affix:("; stderr: " ^ String.make 300 'a' ^ "…") detail)
            | Error error -> fail (Agent_core.Error.to_string error)
            | Ok _ -> fail "truncated auth probe completed the Keeper turn"))
;;

let test_blank_auth_stderr_keeps_detail_bare () =
  let base_path = temp_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture ~auth_body:"{\"loggedIn\":true," ~auth_exit:1 ~auth_stderr:"   " []
         (fun cli_path ->
            match run_keeper_turn ~base_path ~cli_path ~goal:"AUTH_PROBE" () with
            | Error (Agent_core.Error.Api (Llm_provider.Retry.InvalidRequest { reason = Llm_provider.Retry.Attempt_rejected; message = detail })) ->
                check bool "no stderr marker for blank stderr" false
                  (Astring.String.is_infix ~affix:"; stderr:" detail)
            | Error error -> fail (Agent_core.Error.to_string error)
            | Ok _ -> fail "truncated auth probe completed the Keeper turn"))
;;

let test_turn_spawn_failure_is_pre_dispatch_with_tools () =
  let base_path = temp_workspace () in
  let tool =
    Agent_core.Tool.create
      ~name:"masc_probe"
      ~description:"Must not execute when the turn process cannot spawn"
      ~parameters:[]
      (fun _input ->
        fail "turn-spawn fixture unexpectedly executed a dynamic tool")
  in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture ~remove_after_auth:true [] (fun cli_path ->
         run_direct_attempt
           ~base_path
           ~cli_path
           ~goal:"turn process spawn should fail"
           ~tools:[ tool ]
           ()
         |> check_pre_dispatch_attempt "turn process spawn failure"
              ~expected_error:(fun err ->
                match Keeper_provider_refusal.of_core_error err with
                | Some (Keeper_provider_refusal.Spawn_refused { provider = "claude_code"; _ }) -> ()
                | _ -> fail (Agent_core.Error.to_string err))))
;;

(* A blank composition must not reach [Runtime_claude_command.config.system_prompt]
   as [None]. [None] means "omit --system-prompt", which since #33072 hands the
   turn Claude Code's built-in coding-agent prompt while masc's tool set and
   [--permission-mode dontAsk] stay in place. The refusal is checked on the
   typed [InvalidConfig] field rather than by substring so a reworded detail
   does not silently stop proving anything. The CLI fixture is deliberately a
   working one: the refusal has to land before spawn, so reaching a spawn
   failure here would mean the check ran too late. *)
let test_blank_system_prompt_is_refused_not_defaulted () =
  let base_path = temp_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture repeated_read_frames (fun cli_path ->
         let attempt =
           run_direct_attempt
             ~system_prompt:"   "
             ~base_path
             ~cli_path
             ~goal:"REPEAT_TOOL"
             ~tools:[ repeated_tool () ]
             ()
         in
         match attempt.result with
         | Error
             (Agent_core.Error.Config (Agent_core.Error.InvalidConfig { field; _ }))
           -> check string "refused field" "system_prompt" field
         | Error error ->
           fail
             ("blank system prompt produced the wrong error: "
              ^ Agent_core.Error.to_string error)
         | Ok _ -> fail "blank system prompt was sent as the client default"))
;;

let test_bad_inputs_precede_login () =
  let base_path = temp_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture ~auth_first_body:{|{"loggedIn":false}|} [] (fun cli_path ->
         let check_input ?goal_blocks ~tools expected =
           let attempt =
             run_direct_attempt ~base_path ~cli_path ~goal:"INPUT" ?goal_blocks ~tools ()
           in
           match attempt.result with
           | Error (Agent_core.Error.Config (Agent_core.Error.InvalidConfig { field; _ })) ->
             check string "input error survives a signed-out account" expected field
           | Error error -> fail (Agent_core.Error.to_string error)
           | Ok _ -> fail "invalid input reached the model"
         in
         let image =
           Agent_core.Types.Image
             { media_type = "image/png"
             ; source = Agent_core.Types.Url "https://fixture.invalid/x.png" }
         in
         check_input ~goal_blocks:[image] ~tools:[] "goal_blocks";
         let tool = repeated_tool () in
         check_input ~tools:[tool; tool] "claude_code";
         check bool "bad inputs start no login probe" false
           (Sys.file_exists (cli_path ^ ".auth-first"))))
;;

(* A client that never finishes a start-up step was never sent the turn, so
   the attempt is rejected before dispatch and a retained review may move to
   its next slot (#59302). A write that started stays dispatched: what the
   client read of it is not known. *)
let test_admission_timeout_before_the_user_write_is_pre_dispatch () =
  let run ?block_user_write ?before_initialize_response ~goal base_path =
    with_fixture ?block_user_write ?before_initialize_response [] (fun cli_path ->
      let attempt = run_direct_attempt ~admission_timeout_s:2.0 ~base_path ~cli_path
          ~goal ~tools:[] () in
      (match attempt.result with
       | Error (Agent_core.Error.Api (Llm_provider.Retry.Timeout _)) -> ()
       | Error error -> fail (Agent_core.Error.to_string error)
       | Ok _ -> fail "a timed-out start unexpectedly completed");
      match
        Keeper_official_client_attempt.dispatch_evidence attempt ~finalized:attempt.result
      with
      | Masc.Keeper_attempt_dispatch.Rejected_before_dispatch -> "rejected_before_dispatch"
      | Dispatched -> "dispatched")
  in
  let in_workspace f =
    let base_path = temp_workspace () in
    Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () -> f base_path)
  in
  in_workspace (fun base_path ->
    check string "initialize never answered" "rejected_before_dispatch"
      (run ~before_initialize_response:[ Pause 30. ] ~goal:"never sent" base_path));
  in_workspace (fun base_path ->
    check string "user write cut part way" "dispatched"
      (run ~block_user_write:true ~goal:blocked_user_write_goal base_path))
;;

(* A start-up refusal arrives before the turn is written, so it is pre-dispatch
   like the start-up time-out (#59302). *)
let test_startup_refusal_before_the_user_write_is_pre_dispatch () =
  let refusal =
    {|{"type":"result","subtype":"error_during_execution","duration_ms":0,"duration_api_ms":0,"is_error":true,"num_turns":0,"stop_reason":null,"session_id":"__SESSION__","total_cost_usd":0,"usage":{},"modelUsage":{},"permission_denials":[],"uuid":"startup-org-unavail-1","errors":["Claude Code couldn't load your organization's settings, which it requires before a session can start."],"startup_failure_reason":"org_config_required_unavailable","result_index":0}|}
  in
  let base_path = temp_workspace () in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    with_fixture ~before_initialize_response:[ Emit refusal; Close_transport ] []
      (fun cli_path ->
        let attempt =
          run_direct_attempt ~base_path ~cli_path ~goal:"never sent" ~tools:[] ()
        in
        (match attempt.result with
         | Error (Agent_core.Error.Provider (Llm_provider.Error.ProviderUnavailable _)) -> ()
         | Error error -> fail (Agent_core.Error.to_string error)
         | Ok _ -> fail "a refused start unexpectedly completed");
        check string "dispatch" "rejected_before_dispatch"
          (match
             Keeper_official_client_attempt.dispatch_evidence attempt
               ~finalized:attempt.result
           with
           | Masc.Keeper_attempt_dispatch.Rejected_before_dispatch ->
             "rejected_before_dispatch"
           | Dispatched -> "dispatched")))
;;

let suites =
  [ ( "login and launch"
    , [ test_case
            "a signed-out attempt leaves the next turn free to sign in"
            `Quick
            test_signed_out_attempt_does_not_claim_the_next_turn
      ; test_case
            "the admitted turn uses its first login check"
            `Quick
            test_admitted_turn_uses_its_first_login_check
      ; test_case
            "invalid images and duplicate tools are refused before a login probe"
            `Quick
            test_bad_inputs_precede_login
      ; test_case
            "subscription spawn failure is pre-dispatch"
            `Quick
            test_subscription_spawn_failure_is_pre_dispatch
      ; test_case
            "truncated auth probe keeps cli stderr"
            `Quick
            test_truncated_auth_probe_keeps_cli_stderr
      ; test_case
            "cut auth probe is retried once"
            `Quick
            test_cut_auth_probe_is_retried_once
      ; test_case
            "cut auth probe reports stdout bytes"
            `Quick
            test_cut_auth_probe_reports_stdout_bytes
      ; test_case
            "cut auth probe rotates the lane before dispatch"
            `Quick
            test_cut_auth_probe_rotates_the_lane_before_dispatch
      ; test_case
            "truncated auth probe without stderr keeps detail"
            `Quick
            test_truncated_auth_probe_without_stderr_keeps_detail
      ; test_case
            "truncated auth probe truncates long stderr"
            `Quick
            test_truncated_auth_probe_truncates_long_stderr
      ; test_case
            "blank auth stderr keeps detail bare"
            `Quick
            test_blank_auth_stderr_keeps_detail_bare
      ; test_case
            "turn spawn failure is pre-dispatch with tools"
            `Quick
            test_turn_spawn_failure_is_pre_dispatch_with_tools
      ; test_case
            "admission timeout before the user write is pre-dispatch"
            `Quick
            test_admission_timeout_before_the_user_write_is_pre_dispatch
      ; test_case
            "startup refusal before the user write is pre-dispatch"
            `Quick
            test_startup_refusal_before_the_user_write_is_pre_dispatch
      ; test_case
            "blank system prompt is refused not defaulted"
            `Quick
            test_blank_system_prompt_is_refused_not_defaulted
      ] )
  ]

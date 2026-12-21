(* Uses the actual durable store and all three adapters, then the production
   terminal, registry, heartbeat projection and public blocker projection.
   No client process/provider is called. This does not execute the full loop. *)
open Masc
module S = Keeper_official_client_session_store
module R = Keeper_registry
module Route = Keeper_runtime_failure_route
module I = Keeper_internal_error

let ok = function Ok value -> value | Error detail -> Alcotest.fail detail

let write_file path contents =
  let channel = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out_noerr channel)
    (fun () -> output_string channel contents)

let run_adapter client_kind ~base_path ~keeper_name ~runtime_id ~cli_path =
  let transmitted_count = ref 0 in
  let transmitted _ = incr transmitted_count in
  match client_kind with
  | S.Codex ->
    let config : Runtime_execution.codex_app_server =
      { cli_path; account_home = Masc_test_deps.codex_account (); model = None; timeout_s = 1. } in
    let { Keeper_codex_runtime.outcome; successful_tool_completion = _ } =
      Keeper_codex_runtime.run ~read_retained_media:None ~outbox_viewer:Keeper_client_tool_outbox.Unowned_only ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = keeper_name })
        ~context_window:None
        ~configured_reasoning_effort:None
        ~accepts_image_input:false ~runtime_id ~keeper_name
        ~turn_start:(Keeper_carried_front.Turn_boundary { end_atom = 0 }) ~history_front:Keeper_turn_history.starts_whole
        ~pre_tool_rejects:(ref []) ~base_path ~media_store:(Tool_blob_media_store.of_base_path ~base_path) ~goal:"synthetic claim probe"
        ~goal_blocks:None ~system_prompt:"Synthetic claim probe."
        ~tools:[] ~initial_messages:[] ~model_input_projection:None
        ~on_transmitted_model_input:transmitted ~hooks:None
        ~context_injector:None ~context:None ~event_bus:None
        ~raw_trace:None ~on_event:None
        ~account:(Masc_test_deps.authorized_account config.account_home) ~config () in
    outcome, !transmitted_count
  | S.Claude_code ->
    let config : Runtime_execution.claude_code =
      { cli_path; account_home = Masc_test_deps.claude_account (); model = None; timeout_s = 1. } in
    let outcome = Keeper_claude_code_runtime.run ~read_retained_media:None ~outbox_viewer:Keeper_client_tool_outbox.Unowned_only ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = keeper_name })
        ~autocompact_window:None
        ~configured_reasoning_effort:None
        ~turn_start:(Masc.Keeper_carried_front.Turn_boundary { end_atom = 0 }) ~history_front:Keeper_turn_history.starts_whole ~accepts_image_input:false ~runtime_id ~keeper_name
        ~pre_tool_rejects:(ref []) ~base_path ~media_store:(Tool_blob_media_store.of_base_path ~base_path) ~goal:"synthetic claim probe"
        ~goal_blocks:None ~system_prompt:"Synthetic claim probe."
        ~tools:[] ~initial_messages:[] ~model_input_projection:None
        ~on_transmitted_model_input:transmitted ~hooks:None
        ~context_injector:None ~context:None ~event_bus:None
        ~raw_trace:None ~on_event:None
        ~account:(Masc_test_deps.authorized_account config.account_home) ~config () in
    outcome, !transmitted_count
  | S.Antigravity ->
    (* History rows keep this kind; no runtime runs the Antigravity CLI. *)
    Alcotest.fail "no runtime produces an Antigravity CLI session"
  | S.Acp ->
    let config : Runtime_execution.acp_client =
      { driver = Runtime_acp_client.Antigravity
      ; cli_path
      ; args = [ "acp" ]
      ; strip_env = []
      ; skills_dirs = []
      ; model = Runtime_acp_client.model_selection_of_string "synthetic-model"
      ; effort = None
      ; mode = None
      ; contributor_mode = Runtime_acp_client.default_contributor_mode
      ; oauth_source = None
      }
    in
    let acp_host =
      Masc_test_deps.host_account
        (Runtime_account_access.Acp_client Runtime_acp_client.Antigravity)
    in
    let outcome =
      Keeper_acp_runtime.run ~input_speaker:None
        ~keeper_turn_ref:(Some (Ids.Turn_ref.make ~trace_id:keeper_name ~absolute_turn:1))
        ~on_history_ready:(fun _ -> Alcotest.fail "a refused claim cannot stage ACP history")
        ~input_limit:
          (Result.get_ok
             (Agent_core.Llm_provider.Input_budget.of_agent_window
                ~model_id:runtime_id
                ~max_context_tokens:400_000))
        ~read_retained_media:None
        ~outbox_viewer:Keeper_client_tool_outbox.Unowned_only
        ~host:acp_host
        ~configured_reasoning_effort:None
        ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = keeper_name })
        ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
        ~turn_start:(Masc.Keeper_carried_front.Turn_boundary { end_atom = 0 }) ~history_front:Keeper_turn_history.starts_whole
        ~accepts_image_input:false
        ~runtime_id
        ~keeper_name
        ~pre_tool_rejects:(ref [])
        ~base_path
        ~goal:"synthetic claim probe"
        ~goal_blocks:None
        ~system_prompt:"Synthetic claim probe."
        ~tools:[]
        ~initial_messages:[]
        ~model_input_projection:None
        ~on_transmitted_model_input:transmitted
        ~hooks:None
        ~context_injector:None
        ~context:None
        ~event_bus:None
        ~raw_trace:None
        ~on_event:None
        ~config
        ()
    in
    outcome, !transmitted_count

let read_recovery ~base_path ~keeper_name =
  match S.load ~base_path ~keeper_name |> Result.map_error S.read_error_to_string with
  | Ok (Some { phase = S.Recovery_required recovery; _ }) -> recovery
  | Ok _ -> Alcotest.fail "durable recovery missing"
  | Error detail -> Alcotest.fail detail

let check_preserved ~base_path ~keeper_name ~expected error =
  let raw_error = Agent_core.Error.to_string error in
  let internal = I.Official_client_recovery_required expected in
  Alcotest.(check bool) "typed adapter payload" true
    (I.classify_masc_internal_error error = Some internal);
  let terminal = Keeper_turn_terminal.of_failure ~raw_error error in
  Alcotest.(check string) "terminal identifies local session recovery"
    "official_client_recovery_required" (Keeper_turn_terminal.code terminal);
  Alcotest.(check string) "terminal retains recovery identity"
    (I.official_client_recovery_summary expected) terminal.summary;
  (match Route.route_of_error ~boundary:Route.Masc_execution error with
   | Route.Exhausted_visible_alive
       { terminal = Route.Session_claim_refused }
       as route ->
     Alcotest.(check string)
       "local claim refusal has its own route label"
       "session_claim_refused"
       (Route.route_class_label route);
     Alcotest.(check bool)
       "local claim refusal happened before a provider response"
       false
       (Route.response_observed route)
   | _ -> Alcotest.fail "last-candidate local refusal must surface Session_claim_refused");
  (match
     Route.route_of_error ~has_backup_candidates:true ~boundary:Route.Masc_execution error
   with
   | Route.Rotate_now { rotate = Route.Admission } -> ()
   | _ ->
     Alcotest.fail
       "local recovery refusal with backup lane candidates must rotate immediately");
  let reason = Keeper_unified_turn_types.registry_failure_reason_of_terminal_reason
      ~core_error:error terminal ~raw_error ~terminal_error_origin:Keeper_unified_turn_types.Terminal_error_not_from_a_candidate in
  Alcotest.(check bool) "registry receives same typed payload" true
    (reason = Some (R.Official_client_recovery_required expected));
  let meta =
    Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name", `String keeper_name; "trace_id", `String "synthetic-trace"])
    |> ok in
  let registry_entry = R.For_testing.register ~base_path keeper_name meta in
  Fun.protect
    ~finally:(fun () -> R.For_testing.unregister ~base_path keeper_name)
    (fun () ->
      Keeper_unified_turn_failure.record_failure_observation
        ~config:(Workspace.default_config base_path) ~meta ~terminal_reason:terminal
        ~err:error ~error_text:raw_error
        ~terminal_error_origin:Keeper_unified_turn_types.Terminal_error_not_from_a_candidate;
      let count = R.get_turn_failures ~base_path keeper_name in
      Keeper_heartbeat_loop.refresh_failure_reason_after_turn
        ~registry_entry ~turn_fail_count:count;
      (match R.get ~base_path keeper_name with
       | Some { last_failure_reason = Some (R.Official_client_recovery_required payload as observed); _ } ->
         Alcotest.(check bool) "heartbeat retains typed claim refusal" true (payload = expected);
         let public =
           match (Keeper_status_bridge.runtime_blocker_surface_of_failure_reason
               ~latest_receipt:(fun () -> Masc.Keeper_execution_receipt.No_receipt)) observed with
           | Some surface ->
             Alcotest.(check string) "public local recovery class"
               "official_client_recovery_required"
               (Masc.Keeper_status_bridge.runtime_blocker_class_to_string surface.blocker_class);
             Alcotest.(check string) "public recovery identity"
               (I.official_client_recovery_summary expected) (Lazy.force surface.summary);
             `Assoc
               [ "runtime_blocker_class",
                 `String
                   (Masc.Keeper_status_bridge.runtime_blocker_class_to_string surface.blocker_class)
               ; "runtime_blocker_summary", `String (Lazy.force surface.summary) ]
           | None -> Alcotest.fail "registry failure has no public blocker"
         in
         Printf.printf "CLAIM_CAUSE_PROJECTION %s\n%!"
           (Yojson.Safe.to_string (`Assoc
              [ "keeper", `String keeper_name
              ; "cause", I.masc_internal_error_to_json internal
              ; "terminal", Keeper_turn_terminal.to_json terminal
              ; "public_status_fields", public ]))
       | _ -> Alcotest.fail "registry lost local recovery cause");
      (* The existing successful-turn reset owns clearing this observation. *)
      Alcotest.(check bool) "successful-turn reset committed" true
        (Keeper_turn_failure_streak.reset ~base_path ~keeper_name);
      match R.get ~base_path keeper_name with
      | Some entry ->
        Alcotest.(check bool) "successful turn clears current cause" true
          (Option.is_none entry.last_failure_reason)
      | None -> Alcotest.fail "registry entry disappeared")

let check_case client_kind label reason () =
  let base_path = Filename.temp_dir "official-claim-cause-" "" in
  (* A Codex Keeper's folder is made in the user config directory. *)
  Masc_test_deps.with_user_config_dir @@ fun _ ->
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    let keeper_name = "claim-probe-" ^ label in
    Masc_test_deps.declare_fixture_keeper ~base_path ~sandbox_profile:None keeper_name;
    let runtime_id = "claim-probe." ^ label in
    let marker = Filename.concat base_path "unexpected-cli-invocation" in
    let cli_path = Filename.concat base_path "never-run-client.sh" in
    write_file cli_path
      ("#!/bin/sh\n: > " ^ Filename.quote marker ^ "\nexit 97\n");
    Unix.chmod cli_path 0o700;
    let expected = S.claim ~base_path ~keeper_name ~expected:None ~client_kind
        ~owner_epoch:(S.process_epoch ()) ~runtime_id
        ~tool_surface_sha256:(S.tool_surface_sha256
          ~native_posture:Runtime_native_tools.Native_read []) ~updated_at:1. |> ok in
    ignore (S.require_recovery ~base_path ~keeper_name ~expected
      ~failure:(S.Input_rejected reason) ~detail:"synthetic rejected input"
      ~required_at:2. |> ok : S.t);
    let before = read_recovery ~base_path ~keeper_name in
    Alcotest.(check bool) "store preserves typed rejection" true
      (before.failure = S.Input_rejected reason);
    let expected_recovery : I.official_client_recovery =
      { runtime_id; recovery_id = before.recovery_id; reason }
    in
    let typed_claim_error =
      S.core_error_of_claim_error (S.Input_recovery_required expected_recovery)
    in
    check_preserved ~base_path ~keeper_name ~expected:expected_recovery typed_claim_error;
    let stored =
      match S.load ~base_path ~keeper_name |> Result.map_error S.read_error_to_string |> ok with
      | Some stored -> stored
      | None -> Alcotest.fail "stored recovery disappeared"
    in
    let expected_superseded =
      match reason with
      | S.Effect_fenced -> S.Superseding_effect_fenced
      | S.Bootstrap_floor_exceeded -> S.Superseding_bootstrap_floor_exceeded
    in
    Alcotest.(check bool) "superseded_input_rejection detects Input_rejected" true
      (S.superseded_input_rejection ~expected:(Some stored) ~client_kind ~runtime_id
       = expected_superseded);
    (match S.plan_claim ~expected:(Some stored) ~client_kind ~runtime_id with
     | Ok plan ->
       Alcotest.(check int) "auto-superseded claim opens at turn 1" 1 plan.turn_count
     | Error err ->
       Alcotest.fail ("next-turn claim did not auto-supersede Input_rejected: " ^ S.claim_error_to_string err));
    Eio_main.run (fun env ->
      Eio.Switch.run (fun sw ->
        Eio_context.with_test_env ~net:(Eio.Stdenv.net env)
          ~clock:(Eio.Stdenv.clock env) ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw
          (fun () ->
            (* Inside the scope so with_test_env restores the old env too. *)
            Eio_context.set_env env;
            let ({ Keeper_official_client_attempt.result; settled_session = settled; _ }, _) =
              run_adapter client_kind ~base_path ~keeper_name ~runtime_id ~cli_path in
            Alcotest.(check bool) "synthetic failing CLI never settles" true (Option.is_none settled);
            let error = match result with
              | Error error -> error
              | Ok _ -> Alcotest.fail "synthetic exit-97 CLI unexpectedly succeeded" in
            Alcotest.(check bool)
              "next-turn adapter run auto-supersedes instead of re-emitting Input_recovery_required"
              true
              (I.classify_masc_internal_error error
               <> Some (I.Official_client_recovery_required expected_recovery));
            (match client_kind with
             | S.Codex | S.Claude_code | S.Acp ->
               Alcotest.(check bool) "auto-superseded adapter launched fresh client process" true
                 (Sys.file_exists marker)
             | S.Antigravity -> ());
            Printf.printf "%s/%s => %s\n%!" label
              (S.recovery_failure_to_string (S.Input_rejected reason))
              (Agent_core.Error.to_string error)))))

let check_missing_declaration client_kind label () =
  let base_path = Filename.temp_dir "official-posture-" "" in
  Masc_test_deps.with_user_config_dir @@ fun _ ->
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  let keeper_name = "undeclared-" ^ label in
  let runtime_id = "probe." ^ label in
  let marker = Filename.concat base_path "invoked" in
  let cli_path = Filename.concat base_path "client" in
  write_file cli_path ("#!/bin/sh\n: > " ^ Filename.quote marker ^ "\nexit 97\n");
  Unix.chmod cli_path 0o700;
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Eio_context.with_test_env ~net:(Eio.Stdenv.net env)
    ~clock:(Eio.Stdenv.clock env) ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw @@ fun () ->
  Eio_context.set_env env;
  let outcome, transmitted =
    run_adapter client_kind ~base_path ~keeper_name ~runtime_id ~cli_path in
  (match outcome.result with
   | Error (Agent_core.Error.Config
       (Agent_core.Error.InvalidConfig { field = "keeper.tools.native"; _ })) -> ()
   | Error error -> Alcotest.fail (Agent_core.Error.to_string error)
   | Ok _ -> Alcotest.fail "turn ran with no Keeper declaration");
  Alcotest.(check int) "no input" 0 transmitted;
  Alcotest.(check bool) "no client process" false (Sys.file_exists marker);
  Alcotest.(check bool) "no durable claim" true
    (S.load ~base_path ~keeper_name = Ok None);
  Alcotest.(check bool) "no effects" true
    (outcome.effect_disposition = Keeper_provider_attempt_effect.No_effect_observed);
  Alcotest.(check bool) "adapter refused before dispatch" true
    (Keeper_official_client_attempt.dispatch_evidence outcome ~finalized:outcome.result
     = Keeper_attempt_dispatch.Rejected_before_dispatch)
;;

let check_admission_after_input () =
  let module A = Keeper_official_client_attempt in
  let refusal = Agent_core.Error.Config
      (Agent_core.Error.InvalidConfig {field="keeper.tools.native"; detail="fixture"}) in
  Eio_main.run @@ fun _ ->
  let outcome =
    A.run ~event_bus:None ~keeper_name:"retry-probe"
      (fun ~result_scope:_ { A.on_input_never_sent; _ } ->
        let _ = A.before_input ~input_started:false ~on_input_never_sent (Ok ()) in
        A.before_input ~input_started:true ~on_input_never_sent (Error refusal))
  in
  Alcotest.(check bool) "later refusal cannot retract a previous transmission" true
    (A.dispatch_evidence outcome ~finalized:outcome.result = Keeper_attempt_dispatch.Dispatched)
;;

let check_codec () =
  let cause = I.Official_client_recovery_required
      { runtime_id = "synthetic-runtime"; recovery_id = "synthetic-recovery"; reason = I.Effect_fenced } in
  let json = I.masc_internal_error_to_json cause in
  Alcotest.(check bool) "codec preserves local cause" true
    (I.parse_masc_internal_error_json json = Some cause);
  let fields = match json with `Assoc fields -> fields | _ -> assert false in
  let rejected label fields =
    Alcotest.(check bool) label true
      (Option.is_none (I.parse_masc_internal_error_json (`Assoc fields))) in
  rejected "missing recovery id rejected" (List.remove_assoc "recovery_id" fields);
  rejected "empty recovery id rejected" (("recovery_id", `String "") :: List.remove_assoc "recovery_id" fields);
  rejected "unknown reason rejected" (("reason", `String "new_reason") :: List.remove_assoc "reason" fields);
  rejected "extra field rejected" (("detail", `String "not part of contract") :: fields);
  rejected "duplicate field rejected" (("recovery_id", `String "other") :: fields)

let check_resolved_recovery_is_not_restored () =
  let base_path = Filename.temp_dir "official-claim-resolved-race-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    let keeper_name = "resolved-recovery-race" in
    let runtime_id = "resolved-recovery-runtime" in
    let claimed =
      S.claim
        ~base_path
        ~keeper_name
        ~expected:None
        ~client_kind:S.Codex
        ~owner_epoch:(S.process_epoch ())
        ~runtime_id
        ~tool_surface_sha256:
          (S.tool_surface_sha256
             ~native_posture:Runtime_native_tools.Native_read
             [])
        ~updated_at:1.
      |> ok
    in
    let held =
      S.require_recovery
        ~base_path
        ~keeper_name
        ~expected:claimed
        ~failure:(S.Input_rejected S.Effect_fenced)
        ~detail:"synthetic held recovery"
        ~required_at:2.
      |> ok
    in
    let recovery =
      match held.phase with
      | S.Recovery_required recovery -> recovery
      | S.Ready | S.Start _ | S.Active _ | S.Turn_inflight _ | S.Settled _ ->
        Alcotest.fail "fixture did not enter recovery"
    in
    let expected : I.official_client_recovery =
      { runtime_id; recovery_id = recovery.recovery_id; reason = I.Effect_fenced }
    in
    let error = I.core_error_of_masc_internal_error (I.Official_client_recovery_required expected) in
    let raw_error = Agent_core.Error.to_string error in
    let terminal = Keeper_turn_terminal.of_failure ~raw_error error in
    let _resolved, _application =
      match
        S.resolve_recovery
          ~base_path
          ~keeper_name
          ~expected:held
          ~recovery_id:recovery.recovery_id
          ~resolution:S.Restart_fresh
          ~resolved_by:"operator"
          ~resolved_at:3.
      with
      | Ok resolved -> resolved
      | Error _ -> Alcotest.fail "fixture recovery resolution failed"
    in
    let meta =
      Masc_test_deps.meta_of_json_fixture
        (`Assoc [ "name", `String keeper_name; "trace_id", `String "resolved-race" ])
      |> ok
    in
    let _entry = R.For_testing.register ~base_path keeper_name meta in
    Fun.protect
      ~finally:(fun () -> R.For_testing.unregister ~base_path keeper_name)
      (fun () ->
         Keeper_unified_turn_failure.record_failure_observation
           ~config:(Workspace.default_config base_path)
           ~meta
           ~terminal_reason:terminal
           ~err:error
           ~error_text:raw_error
           ~terminal_error_origin:Keeper_unified_turn_types.Terminal_error_not_from_a_candidate;
         match R.get ~base_path keeper_name with
         | Some { last_failure_reason = None; _ } -> ()
         | Some { last_failure_reason = Some reason; _ } ->
           Alcotest.failf
             "stale turn restored resolved recovery: %s"
             (R.failure_reason_to_string reason)
         | None -> Alcotest.fail "registry entry disappeared"))

let check_unreadable_store_preserves_recovery_cause () =
  let base_path = Filename.temp_dir "official-claim-unreadable-store-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    let keeper_name = "unreadable-recovery-store" in
    let expected : I.official_client_recovery =
      { runtime_id = "synthetic-runtime"
      ; recovery_id = "synthetic-recovery"
      ; reason = I.Effect_fenced
      }
    in
    let path = S.path ~base_path ~keeper_name |> ok in
    Fs_compat.mkdir_p (Filename.dirname path);
    write_file path "not-json\n";
    let error =
      I.core_error_of_masc_internal_error
        (I.Official_client_recovery_required expected)
    in
    let raw_error = Agent_core.Error.to_string error in
    let terminal = Keeper_turn_terminal.of_failure ~raw_error error in
    let meta =
      Masc_test_deps.meta_of_json_fixture
        (`Assoc
          [ "name", `String keeper_name
          ; "trace_id", `String "unreadable-store"
          ])
      |> ok
    in
    let _entry = R.For_testing.register ~base_path keeper_name meta in
    Fun.protect
      ~finally:(fun () -> R.For_testing.unregister ~base_path keeper_name)
      (fun () ->
        Keeper_unified_turn_failure.record_failure_observation
          ~config:(Workspace.default_config base_path)
          ~meta
          ~terminal_reason:terminal
          ~err:error
          ~error_text:raw_error
          ~terminal_error_origin:Keeper_unified_turn_types.Terminal_error_not_from_a_candidate;
        match R.get ~base_path keeper_name with
        | Some
            { last_failure_reason =
                Some (R.Official_client_recovery_required actual)
            ; _
            } ->
          Alcotest.(check bool)
            "unreadable store keeps the actionable recovery"
            true
            (actual = expected)
        | Some { last_failure_reason = Some reason; _ } ->
          Alcotest.failf
            "unreadable store replaced the recovery cause: %s"
            (R.failure_reason_to_string reason)
        | Some { last_failure_reason = None; _ } ->
          Alcotest.fail "unreadable store dropped the recovery cause"
        | None -> Alcotest.fail "registry entry disappeared"))

let check_remote_fence () =
  let cause = I.Provider_attempt_effect_fenced
      { runtime_id = "synthetic-runtime"
      ; effect_disposition = Keeper_provider_attempt_effect_core.Effect_attempted
      ; cause = I.Fenced_masc (I.Internal_contract_rejected { reason = "synthetic" }) } in
  let error = I.core_error_of_masc_internal_error cause in
  Alcotest.(check bool) "remote fence keeps its existing typed cause" true
    (I.classify_masc_internal_error error = Some cause);
  match Route.route_of_error ~boundary:Route.Masc_execution error with
  | Route.Exhausted_visible_alive
      { terminal = Route.Provider_attempt_effect_fenced Route.Fenced_effect_attempted } -> ()
  | _ -> Alcotest.fail "remote attempt fence was conflated with local claim refusal"

let () =
  Prompt_registry.set_markdown_dir (Masc_test_deps.source_path "config/prompts");
  let clients = [ S.Codex, "codex"; S.Claude_code, "claude"; S.Acp, "acp" ] in
  Alcotest.run "official-client claim cause"
    [ "typed contract", [ Alcotest.test_case "strict codec" `Quick check_codec
                        ; Alcotest.test_case "admission after input" `Quick
                            check_admission_after_input
                        ; Alcotest.test_case "remote fence stays distinct" `Quick check_remote_fence
                        ; Alcotest.test_case
                            "resolved recovery is not restored by a stale turn"
                            `Quick
                            check_resolved_recovery_is_not_restored
                        ; Alcotest.test_case
                            "unreadable store preserves the recovery cause"
                            `Quick
                            check_unreadable_store_preserves_recovery_cause ]
    ; "native admission",
      List.map (fun (client, label) ->
        Alcotest.test_case label `Quick (check_missing_declaration client label)) clients
    ; "actual adapters",
      List.concat_map (fun (client_kind, label) ->
        List.map (fun (reason, suffix) ->
          Alcotest.test_case (label ^ "/" ^ suffix) `Quick
            (check_case client_kind label reason))
          [ S.Effect_fenced, "effect-fenced"
          ; S.Bootstrap_floor_exceeded, "bootstrap-floor" ])
        clients ]

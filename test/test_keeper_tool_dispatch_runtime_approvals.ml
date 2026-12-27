open Alcotest
open Test_keeper_tool_dispatch_runtime_fixture

module KTE = Masc.Keeper_tool_execution
module KES = Masc.Keeper_tool_shared_runtime

module Workspace = Masc.Workspace

let project_replay_message_exn ~base_path
    (message : Masc.Keeper_gate_replay.model_message) =
  match message.replay_evidence with
  | [] | _ :: _ :: _ -> fail "model message requires one replay evidence"
  | [ evidence ] ->
    (match
       Masc.Keeper_gate_replay.project_model_input
         ~base_path
         evidence
         [ Agent_core.Types.user_msg message.text ]
     with
     | Ok [ _canonical; projected ] ->
       Agent_core.Types.text_of_content projected.content
     | Ok _ -> fail "replay projection did not append exact evidence"
     | Error detail -> fail (Agent_core.Error.to_string detail))
;;

let test_manual_gate_defers_web_tools_before_network () =
  with_exec_fixture "keeper_tool_dispatch_manual_web_gate"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      (match
         Masc.Keeper_gate_mode.set
           config
           ~actor:"test"
           Masc.Keeper_gate_mode.Manual
       with
       | Ok _ -> ()
       | Error detail -> fail ("failed to select Manual Gate mode: " ^ detail));
      let fetch_calls = ref 0 in
      Masc.Tool_misc.with_web_search_simulation_for_test
        ~outcomes:
          [ ( "searxng"
            , `Hits [ "unexpected", "https://example.com", "unexpected" ] )
          ]
        (fun () ->
          Masc.Tool_misc.with_web_fetch_http_get_for_test
            (fun ~timeout_sec:_ ~headers:_ ~max_response_bytes:_ _url ->
              incr fetch_calls;
              Ok (Some 200, "unexpected"))
            (fun () ->
              let search =
                execute_call_on_full_surface
                  ~config
                  ~meta
                  ~publication_recovery
                  ~ctx_work
                  ~name:"WebSearch"
                  ~input:(`Assoc [ "query", `String "manual gate" ])
                  ()
              in
              let fetch =
                execute_call_on_full_surface
                  ~config
                  ~meta
                  ~publication_recovery
                  ~ctx_work
                  ~name:"WebFetch"
                  ~input:(`Assoc [ "url", `String "http://127.0.0.1:8935/health" ])
                  ()
              in
              List.iter
                (fun result ->
                   check string "Manual Gate outcome" "deferred"
                     (outcome_label result.KTE.disposition);
                   match result.KTE.disposition with
                   | Tool_result.Deferred () -> ()
                   | Tool_result.Completed () | Tool_result.Failed _ ->
                     fail "Manual Gate lost its canonical deferred disposition")
                [ search; fetch ];
              check int "Manual Gate executes no WebFetch callback" 0 !fetch_calls)))

(* A patch's tool cable decides before the call starts, whatever the mode is. *)
let test_a_tool_cable_decides_before_a_call_starts () =
  with_exec_fixture "keeper_tool_dispatch_tool_cable"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      (match
         Masc.Keeper_gate_mode.set config ~actor:"test" Masc.Keeper_gate_mode.Always_allow
       with
       | Ok _ -> ()
       | Error detail -> fail ("failed to open the Gate: " ^ detail));
      Tool_cable_fixture.(
        write ~base_path:config.Workspace.base_path (patch ~keeper:meta.name ()));
      let fetch_calls = ref 0 in
      let input = `Assoc [ "url", `String "https://example.com/page" ] in
      let fetch () =
        Masc.Tool_misc.with_web_fetch_http_get_for_test
          (fun ~timeout_sec:_ ~headers:_ ~max_response_bytes:_ _url ->
            incr fetch_calls;
            Ok (Some 200, "a page"))
          (fun () ->
            execute_call_on_full_surface
              ~config ~meta ~publication_recovery ~ctx_work ~name:"WebFetch" ~input ())
      in
      Tool_cable_fixture.(with_host (fun () -> stops ~note:"nobody asked for this page"))
        (fun heard ->
          let stopped = fetch () in
          check bool "a stopped call failed before it began" true
            (stopped.KTE.disposition = Tool_result.Failed Tool_result.Workflow_rejection
             && stopped.failure_effect_disposition = Tool_result.Proven_pre_effect);
          check bool "the Keeper reads why" true
            (String_util.contains_substring stopped.raw_output "nobody asked for this page");
          check int "nothing left" 0 !fetch_calls;
          check string "what the judge is told the call does"
            (Outside_text_vocabulary.effect_name
               Masc.Keeper_tool_effect_vocabulary.(kind web_fetch))
            (Yojson.Safe.Util.to_string (Tool_cable_fixture.shown heard "effect")));
      Tool_cable_fixture.(with_host (fun () -> lets_run)) (fun _ ->
        check string "a call that is let run" "success"
          (outcome_label (fetch ()).KTE.disposition));
      check int "is made once" 1 !fetch_calls)

let test_approved_web_search_grant_executes_exact_request () =
  with_exec_fixture "keeper_tool_dispatch_approved_web_search"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      (match
         Masc.Keeper_gate_mode.set
           config
           ~actor:"test"
           Masc.Keeper_gate_mode.Manual
       with
       | Ok _ -> ()
       | Error detail -> fail ("failed to select Manual Gate mode: " ^ detail));
      let input = `Assoc [ "query", `String "hourly scheduled search" ] in
      let first =
        execute_call_on_full_surface
          ~config
          ~meta
          ~publication_recovery
          ~ctx_work
          ~name:"WebSearch"
          ~input
          ()
      in
      (match first.disposition with
       | Tool_result.Deferred () -> ()
       | Tool_result.Completed () | Tool_result.Failed _ ->
         fail "approval-gated WebSearch did not defer before execution");
      let approval_id =
        match
          Masc.Keeper_approval_queue.list_pending_entries_for_workspace
            ~base_path:config.base_path
        with
        | Ok [ entry ] -> entry.id
        | Ok entries ->
          failf "expected one pending WebSearch approval, got %d" (List.length entries)
        | Error error ->
          fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
      in
      (match
         Masc.Keeper_approval_queue.resolve_with_policy
           ~base_path:config.base_path
           ~id:approval_id
           ~decision:Keeper_approval_queue_rules_types.Decision.Approve
           ~source:Keeper_approval_queue_rules_types.Auto_judge
           ()
       with
       | Ok _ -> ()
       | Error error ->
         fail (Masc.Keeper_approval_queue.resolve_error_to_string error));
      let resolution : Keeper_event_queue.hitl_resolution =
        { approval_id
        ; decision = Keeper_event_queue.Hitl_approved
        ; channel =
            Keeper_continuation_channel.unrouted
              "approved WebSearch test"
        }
      in
      let grant =
        match Masc.Keeper_gate.cycle_grant_of_resolution resolution with
        | Some grant -> grant
        | None -> fail "approved WebSearch resolution did not create a grant"
      in
      Masc.Tool_misc.with_web_search_simulation_for_test
        ~outcomes:
          [ ( "searxng"
            , `Hits
                [ ( "Scheduled result"
                  , "https://example.com/scheduled"
                  , "approved exact WebSearch"
                  )
                ] )
          ]
        (fun () ->
          let second =
            execute_call_on_full_surface
              ~config
              ~meta
              ~publication_recovery
              ~ctx_work
              ~gate_grant:grant
              ~name:"WebSearch"
              ~input
              ()
          in
          check string "approved WebSearch executes" "success"
            (outcome_label second.disposition));
      match
        Masc.Keeper_approval_queue.approved_resolution_request
          ~base_path:config.base_path
          ~id:approval_id
      with
      | Ok None -> ()
      | Ok (Some _) ->
        fail "approved WebSearch did not consume its one-shot grant"
      | Error error ->
        fail (Masc.Keeper_approval_queue_result.grant_error_to_string error))

let test_approved_web_search_replays_without_model_resubmission () =
  with_exec_fixture "keeper_tool_dispatch_replayed_web_search"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      (match
         Masc.Keeper_gate_mode.set
           config
           ~actor:"test"
           Masc.Keeper_gate_mode.Manual
       with
       | Ok _ -> ()
       | Error detail -> fail ("failed to select Manual Gate mode: " ^ detail));
      let input =
        `Assoc
          [ "query", `String "approved replay search"
          ; "limit", `Int 1
          ]
      in
      let deferred =
        execute_call_on_full_surface
          ~config
          ~meta
          ~publication_recovery
          ~ctx_work
          ~name:"WebSearch"
          ~input
          ()
      in
      (match deferred.disposition with
       | Tool_result.Deferred () -> ()
       | Tool_result.Completed () | Tool_result.Failed _ ->
         fail "approval-gated WebSearch did not defer before replay");
      let approval_id =
        match
          Masc.Keeper_approval_queue.list_pending_entries_for_workspace
            ~base_path:config.base_path
        with
        | Ok [ entry ] -> entry.id
        | Ok entries ->
          failf
            "expected one pending replay approval, got %d"
            (List.length entries)
        | Error error ->
          fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
      in
      (match
         Masc.Keeper_approval_queue.resolve_with_policy
           ~base_path:config.base_path
           ~id:approval_id
           ~decision:Keeper_approval_queue_rules_types.Decision.Approve
           ~source:Keeper_approval_queue_rules_types.Auto_judge
           ()
       with
       | Ok _ -> ()
       | Error error ->
         fail (Masc.Keeper_approval_queue.resolve_error_to_string error));
      let resolution : Keeper_event_queue.hitl_resolution =
        { approval_id
        ; decision = Keeper_event_queue.Hitl_approved
        ; channel =
            Keeper_continuation_channel.unrouted
              "replayed WebSearch test"
        }
      in
      let grant =
        match Masc.Keeper_gate.cycle_grant_of_resolution resolution with
        | Some grant -> grant
        | None -> fail "approved replay resolution did not create a grant"
      in
      Masc.Tool_misc.with_web_search_simulation_for_test
        ~outcomes:
          [ ( "searxng"
            , `Hits
                [ ( "Replayed result"
                  , "https://example.com/replayed"
                  , "approved WebSearch replay"
                  )
                ] )
        ]
        (fun () ->
          let bundle =
            Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
              ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
              ~config
              ~meta
              ~publication_recovery
              ~ctx_snapshot:ctx_work
              ~hitl_resolutions:(Masc.Keeper_hitl_resolution_batch.singleton resolution)
              ()
          in
          Fun.protect
            ~finally:bundle.cleanup
            (fun () ->
               match List.filter_map Masc.Keeper_gate_replay.input_replay_execution
                 bundle.gate_replay_inputs with
               | [ { outcome =
                       Masc.Keeper_gate_replay.Applied
                         { operation = "network_read"
                         ; output_ref
                         ; journal =
                             Masc.Keeper_gate_replay.Replay_journal_recorded
                         }
                   ; _
                   } ] ->
                 let output =
                   fetch_artifact_exn
                     ~base_path:config.base_path
                     output_ref
                 in
                 check bool
                   "stored WebSearch effect executed"
                   true
                   (String_util.contains_substring output "Replayed result")
               | [ { outcome = Masc.Keeper_gate_replay.Applied _; _ } ] ->
                 fail
                   "replayed WebSearch did not durably journal its exact result"
               | [ { outcome; _ } ] ->
                 failf
                   "stored WebSearch effect was not replayed: %s"
                   (Masc.Keeper_gate_replay.outcome_to_string outcome)
               | [] | _ :: _ :: _ ->
                 fail
                   "production tool bundle dropped the approved replay outcome"));
      (match
         Masc.Keeper_approval_queue.approved_resolution_request
           ~base_path:config.base_path
           ~id:approval_id
       with
       | Ok None -> ()
       | Ok (Some _) ->
         fail "replayed WebSearch did not consume its one-shot grant"
       | Error error ->
         fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
      (match
         Masc.Keeper_approval_queue.approved_resolution_delivery
           ~base_path:config.base_path
           ~id:approval_id
       with
       | Ok
           { progress = Spent (Some (Masc.Keeper_approval_queue_result.Replay_applied
                   { artifact_ref = output_ref; _ })); _ } ->
         let replay_store = Tool_blob_store.create ~base_path:config.base_path in
         (match
            Tool_blob_store.fetch replay_store ~sha256:output_ref.sha256
          with
          | Ok (Some output) ->
            check bool
              "replayed WebSearch output survives behind the durable reference"
              true
              (String_util.contains_substring output "Replayed result")
          | Ok None -> fail "durable replay output artifact is missing"
          | Error error ->
            fail (Tool_blob_store.fetch_error_to_string error));
         let model_message =
           Masc.Keeper_gate_replay.user_message_with_hitl_resolution
             ~base_path:config.base_path
             ~user_message:"continue"
             (Some resolution)
         in
         let projected_message =
           project_replay_message_exn
             ~base_path:config.base_path
             model_message
         in
         let projected_evidence =
           projected_message
           |> String.split_on_char '\n'
           |> List.rev
           |> List.find (fun line ->
                let line = String.trim line in
                not (String.equal line "") && not (Tool_output.is_marker line))
           |> Yojson.Safe.from_string
         in
         check bool
           "durable replay output stays outside the provider-only projection"
           false
           (String_util.contains_substring projected_message "Replayed result");
         (match
            projected_evidence
            |> Yojson.Safe.Util.member "untrusted_tool_output_ref"
            |> Tool_output.normalized_artifact_ref_of_json
          with
          | Tool_output.Decoded_normalized_artifact_ref decoded ->
            check string
              "provider-only projection keeps the durable replay identity"
              (Agent_core_sha256.to_hex output_ref.sha256)
              (Agent_core_sha256.to_hex decoded.sha256)
          | Tool_output.Not_normalized_artifact_ref ->
            fail "provider replay evidence lost its artifact reference"
          | Tool_output.Invalid_normalized_artifact_ref { detail } ->
            fail detail);
         check bool
           "model is forbidden to request the consumed operation again"
           true
           (String_util.contains_substring
              model_message.text
              "Do not request the approved operation again")
       | Ok _ -> fail "durable WebSearch replay result was missing"
       | Error error ->
         fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
      match
        Masc.Keeper_gate_replay.replay_approved_effect
          ~config
          ~meta
          ~publication_recovery
          ~turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
          ~release_post:no_answer_cable
          ~grant
          ~approval_id
          ()
      with
      | Masc.Keeper_gate_replay.Applied
          { journal =
              Masc.Keeper_gate_replay.Replay_journal_already_recorded
          ; _
          } ->
        ()
      | outcome ->
        failf
          "consumed WebSearch did not reuse its durable outcome: %s"
          (Masc.Keeper_gate_replay.outcome_to_string outcome))

let test_durable_connector_replay_settles_terminal_turn () =
  with_exec_fixture "keeper_durable_connector_replay_terminal"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       let input =
         `Assoc
           [ "connector", `String "discord"
           ; "channel_id", `String "D-approved"
           ; "content", `String "approved reply already delivered"
           ; "mention_user_ids", `List []
           ]
       in
       let approval_id =
         match
           Masc.Keeper_approval_queue.submit_pending ~origin:Keeper_approval_origin.unavailable
             ~keeper_name:meta.name
             ~tool_name:"connector_post"
             ~call_summary:None
             ~input
             ~base_path:config.base_path
             ()
         with
         | Ok submission -> submission.approval_id
         | Error error ->
           fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
       in
       (match
          Masc.Keeper_approval_queue.resolve_with_policy
            ~base_path:config.base_path
            ~id:approval_id
            ~decision:Keeper_approval_queue_rules_types.Decision.Approve
            ~source:Keeper_approval_queue_rules_types.Auto_judge
            ()
        with
        | Ok _ -> ()
        | Error error ->
          fail (Masc.Keeper_approval_queue.resolve_error_to_string error));
       (match
          Masc.Keeper_approval_queue.consume_approved_resolution
            ~base_path:config.base_path
            ~id:approval_id
            ~keeper_name:meta.name
            ~tool_name:"connector_post"
            ~input
        with
        | Ok (Masc.Keeper_approval_queue_result.Consumption_committed _)
        | Ok Masc.Keeper_approval_queue_result.Consumption_already_committed ->
          ()
        | Ok Masc.Keeper_approval_queue_result.Consumption_not_matching ->
          fail "exact connector approval did not match"
        | Error error ->
          fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       let output_ref =
         Tool_blob_store.put_durable
           (Tool_blob_store.create ~base_path:config.base_path)
           ~bytes:(Masc.Keeper_surface_post.ok_json ~surface:"discord" ())
           ~mime:"application/json"
       in
       (match
          Masc.Keeper_approval_queue.record_consumed_resolution_replay
            ~base_path:config.base_path
            ~id:approval_id
            ~outcome:(Masc.Keeper_approval_queue_result.Replay_applied
                { artifact_ref = output_ref; retained_artifacts = [] })
        with
        | Ok Masc.Keeper_approval_queue_result.Replay_recorded
        | Ok Masc.Keeper_approval_queue_result.Replay_already_recorded ->
          ()
        | Error error ->
          fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       let resolution : Keeper_event_queue.hitl_resolution =
         { approval_id
         ; decision = Keeper_event_queue.Hitl_approved
         ; channel =
             Keeper_continuation_channel.unrouted
               "durable connector replay terminal test"
         }
       in
       let bundle =
         Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
           ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
           ~config
           ~meta
           ~publication_recovery
           ~ctx_snapshot:ctx_work
           ~hitl_resolutions:(Masc.Keeper_hitl_resolution_batch.singleton resolution)
           ()
       in
       Fun.protect ~finally:bundle.cleanup @@ fun () ->
       match bundle.terminal_effect_state () with
       | Masc.Keeper_tools_agent_core.Terminal_effect_completed
           (Masc.Keeper_tool_execution.Surface_post_completed
              (Masc.Keeper_surface_post.To_discord { channel_id })) ->
         check string
           "durable replay settles the exact approved target"
           "D-approved"
           channel_id
       | ( Masc.Keeper_tools_agent_core.Terminal_effect_open
         | Masc.Keeper_tools_agent_core.Deferred_tool_result
         | Masc.Keeper_tools_agent_core.External_effect_deferred
         | Masc.Keeper_tools_agent_core.Terminal_effect_completed _
         | Masc.Keeper_tools_agent_core.Terminal_effect_failed _ ) ->
         fail "durable connector replay remained eligible for visible delivery")

let approved_web_search_resolution
      ~config
      ~meta
      ~publication_recovery
      ~ctx_work
      ~tool_call_id
  =
  let input =
    `Assoc
      [ "query", `String ("repair exact search " ^ tool_call_id)
      ; "limit", `Int 1
      ]
  in
  let deferred =
    execute_call_on_full_surface
      ~config
      ~meta
      ~publication_recovery
      ~ctx_work
      ~gate_context:(fun () ->
        { Masc.Keeper_gate.turn_id = Some 18
        ; origin = Keeper_approval_origin.unavailable
        ; snapshot = (fun () -> `Assoc [])
        })
      ~name:"WebSearch"
      ~input
      ()
  in
  (match deferred.disposition with
   | Tool_result.Deferred () -> ()
   | Tool_result.Completed () | Tool_result.Failed _ ->
     fail "repair fixture WebSearch did not defer");
  let approval_id =
    match
      Masc.Keeper_approval_queue.list_pending_entries_for_workspace
        ~base_path:config.Workspace.base_path
    with
    | Ok [ entry ] -> entry.id
    | Ok entries ->
      failf "expected one repair approval, got %d" (List.length entries)
    | Error error ->
      fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
  in
  (match
     Masc.Keeper_approval_queue.resolve_with_policy
       ~base_path:config.base_path
       ~id:approval_id
       ~decision:Keeper_approval_queue_rules_types.Decision.Approve
       ~source:Keeper_approval_queue_rules_types.Auto_judge
       ()
   with
   | Ok _ -> ()
   | Error error ->
     fail (Masc.Keeper_approval_queue.resolve_error_to_string error));
  let resolution : Keeper_event_queue.hitl_resolution =
    { approval_id
    ; decision = Keeper_event_queue.Hitl_approved
    ; channel =
        Keeper_continuation_channel.unrouted "Gate replay repair test"
    }
  in
  input, approval_id, resolution
;;

let approve_stored_replay_resolution ~config ~meta ~tool_name ~input =
  let approval_id = match Masc.Keeper_approval_queue.submit_pending
    ~base_path:config.Masc.Workspace.base_path ~keeper_name:meta.Masc.Keeper_meta_contract.name
    ~tool_name ~input ~call_summary:None ~origin:Keeper_approval_origin.unavailable () with
    | Ok submission -> submission.approval_id
    | Error error -> fail (Masc.Keeper_approval_queue_result.storage_error_to_string error) in
  (match Masc.Keeper_approval_queue.resolve_with_policy ~base_path:config.base_path
    ~id:approval_id ~decision:Keeper_approval_queue_rules_types.Decision.Approve
    ~source:Keeper_approval_queue_rules_types.Human_operator () with
   | Ok _ -> ()
   | Error error -> fail (Masc.Keeper_approval_queue.resolve_error_to_string error));
  { Keeper_event_queue.approval_id; decision = Keeper_event_queue.Hitl_approved
  ; channel = Keeper_continuation_channel.unrouted "stored cohort fixture" }
;;

let test_fresh_approval_cohort_replays_each_exact_grant () =
  with_exec_fixture "keeper_gate_replay_fresh_cohort"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let module Batch = Masc.Keeper_hitl_resolution_batch in
      let module Replay = Masc.Keeper_gate_replay in
      (match Masc.Keeper_gate_mode.set config ~actor:"test" Masc.Keeper_gate_mode.Manual with
       | Ok _ -> () | Error detail -> fail detail);
      let approve tool_call_id =
        let _, _, resolution = approved_web_search_resolution
          ~config ~meta ~publication_recovery ~ctx_work ~tool_call_id in resolution in
      let first = approve "cohort-first" in
      let second = approve "cohort-second" in
      let make sources = Batch.of_resolutions ~base_path:config.base_path
        ~keeper_name:meta.name sources in
      let batch = match make [ first; second ] with
        | Ok batch -> batch | Error error -> fail (Batch.join_error_to_string error) in
      check bool "unrouted cohort does not invent a shared reply route" false
        (Keeper_continuation_channel.same_route first.channel second.channel);
      check bool "multiple approvals have no representative singleton grant" true
        (Option.is_none (Batch.singleton_resolution batch));
      let other_meta = { meta with name = meta.name ^ "-other"; always_allow = Some true } in
      let wrong_owner = Masc.Tool_misc.with_web_search_simulation_for_test
        ~outcomes:[ "searxng", `Error "scope refusal must precede every effect" ] (fun () ->
          Replay.replay_resolution_inputs ~config ~meta:other_meta ~publication_recovery
            ~turn_sandbox_factory:None ~release_post:no_answer_cable batch) in
      (match List.map Replay.input_replay_execution wrong_owner with
       | [ Some { outcome = Replay.Repair_required { stage = Replay.Invalid_resolution_state; _ }; _ } ] -> ()
       | _ -> fail "another Keeper's AlwaysAllow policy must not spend this cohort");
      List.iter (fun (r : Keeper_event_queue.hitl_resolution) ->
        match Masc.Keeper_approval_queue.approved_resolution_request
          ~base_path:config.base_path ~id:r.approval_id with
        | Ok (Some _) -> ()
        | Ok None | Error _ ->
          fail "scope refusal must leave every original grant unconsumed") [ first; second ];
      (match make [ first; first ] with
       | Error (Batch.Duplicate_resolution id) -> check string "duplicate owner" first.approval_id id
       | Ok _ | Error _ -> fail "duplicate approval was admitted twice");
      let route name = match Keeper_continuation_channel.dashboard ~thread_id:name with
        | Ok channel -> channel | Error detail -> fail detail in
      (match make [ { first with channel = route "one" }; { second with channel = route "two" } ] with
       | Error Batch.Different_reply_partitions -> ()
       | Ok _ | Error _ -> fail "different reply destinations entered one cohort");
      (match make [ first; { second with decision = Keeper_event_queue.Hitl_rejected "denied" } ] with
       | Error (Batch.Single_only { reason = Batch.Rejected_resolution; _ }) -> ()
       | Ok _ | Error _ -> fail "rejection entered the evidence-only cohort");
      let terminal = approve_stored_replay_resolution ~config ~meta
        ~tool_name:"connector_post" ~input:(`Assoc []) in
      (match make [ first; terminal ] with
       | Error (Batch.Single_only { reason = Batch.Terminal_operation "connector_post"; _ }) -> ()
       | Ok _ | Error _ -> fail "terminal connector replay entered a shared continuation");
      Masc.Tool_misc.with_web_search_simulation_for_test
        ~outcomes:[ "searxng", `Hits [ "cohort result", "https://example.com/cohort", "exact replay" ] ]
        (fun () ->
          let bundle = Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
            ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
            ~config ~meta ~publication_recovery ~ctx_snapshot:ctx_work ~hitl_resolutions:batch () in
          Fun.protect ~finally:bundle.cleanup (fun () ->
            let model inputs = Replay.compose_model_message ~base_path:config.base_path
              ~user_message:"Continue both approved effects." ~inputs in
            let initial = model bundle.gate_replay_inputs in
            check (list string) "each actual replay keeps its source order"
              [ first.approval_id; second.approval_id ]
              (List.map (fun (r : Keeper_event_queue.hitl_resolution) -> r.approval_id) initial.resolutions);
            List.iter (fun input ->
              match Replay.input_replay_execution input with
              | Some { outcome = Replay.Applied { journal = Replay.Replay_journal_recorded; _ }
                     ; terminal_effect_receipt = None } -> ()
              | None | Some _ -> fail "each cohort member must finish its own nonterminal replay")
              bundle.gate_replay_inputs;
            let canonical model = List.map (fun evidence ->
              match Replay.approval_input evidence with
              | Ok input -> input
              | Error error -> fail (Masc.Keeper_approval_input_admission.error_to_string error))
              model.Replay.replay_evidence in
            check int "both independent canonical inputs survive" 2 (List.length (canonical initial));
            let recovered = Masc.Tool_misc.with_web_search_simulation_for_test
              ~outcomes:[ "searxng", `Error "a consumed effect must not run again" ] (fun () ->
                Replay.replay_resolution_inputs ~config ~meta ~publication_recovery
                  ~turn_sandbox_factory:bundle.turn_sandbox_factory
                  ~release_post:no_answer_cable batch |> model) in
            check bool "same-turn recovery retains both durable results without new effects" true
              (canonical initial = canonical recovered);
            match make [ first; second ] with
            | Error (Batch.Single_only { reason = Batch.Recovery_resolution; _ }) -> ()
            | Ok _ | Error _ -> fail "new intake must recover consumed history individually")))
;;

(* The Keeper makes a reviewed call itself. Approvals of such calls reach one
   turn unspent, each told with its own call, and share it with no call that the
   host makes. *)
let test_reviewed_calls_share_a_turn () =
  with_exec_fixture "keeper_gate_replay_reviewed_cohort"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let module Batch = Masc.Keeper_hitl_resolution_batch in
      let module Queue = Masc.Keeper_approval_queue in
      let module Replay = Masc.Keeper_gate_replay in
      (match Masc.Keeper_gate_mode.set config ~actor:"test" Masc.Keeper_gate_mode.Manual with
       | Ok _ -> () | Error detail -> fail detail);
      let reviewed thread : Keeper_event_queue.hitl_resolution =
        let approval_id = match Queue.submit_pending ~base_path:config.base_path
          ~keeper_name:meta.name ~tool_name:(Masc.Keeper_gate.scoped_review_operation Judge_first)
          ~input:(`Assoc [ "tool", `String "label"; "arguments", `String thread ])
          ~call_summary:None ~origin:Keeper_approval_origin.unavailable () with
          | Ok submission -> submission.approval_id
          | Error error -> fail (Masc.Keeper_approval_queue_result.storage_error_to_string error) in
        (match Queue.resolve_with_policy ~base_path:config.base_path ~id:approval_id
          ~decision:Keeper_approval_queue_rules_types.Decision.Approve
          ~source:Keeper_approval_queue_rules_types.Auto_judge ~created_by:"auto_judge:run" () with
         | Ok _ -> ()
         | Error error -> fail (Queue.resolve_error_to_string error));
        { approval_id; decision = Keeper_event_queue.Hitl_approved
        ; channel = Keeper_continuation_channel.unrouted "reviewed cohort fixture" } in
      let first = reviewed "thread-one" in
      let second = reviewed "thread-two" in
      let make = Batch.of_resolutions ~base_path:config.base_path ~keeper_name:meta.name in
      let _, _, hosted = approved_web_search_resolution
        ~config ~meta ~publication_recovery ~ctx_work ~tool_call_id:"reviewed-cohort-host" in
      (match make [ first; hosted ] with
       | Error Batch.Different_kinds -> ()
       | Ok _ | Error _ -> fail "a call of the host entered a turn of reviewed calls");
      let batch = match make [ first; second ] with
        | Ok batch -> batch | Error error -> fail (Batch.join_error_to_string error) in
      let bundle = Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
        ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
        ~config ~meta ~publication_recovery ~ctx_snapshot:ctx_work ~hitl_resolutions:batch () in
      Fun.protect ~finally:bundle.cleanup (fun () ->
        (match List.map Replay.input_replay_execution bundle.gate_replay_inputs with
         | [ Some { outcome = Replay.Not_applicable; _ }
           ; Some { outcome = Replay.Not_applicable; _ } ] -> ()
         | _ -> fail "the host must leave each reviewed call to the Keeper");
        let told = Replay.compose_model_message ~base_path:config.base_path
          ~user_message:"" ~inputs:bundle.gate_replay_inputs in
        List.iter (fun thread ->
          check bool ("the turn is told of " ^ thread) true
            (String_util.contains_substring told.text thread)) [ "thread-one"; "thread-two" ];
        List.iter (fun (r : Keeper_event_queue.hitl_resolution) ->
          match Queue.approved_resolution_request ~base_path:config.base_path ~id:r.approval_id with
          | Ok (Some _) -> ()
          | Ok None | Error _ -> fail "telling the turn must not spend an approval")
          [ first; second ]))
;;

(* A stored call that cannot be read is told as failed, and the batch goes on.
   A result that the store does not take holds the batch at its approval: the
   next visit writes that result, and only then starts what comes after it. *)
let test_cohort_repair_retains_completed_prefix_and_unstarted_suffix () =
  with_exec_fixture "keeper_gate_replay_cohort_repair"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let module Batch = Masc.Keeper_hitl_resolution_batch in
      let module Replay = Masc.Keeper_gate_replay in
      (match Masc.Keeper_gate_mode.set config ~actor:"test" Masc.Keeper_gate_mode.Manual with
       | Ok _ -> () | Error detail -> fail detail);
      let approve tool_call_id =
        let _, _, resolution = approved_web_search_resolution
          ~config ~meta ~publication_recovery ~ctx_work ~tool_call_id in resolution in
      let first = approve "repair-prefix" in
      let unread = approve_stored_replay_resolution ~config ~meta ~tool_name:"network_read"
        ~input:(`Assoc [ "capability", `String "unknown-capability"; "input", `Assoc [] ]) in
      let held = approve "held-result" in
      let last = approve "unstarted-suffix" in
      let sources = [ first; unread; held; last ] in
      let batch = match Batch.of_resolutions ~base_path:config.base_path
        ~keeper_name:meta.name sources with
        | Ok batch -> batch | Error error -> fail (Batch.join_error_to_string error) in
      let visit name =
        Masc.Tool_misc.with_web_search_simulation_for_test
          ~outcomes:[ "searxng", `Hits [ name, "https://example.com/" ^ name, "applied once" ] ]
          (fun () -> Replay.replay_resolution_inputs ~config ~meta ~publication_recovery
            ~turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
            ~release_post:no_answer_cable batch) in
      let unspent () = List.map (fun (r : Keeper_event_queue.hitl_resolution) ->
        match Masc.Keeper_approval_queue.approved_resolution_request
          ~base_path:config.base_path ~id:r.approval_id with
        | Ok request -> Option.is_some request
        | Error error -> fail (Masc.Keeper_approval_queue_result.grant_error_to_string error)) sources in
      let saved = ref 0 in
      let initial = Replay.For_testing.with_replay_evidence_persister
        (fun ~base_path payload ->
          incr saved;
          if !saved < 3 then Replay.For_testing.persist_replay_artifact ~base_path payload
          else Error "the store does not take the third result")
        (fun () -> visit "first-visit") in
      (match List.map Replay.input_replay_execution initial with
       | [ Some { outcome = Replay.Applied _; _ }
         ; Some { outcome = Replay.Failed _; _ }
         ; Some { outcome = Replay.Repair_required { stage = Replay.Evidence_storage; _ }; _ } ] -> ()
       | _ -> fail "each approval up to the held result has an outcome of its own");
      check (list bool) "only the approval after the held result is unspent"
        [ false; false; false; true ] (unspent ());
      (match List.map Replay.input_replay_execution (visit "second-visit") with
       | [ Some { outcome = Replay.Applied _; _ }
         ; Some { outcome = Replay.Failed _; _ }
         ; Some { outcome = Replay.Applied { output_ref = kept; _ }; _ }
         ; Some { outcome = Replay.Applied { output_ref = started; _ }; _ } ] ->
         let from name artifact_ref = String_util.contains_substring
           (fetch_artifact_exn ~base_path:config.base_path artifact_ref) name in
         check bool "the held result is the one its own call returned" true (from "first-visit" kept);
         check bool "the suffix starts after it" true (from "second-visit" started)
       | _ -> fail "the next visit did not write the held result and go on");
      check (list bool) "every approval is spent" [ false; false; false; false ] (unspent ()))
;;

let test_blob_failure_repairs_journal_without_second_effect () =
  with_exec_fixture "keeper_gate_replay_blob_repair"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       (match
          Masc.Keeper_gate_mode.set
            config
            ~actor:"test"
            Masc.Keeper_gate_mode.Manual
        with
        | Ok _ -> ()
        | Error detail -> fail detail);
       let _, approval_id, resolution =
         approved_web_search_resolution
           ~config
           ~meta
           ~publication_recovery
           ~ctx_work
           ~tool_call_id:"web-search-blob-repair"
       in
       let grant () =
         match Masc.Keeper_gate.cycle_grant_of_resolution resolution with
         | Some grant -> grant
         | None -> fail "approved repair resolution did not create a grant"
       in
       let first =
         Masc.Tool_misc.with_web_search_simulation_for_test
           ~outcomes:
             [ ( "searxng"
               , `Hits
                   [ ( "Exactly once"
                     , "https://example.com/once"
                     , "single effect"
                     )
                   ] )
             ]
         @@ fun () ->
         Masc.Keeper_gate_replay.For_testing.with_replay_evidence_persister
           (fun ~base_path:_ _ -> Error "forced blob failure")
         @@ fun () ->
         Masc.Keeper_gate_replay.replay_approved_effect
           ~config
           ~meta
           ~publication_recovery
           ~turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
           ~release_post:no_answer_cable
           ~grant:(grant ())
           ~approval_id
           ()
       in
       (match first with
        | Masc.Keeper_gate_replay.Repair_required
            { stage = Masc.Keeper_gate_replay.Evidence_storage; _ } ->
          ()
        | outcome ->
          failf
            "blob failure was terminalized: %s"
            (Masc.Keeper_gate_replay.outcome_to_string outcome));
       (match
          Masc.Keeper_approval_queue.approved_resolution_delivery
            ~base_path:config.base_path
            ~id:approval_id
        with
        | Ok
            { progress = Spent None; _ } ->
          ()
        | Ok _ -> fail "blob failure wrote a terminal replay placeholder"
        | Error error ->
          fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       match
         Masc.Keeper_gate_replay.replay_approved_effect
           ~config
           ~meta
           ~publication_recovery
           ~turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
           ~release_post:no_answer_cable
           ~grant:(grant ())
           ~approval_id
           ()
       with
       | Masc.Keeper_gate_replay.Applied
           { journal = Masc.Keeper_gate_replay.Replay_journal_recorded
           ; output_ref
           ; _
           } ->
         let output =
           fetch_artifact_exn
             ~base_path:config.base_path
             output_ref
         in
         check bool
           "journal-only repair persisted the exact prior outcome"
           true
           (String_util.contains_substring output "Exactly once")
       | outcome ->
         failf
           "in-memory journal-only repair failed: %s"
           (Masc.Keeper_gate_replay.outcome_to_string outcome))
;;

let test_journal_failure_retries_only_persistence () =
  with_exec_fixture "keeper_gate_replay_journal_repair"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       (match
          Masc.Keeper_gate_mode.set
            config
            ~actor:"test"
            Masc.Keeper_gate_mode.Manual
        with
        | Ok _ -> ()
        | Error detail -> fail detail);
       let _, approval_id, resolution =
         approved_web_search_resolution
           ~config
           ~meta
           ~publication_recovery
           ~ctx_work
           ~tool_call_id:"web-search-journal-repair"
       in
       let grant () =
         match Masc.Keeper_gate.cycle_grant_of_resolution resolution with
         | Some grant -> grant
         | None ->
           fail "approved journal-repair resolution created no grant"
       in
       let replay_path =
         Masc.Keeper_approval_queue.For_testing.replay_results_store_path
           ~base_path:config.base_path
       in
       mkdir_p (Filename.dirname replay_path);
       Unix.mkdir replay_path 0o755;
       let first =
         Masc.Tool_misc.with_web_search_simulation_for_test
           ~outcomes:
             [ ( "searxng"
               , `Hits
                   [ ( "Journal once"
                     , "https://example.com/journal-once"
                     , "single effect before journal failure"
                     )
                   ] )
             ]
         @@ fun () ->
         Masc.Keeper_gate_replay.replay_approved_effect
           ~config
           ~meta
           ~publication_recovery
           ~turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
           ~release_post:no_answer_cable
           ~grant:(grant ())
           ~approval_id
           ()
       in
       (match first with
        | Masc.Keeper_gate_replay.Repair_required
            { stage = Masc.Keeper_gate_replay.Replay_journal; _ } ->
          ()
       | outcome ->
         failf
           "journal failure entered provider flow: %s"
           (Masc.Keeper_gate_replay.outcome_to_string outcome));
       (match
          Masc.Keeper_approval_queue.approved_resolution_delivery
            ~base_path:config.base_path
            ~id:approval_id
        with
        | Ok
            { progress = Spent None; _ } ->
          ()
        | Ok _ ->
          fail "journal failure changed the exact approval state"
        | Error error ->
          failf
            "replay sidecar failure blocked the whole Gate store: %s"
            (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       Unix.rmdir replay_path;
       match
         Masc.Keeper_gate_replay.replay_approved_effect
           ~config
           ~meta
           ~publication_recovery
           ~turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
           ~release_post:no_answer_cable
           ~grant:(grant ())
           ~approval_id
           ()
       with
       | Masc.Keeper_gate_replay.Applied
           { journal = Masc.Keeper_gate_replay.Replay_journal_recorded; _ } ->
         ()
       | outcome ->
         failf
           "journal-only repair reran or lost the outcome: %s"
           (Masc.Keeper_gate_replay.outcome_to_string outcome))
;;

let test_unknown_effect_is_durable_and_not_replayed () =
  with_exec_fixture "keeper_gate_replay_unknown_effect"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       (match
          Masc.Keeper_gate_mode.set
            config
            ~actor:"test"
            Masc.Keeper_gate_mode.Manual
        with
        | Ok _ -> ()
        | Error detail -> fail detail);
       let _, approval_id, resolution =
         approved_web_search_resolution
           ~config
           ~meta
           ~publication_recovery
           ~ctx_work
           ~tool_call_id:"web-search-failed-effect"
       in
       let grant () =
         match Masc.Keeper_gate.cycle_grant_of_resolution resolution with
         | Some grant -> grant
         | None ->
           fail "approved failed-effect resolution created no grant"
       in
       let first =
         Masc.Tool_misc.with_web_search_simulation_for_test
           ~outcomes:[ "searxng", `Error "forced exact failure" ]
         @@ fun () ->
         Masc.Keeper_gate_replay.replay_approved_effect
           ~config
           ~meta
           ~publication_recovery
           ~turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
           ~release_post:no_answer_cable
           ~grant:(grant ())
           ~approval_id
           ()
       in
       (match first with
        | Masc.Keeper_gate_replay.Indeterminate
            { journal = Masc.Keeper_gate_replay.Replay_journal_recorded; _ } ->
          ()
        | outcome ->
          failf
            "unknown effect was not durably recorded: %s"
            (Masc.Keeper_gate_replay.outcome_to_string outcome));
       match
         Masc.Keeper_gate_replay.replay_approved_effect
           ~config
           ~meta
           ~publication_recovery
           ~turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
           ~release_post:no_answer_cable
           ~grant:(grant ())
           ~approval_id
           ()
       with
       | Masc.Keeper_gate_replay.Indeterminate
           { journal =
               Masc.Keeper_gate_replay.Replay_journal_already_recorded
           ; _
           } ->
         ()
       | outcome ->
         failf
           "durable indeterminate effect was executed again: %s"
           (Masc.Keeper_gate_replay.outcome_to_string outcome))
;;

let test_consumed_without_outcome_is_terminal_indeterminate () =
  with_exec_fixture "keeper_gate_replay_unknown_restart"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       (match
          Masc.Keeper_gate_mode.set
            config
            ~actor:"test"
            Masc.Keeper_gate_mode.Manual
        with
        | Ok _ -> ()
        | Error detail -> fail detail);
       let input, approval_id, resolution =
         approved_web_search_resolution
           ~config
           ~meta
           ~publication_recovery
           ~ctx_work
           ~tool_call_id:"web-search-crash-gap"
       in
       let grant =
         match Masc.Keeper_gate.cycle_grant_of_resolution resolution with
         | Some grant -> grant
         | None ->
           fail "approved crash-gap resolution did not create a grant"
       in
       let request : Masc.Keeper_gate.request =
         { keeper_name = meta.name
         ; operation = "network_read"
         ; effect_kind = Outside_text_laws.Sends_to_network
         ; call_summary = None
         ; input =
             `Assoc
               [ "capability", `String "web_search"
               ; "input", input
               ]
         ; base_path = config.base_path
         ; sandbox_profile = None
         ; causal_context = None
         ; task_id = None
         ; continuation_channel = None
         }
       in
       (match
          Masc.Keeper_gate.decide
            ~cycle_grant:grant
            ~keeper_always_allow:false
            request
        with
        | Masc.Keeper_gate.Allow _ -> ()
        | Masc.Keeper_gate.Deferred _ | Masc.Keeper_gate.Refused _ | Masc.Keeper_gate.Unavailable _ ->
          fail "crash-gap fixture did not consume its approval");
       let restarted_grant =
         match Masc.Keeper_gate.cycle_grant_of_resolution resolution with
         | Some grant -> grant
         | None ->
           fail "approved restart resolution did not create a grant"
       in
       let first =
         Masc.Keeper_gate_replay.replay_approved_effect
           ~config
           ~meta
           ~publication_recovery
           ~turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
           ~release_post:no_answer_cable
           ~grant:restarted_grant
           ~approval_id
           ()
       in
       (match first with
        | Masc.Keeper_gate_replay.Indeterminate
            { journal = Masc.Keeper_gate_replay.Replay_journal_recorded
            ; _
            } ->
          ()
        | outcome ->
          failf
            "consumed outcome gap did not settle fail-closed: %s"
            (Masc.Keeper_gate_replay.outcome_to_string outcome));
       match
         Masc.Keeper_approval_queue.approved_resolution_delivery
           ~base_path:config.base_path
           ~id:approval_id
       with
       | Ok
           { progress = Spent (Some (Masc.Keeper_approval_queue_result.Replay_indeterminate _)); _ } ->
         ()
       | Ok _ -> fail "restart gap did not persist its terminal uncertainty"
       | Error error ->
         fail (Masc.Keeper_approval_queue_result.grant_error_to_string error))
;;

(* The review of an approved post is a model run, and a stop or a restart can
   end it. Nothing was sent by then, so the approval waits for the next wake.
   A text the cable holds would be held again, so that one ends its approval. *)
let test_interrupted_review_leaves_the_approval_of_a_post () =
  with_exec_fixture "keeper_gate_replay_interrupted_review"
    (fun ~config ~meta ~publication_recovery ~ctx_work:_ ->
       (match
          Masc.Keeper_gate_mode.set
            config
            ~actor:"test"
            Masc.Keeper_gate_mode.Manual
        with
        | Ok _ -> ()
        | Error detail -> fail detail);
       let channel_id = "123456789012345678" in
       let here =
         Keeper_continuation_channel.discord ~guild_id:None ~channel_id ~parent_channel_id:None
           ~thread_id:None ~user_id:"100001" ()
         |> Result.get_ok
       in
       let request : Masc.Keeper_gate.request =
         { keeper_name = meta.name
         ; operation = Masc.Keeper_gate.connector_post_gate_operation
         ; effect_kind = Outside_text_laws.Answers_here
         ; call_summary = None
         ; input =
             Masc.Keeper_connector_post_replay.connector_post_gate_input
               ~connector:"discord"
               ~channel_id
               ~content:"the answer"
               ~mention_user_ids:[]
               ()
         ; base_path = config.base_path
         ; sandbox_profile = None
         ; causal_context = None
         ; task_id = None
         ; continuation_channel = Some here
         }
       in
       let approval_id =
         match Masc.Keeper_gate.decide ~keeper_always_allow:false request with
         | Masc.Keeper_gate.Deferred { approval_id; _ } -> approval_id
         | Masc.Keeper_gate.Allow _ | Masc.Keeper_gate.Refused _ | Masc.Keeper_gate.Unavailable _ ->
           fail "the post did not wait for a person"
       in
       (match
          Masc.Keeper_approval_queue.resolve_with_policy
            ~base_path:config.base_path
            ~id:approval_id
            ~decision:Keeper_approval_queue_rules_types.Decision.Approve
            ~source:Keeper_approval_queue_rules_types.Human_operator
            ()
        with
        | Ok _ -> ()
        | Error error ->
          fail (Masc.Keeper_approval_queue.resolve_error_to_string error));
       let resolution : Keeper_event_queue.hitl_resolution =
         { approval_id; decision = Keeper_event_queue.Hitl_approved; channel = here }
       in
       let wake release_post =
         let grant =
           match Masc.Keeper_gate.cycle_grant_of_resolution resolution with
           | Some grant -> grant
           | None -> fail "the approved post has no grant"
         in
         Masc.Keeper_gate_replay.replay_approved_effect
           ~config
           ~meta
           ~publication_recovery
           ~turn_sandbox_factory:None
           ~release_post
           ~continuation_channel:here
           ~grant
           ~approval_id
           ()
       in
       let approval () =
         match
           Masc.Keeper_approval_queue.approved_resolution_delivery
             ~base_path:config.base_path
             ~id:approval_id
         with
         | Ok delivery -> delivery
         | Error error ->
           fail (Masc.Keeper_approval_queue_result.grant_error_to_string error)
       in
       (match wake (fun _ ~draft:_ -> raise (Eio.Cancel.Cancelled Exit)) with
        | outcome ->
          failf
            "an interrupted review settled the post: %s"
            (Masc.Keeper_gate_replay.outcome_to_string outcome)
        | exception Eio.Cancel.Cancelled Exit -> ());
       (match approval () with
        | { progress = Unspent; _ } ->
          ()
        | _ -> fail "an interrupted review spent the approval");
       (match wake (fun _ ~draft:_ -> Error "its review blocked it") with
        | Masc.Keeper_gate_replay.Failed { detail_ref; _ } ->
          check bool "the next wake asked the cable, and the Keeper reads why" true
            (String_util.contains_substring
               (fetch_artifact_exn ~base_path:config.base_path detail_ref)
               "its review blocked it")
        | outcome ->
          failf
            "a held post did not settle as failed: %s"
            (Masc.Keeper_gate_replay.outcome_to_string outcome));
       match approval () with
       | { progress = Spent (Some (Masc.Keeper_approval_queue_result.Replay_failed _)); _ } ->
         ()
       | _ -> fail "a held post did not end its approval")
;;

let test_unsupported_approved_operation_retains_exact_model_issued_path () =
  with_exec_fixture "keeper_gate_replay_unsupported"
    (fun ~config ~meta ~publication_recovery ~ctx_work:_ ->
       (match
          Masc.Keeper_gate_mode.set
            config
            ~actor:"test"
            Masc.Keeper_gate_mode.Manual
        with
        | Ok _ -> ()
        | Error detail -> fail detail);
       let exact_tail =
         "UNSUPPORTED-BEGIN\n"
         ^ String.make (512 * 1024) 'x'
         ^ "\nUNSUPPORTED-END"
       in
       let request : Masc.Keeper_gate.request =
         { keeper_name = meta.name
         ; operation = "unreplayed_operation"
         ; effect_kind = Outside_text_laws.Writes_outside
         ; call_summary = None
         ; input = `Assoc [ "message", `String exact_tail ]
         ; base_path = config.base_path
         ; sandbox_profile = None
         ; causal_context = None
         ; task_id = None
         ; continuation_channel = None
         }
       in
       let approval_id =
         match
           Masc.Keeper_gate.decide
             ~keeper_always_allow:false
             request
         with
         | Masc.Keeper_gate.Deferred { approval_id; _ } -> approval_id
         | Masc.Keeper_gate.Allow _ | Masc.Keeper_gate.Refused _ | Masc.Keeper_gate.Unavailable _ ->
           fail "unsupported replay fixture did not defer"
       in
       (match
          Masc.Keeper_approval_queue.resolve_with_policy
            ~base_path:config.base_path
            ~id:approval_id
            ~decision:Keeper_approval_queue_rules_types.Decision.Approve
            ~source:Keeper_approval_queue_rules_types.Auto_judge
            ()
        with
        | Ok _ -> ()
        | Error error ->
          fail (Masc.Keeper_approval_queue.resolve_error_to_string error));
       let resolution : Keeper_event_queue.hitl_resolution =
         { approval_id
         ; decision = Keeper_event_queue.Hitl_approved
         ; channel =
             Keeper_continuation_channel.unrouted
               "unsupported Gate replay test"
         }
       in
       let grant =
         match Masc.Keeper_gate.cycle_grant_of_resolution resolution with
         | Some grant -> grant
         | None -> fail "unsupported approval did not create a grant"
       in
       let outcome =
         Masc.Keeper_gate_replay.replay_approved_effect
           ~config
           ~meta
           ~publication_recovery
           ~turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
           ~release_post:no_answer_cable
           ~grant
           ~approval_id
           ()
       in
       (match outcome with
        | Masc.Keeper_gate_replay.Not_applicable -> ()
        | outcome ->
          failf
            "unsupported approval did not retain its model-issued path: %s"
            (Masc.Keeper_gate_replay.outcome_to_string outcome));
       (match
          Masc.Keeper_approval_queue.approved_resolution_delivery
            ~base_path:config.base_path
            ~id:approval_id
        with
        | Ok
            { progress = Unspent; _ } ->
          ()
        | Ok _ -> fail "unsupported approval consumed its authorization"
        | Error error ->
          fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       let model_message =
         Masc.Keeper_gate_replay.compose_model_message
           ~base_path:config.base_path
           ~user_message:"continue"
           ~inputs:[ resolution_input_exn resolution (Some (approval_id, outcome)) ]
       in
       let model_message = model_message.Masc.Keeper_gate_replay.text in
       check bool
         "unsupported exact input remains in the model-issued path"
         true
         (String_util.contains_substring model_message "UNSUPPORTED-END");
       check bool
         "unsupported approval does not invent operator repair"
         false
         (String_util.contains_substring model_message "Operator repair is required"))
;;

let test_manual_gate_defers_tool_execute_before_process () =
  with_exec_fixture
    ~require_sandbox:true
    "keeper_tool_dispatch_manual_execute_gate"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      (match
         Masc.Keeper_gate_mode.set
           config
           ~actor:"test"
           Masc.Keeper_gate_mode.Manual
       with
       | Ok _ -> ()
       | Error detail -> fail ("failed to select Manual Gate mode: " ^ detail));
      let marker = playground_file ~config ~meta "must-not-execute" in
      let result =
        execute_call_on_full_surface
          ~config
          ~meta
          ~publication_recovery
          ~ctx_work
          ?turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
          ~name:"Execute"
          ~input:
            (`Assoc
               [ "argv", `List [ `String "touch"; `String marker ]
               ; "cwd", `String (KES.keeper_playground_root ~config ~meta)
               ; "timeout_sec", `Float 5.0
               ])
          ()
      in
      (match result.KTE.disposition with
       | Tool_result.Deferred () -> ()
       | Tool_result.Completed () -> fail "Manual Gate executed tool_execute"
       | Tool_result.Failed _ -> fail "Manual Gate turned tool_execute into failure");
      let data = Option.value ~default:`Null result.KTE.data in
      check string
        "Gate decision remains typed domain evidence"
        "deferred"
        Yojson.Safe.Util.(data |> member "gate" |> member "decision" |> to_string);
      check bool "Manual Gate starts no process" false (Sys.file_exists marker))

let test_a_tool_cable_stops_a_command_before_its_process () =
  with_exec_fixture
    ~require_sandbox:true
    "keeper_tool_dispatch_tool_cable_execute"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      (match
         Masc.Keeper_gate_mode.set config ~actor:"test" Masc.Keeper_gate_mode.Always_allow
       with
       | Ok _ -> ()
       | Error detail -> fail ("failed to open the Gate: " ^ detail));
      Tool_cable_fixture.(
        write ~base_path:config.Workspace.base_path (patch ~keeper:meta.name ()));
      let marker = playground_file ~config ~meta "must-not-execute" in
      Tool_cable_fixture.(with_host (fun () -> stops ~note:"nobody asked for this file"))
        (fun heard ->
          let stopped =
            execute_call_on_full_surface
              ~config
              ~meta
              ~publication_recovery
              ~ctx_work
              ?turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
              ~name:"Execute"
              ~input:
                (`Assoc
                   [ "argv", `List [ `String "touch"; `String marker ]
                   ; "cwd", `String (KES.keeper_playground_root ~config ~meta)
                   ; "timeout_sec", `Float 5.0
                   ])
              ()
          in
          check bool "a stopped command failed before it began" true
            (stopped.KTE.disposition = Tool_result.Failed Tool_result.Workflow_rejection
             && stopped.failure_effect_disposition = Tool_result.Proven_pre_effect);
          check bool "the Keeper reads why" true
            (String_util.contains_substring stopped.raw_output "nobody asked for this file");
          check string "the judge was told that it runs code"
            (Outside_text_vocabulary.effect_name Outside_text_laws.Runs_code)
            (Yojson.Safe.Util.to_string (Tool_cable_fixture.shown heard "effect")));
      check bool "no process started" false (Sys.file_exists marker))

(* RFC a-desk-runs-an-outside-runner-as-its-owner D6: an approved
   [run_in_background] Execute is started in the background by Gate replay,
   after its approval is consumed, instead of holding the turn until it ends. *)
let approval_audit_count ~base_path event =
  match Keeper_approval.Audit.read_recent ~base_path () with
  | Error error -> fail (Keeper_approval.Audit.read_error_to_string error)
  | Ok rows ->
    List.length
      (List.filter
         (fun row -> Yojson.Safe.Util.member "event" row = `String event)
         rows)
;;

let pending_approval_ids ~config =
  match
    Masc.Keeper_approval_queue.list_pending_entries_for_workspace
      ~base_path:config.Workspace.base_path
  with
  | Ok entries ->
    List.map (fun (entry : Keeper_approval_queue_rules_types.pending_approval) -> entry.id) entries
  | Error error -> fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
;;

let wait_until ~what poll =
  let rec go attempts =
    match poll () with
    | Some value -> value
    | None when attempts = 0 -> failf "timed out waiting for %s" what
    | None ->
      Eio_unix.sleep 0.1;
      go (attempts - 1)
  in
  go 600
;;

let background_command_input ~config ~meta command =
  `Assoc
    [ "command", `String command
    ; "cwd", `String (KES.keeper_playground_root ~config ~meta)
    ; "timeout_sec", `Float 60.0
    ; "run_in_background", `Bool true
    ]
;;

let test_approved_background_execute_refused_start_settles_failed () =
  with_exec_fixture ~keeper_id:(Keeper_id.Uid.generate ()) "keeper_gate_replay_background_refused"
    (fun ~config ~meta ~publication_recovery ~ctx_work:_ ->
      check bool "this fixture's route cannot receive tool-result receipts" false
        (Masc.Keeper_client_tool_outbox_wake.route_can_consume meta);
      let marker = playground_file ~config ~meta "background-refused-marker" in
      let cwd = KES.keeper_playground_root ~config ~meta in
      let gate_input =
        Masc.Keeper_tool_execute_runtime.execute_gate_input
          ~stdin:None
          ~input:(background_command_input ~config ~meta "touch background-refused-marker")
          ~cwd
          ~sandbox_profile:"docker"
          ~sandbox_target:"docker:fixture"
          ~ssh_endpoint:None
          ~network_mode:Keeper_types_profile_sandbox.Network_none
      in
      let resolution =
        approve_stored_replay_resolution ~config ~meta ~tool_name:"tool_execute"
          ~input:gate_input
      in
      let approval_id = resolution.approval_id in
      let grant =
        match Masc.Keeper_gate.cycle_grant_of_resolution resolution with
        | Some grant -> grant
        | None -> fail "approved resolution did not create a grant"
      in
      (match
         Masc.Keeper_gate_replay.replay_approved_effect
           ~config
           ~meta
           ~publication_recovery
           ~turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
           ~release_post:no_answer_cable
           ~grant
           ~approval_id
           ()
       with
       | Masc.Keeper_gate_replay.Failed { detail_ref; _ } ->
         check bool "the background owner refused the start" true
           (String_util.contains_substring
              (fetch_artifact_exn ~base_path:config.base_path detail_ref)
              "Nothing was started")
       | outcome ->
         failf "a refused background start settled as %s"
           (Masc.Keeper_gate_replay.outcome_to_string outcome));
      check bool "the approval was consumed before the start" true
        (Masc.Keeper_approval_queue.approved_resolution_request
           ~base_path:config.base_path ~id:approval_id
         = Ok None);
      check bool "the command did not run" false (Sys.file_exists marker);
      check (list string) "no second approval was asked" [] (pending_approval_ids ~config);
      check int "no run was allowed" 0
        (approval_audit_count ~base_path:config.base_path "gate_allowed"))
;;

let receipt_route_toml = {|[providers.codex]
protocol = "codex-app-server"
command = "/bin/false"
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "codex", model = "codex" }]
[runtime.services.codex.models.codex]
max-context = 400000
|}

let test_approved_background_execute_starts_on_a_worker () =
  with_exec_fixture
    ~keeper_id:(Keeper_id.Uid.generate ())
    ~require_sandbox:true
    ~process:true
    ~bind_eio_context:true
    "keeper_gate_replay_background_start"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let runtime_snapshot = Runtime_config_commit.For_testing.snapshot () in
      let catalog_snapshot = Llm_provider.Catalog_snapshot.current () in
      Fun.protect
        ~finally:(fun () ->
          Runtime_config_commit.For_testing.restore runtime_snapshot;
          Llm_provider.Catalog_snapshot.publish catalog_snapshot)
      @@ fun () ->
      let runtime_path = Filename.concat config.Workspace.base_path "runtime.toml" in
      Fs_compat.save_file runtime_path receipt_route_toml;
      (match Runtime.init_default ~config_path:runtime_path with
       | Ok () -> ()
       | Error detail -> fail detail);
      check bool "tool-result receipts can reach this Keeper" true
        (Masc.Keeper_client_tool_outbox_wake.route_can_consume meta);
      (match Masc.Keeper_gate_mode.set config ~actor:"test" Masc.Keeper_gate_mode.Manual with
       | Ok _ -> ()
       | Error detail -> fail detail);
      let marker = playground_file ~config ~meta "background-replay-marker" in
      let started_request_id (output : string) =
        let json = Yojson.Safe.from_string output in
        check string "the call returns a start record" "started"
          Yojson.Safe.Util.(json |> member "status" |> member "kind" |> to_string);
        Yojson.Safe.Util.(json |> member "request_id" |> to_string)
      in
      (* The Keeper asks for a background run; the worker's Gate decision
         parks it for the operator. *)
      let first =
        execute_call_on_full_surface
          ~config
          ~meta
          ~publication_recovery
          ~ctx_work
          ?turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
          ~name:"Execute"
          ~input:
            (background_command_input ~config ~meta
               "sleep 5; echo run >> background-replay-marker")
          ()
      in
      ignore (started_request_id first.KTE.raw_output : string);
      let approval_id =
        wait_until ~what:"the worker's approval request" (fun () ->
          match pending_approval_ids ~config with
          | [ id ] -> Some id
          | [] | _ :: _ :: _ -> None)
      in
      (match
         Masc.Keeper_approval_queue.resolve_with_policy
           ~base_path:config.base_path
           ~id:approval_id
           ~decision:Keeper_approval_queue_rules_types.Decision.Approve
           ~source:Keeper_approval_queue_rules_types.Human_operator
           ()
       with
       | Ok _ -> ()
       | Error error -> fail (Masc.Keeper_approval_queue.resolve_error_to_string error));
      let grant =
        match
          Masc.Keeper_gate.cycle_grant_of_resolution
            { Keeper_event_queue.approval_id
            ; decision = Keeper_event_queue.Hitl_approved
            ; channel = Keeper_continuation_channel.unrouted "background replay test"
            }
        with
        | Some grant -> grant
        | None -> fail "approved resolution did not create a grant"
      in
      let request_id =
        match
          Masc.Keeper_gate_replay.replay_approved_effect
            ~config
            ~meta
            ~publication_recovery
            ~turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
            ~release_post:no_answer_cable
            ~grant
            ~approval_id
            ()
        with
        | Masc.Keeper_gate_replay.Applied { output_ref; _ } ->
          started_request_id (fetch_artifact_exn ~base_path:config.base_path output_ref)
        | outcome ->
          failf "an approved background run settled as %s"
            (Masc.Keeper_gate_replay.outcome_to_string outcome)
      in
      check bool "replay returned before the command ended" false (Sys.file_exists marker);
      wait_until ~what:"the replayed run's receipt" (fun () ->
        match
          Masc.Keeper_client_tool_outbox.load
            ~base_path:config.base_path
            ~keeper_name:meta.name
            ~viewer:Masc.Keeper_client_tool_outbox.Every_receipt
        with
        | Ok snapshot ->
          if Masc.Keeper_client_tool_outbox.contains_call snapshot ~call_id:request_id
          then Some ()
          else None
        | Error detail -> fail detail);
      check string "the approved command ran exactly once" "run\n"
        (Fs_compat.load_file marker);
      check (list string) "no second approval was asked" [] (pending_approval_ids ~config);
      check int "the approval was consumed once" 1
        (approval_audit_count ~base_path:config.base_path "grant_consumed");
      check int "the worker's run was allowed once" 1
        (approval_audit_count ~base_path:config.base_path "gate_allowed"))
;;

let suites =
  [ ( "approved calls"
    , [ test_case "Manual Gate defers web tools before network" `Quick
        test_manual_gate_defers_web_tools_before_network
      ; test_case "a tool cable decides before a call starts" `Quick
        test_a_tool_cable_decides_before_a_call_starts
      ; test_case "approved WebSearch grant executes exact request" `Quick
        test_approved_web_search_grant_executes_exact_request
      ; test_case "approved WebSearch replays without model resubmission" `Quick
        test_approved_web_search_replays_without_model_resubmission
      ; test_case "fresh approval cohort spends each exact grant once" `Quick
        test_fresh_approval_cohort_replays_each_exact_grant
      ; test_case "approved reviewed calls share a turn" `Quick
        test_reviewed_calls_share_a_turn
      ; test_case "cohort repair preserves completed prefix and unstarted suffix" `Quick
        test_cohort_repair_retains_completed_prefix_and_unstarted_suffix
      ; test_case "durable connector replay settles terminal turn" `Quick
        test_durable_connector_replay_settles_terminal_turn
      ; test_case "blob failure repairs journal without second effect" `Quick
        test_blob_failure_repairs_journal_without_second_effect
      ; test_case "journal failure retries only persistence" `Quick
        test_journal_failure_retries_only_persistence
      ; test_case "unknown effect is durable and not replayed" `Quick
        test_unknown_effect_is_durable_and_not_replayed
      ; test_case "consumed outcome gap settles indeterminate" `Quick
        test_consumed_without_outcome_is_terminal_indeterminate
      ; test_case "interrupted review leaves the approval of a post" `Quick
        test_interrupted_review_leaves_the_approval_of_a_post
      ; test_case "unsupported approval retains exact model-issued path" `Quick
        test_unsupported_approved_operation_retains_exact_model_issued_path
      ; test_case "Manual Gate defers tool_execute before process" `Quick
        test_manual_gate_defers_tool_execute_before_process
      ; test_case "a tool cable stops a command before its process" `Quick
        test_a_tool_cable_stops_a_command_before_its_process
      ; test_case "approved background Execute refused start settles failed" `Quick
        test_approved_background_execute_refused_start_settles_failed
      ; test_case "approved background Execute starts on a worker" `Quick
        test_approved_background_execute_starts_on_a_worker
      ] )
  ]

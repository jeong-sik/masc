(** Stage 3 PR 3A tests: closed [Causal_origin.t], outbound [Ids.Turn_ref.t]
    propagation across [Turn_record], [Patchbay_passage], [Verification], and
    [Keeper_chat_operation_payload], and [Reasoning_replay_laws] verdict
    projection into [runtime-lens]. *)

open Alcotest
open Masc

module RL = Server_dashboard_http_keeper_api_runtime_lens
module RR = Server_dashboard_http_keeper_runtime_lens_reasoning_replay
module Scan = Server_dashboard_http_keeper_runtime_manifest_scan
module Laws = Reasoning_replay_laws
module LP = Llm_provider
module FC = Patchbay_first_class

let turn_ref_t =
  testable (Fmt.of_to_string Ids.Turn_ref.to_string) Ids.Turn_ref.equal

let causal_origin_t =
  testable
    (Fmt.of_to_string (fun o -> Yojson.Safe.to_string (Causal_origin.to_yojson o)))
    Causal_origin.equal

let ok_or_fail = function
  | Ok value -> value
  | Error detail -> fail detail

let some_or_fail label = function
  | Some value -> value
  | None -> fail ("expected Some for " ^ label)

let with_temp_dir f =
  let path = Filename.temp_file "causal-origin-test" "" in
  Sys.remove path;
  Unix.mkdir path 0o700;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree path) (fun () -> f path)

let with_eio_temp_dir f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_temp_dir f

(* ── 1. Causal_origin codec & strictness ──────────────── *)

let test_causal_origin_roundtrip_all_variants () =
  let parent_ref = Ids.Turn_ref.make ~trace_id:"trace-parent" ~absolute_turn:12 in
  let passage_ref = Ids.Turn_ref.make ~trace_id:"trace-passage" ~absolute_turn:4 in
  let verify_ref = Ids.Turn_ref.make ~trace_id:"trace-verify" ~absolute_turn:9 in
  let cases =
    [ ( Causal_origin.Direct_message { channel = "dashboard"; operation_id = None }
      , "direct_message"
      , None )
    ; ( Causal_origin.Direct_message
          { channel = "slack"; operation_id = Some "op-slack-1" }
      , "direct_message"
      , None )
    ; ( Causal_origin.Delegated_turn
          { parent_keeper = "alpha"
          ; origin_turn_ref = Some parent_ref
          ; operation_id = Some "kmsg-del-1"
          }
      , "delegated_turn"
      , Some parent_ref )
    ; ( Causal_origin.Delegated_turn
          { parent_keeper = "alpha"
          ; origin_turn_ref = None
          ; operation_id = None
          }
      , "delegated_turn"
      , None )
    ; ( Causal_origin.Patchbay_passage
          { event_id = Ids.Turn_ref.to_string passage_ref
          ; patch_id = Some "patch-1"
          ; cable_id = Some "cable-a"
          ; origin_turn_ref = Some passage_ref
          }
      , "patchbay_passage"
      , Some passage_ref )
    ; ( Causal_origin.Scheduled
          { schedule_id = "sched-1"; occurrence_id = Some "occ-42" }
      , "scheduled"
      , None )
    ; ( Causal_origin.Scheduled
          { schedule_id = "sched-2"; occurrence_id = None }
      , "scheduled"
      , None )
    ; ( Causal_origin.Verification_followup
          { task_id = "task-7"
          ; verification_id = "vrf-7"
          ; origin_turn_ref = Some verify_ref
          }
      , "verification_followup"
      , Some verify_ref )
    ; ( Causal_origin.Delegate_completion
          { child_keeper = "beta"; operation_id = "kmsg-child-1" }
      , "delegate_completion"
      , None )
    ; ( Causal_origin.Autonomous_cadence, "autonomous_cadence", None )
    ]
    @ List.map
        (fun wake_kind ->
          ( Causal_origin.Event_wake
              { wake_kind
              ; event_id = "ev-" ^ Causal_origin.event_wake_kind_to_string wake_kind
              }
          , "event_wake"
          , None ))
        Causal_origin.all_event_wake_kinds
  in
  List.iter
    (fun (origin, expected_kind, expected_ref) ->
      check string "kind tag" expected_kind (Causal_origin.kind_to_string origin);
      check (option turn_ref_t) "origin_turn_ref" expected_ref
        (Causal_origin.origin_turn_ref origin);
      let json = Causal_origin.to_yojson origin in
      let decoded = ok_or_fail (Causal_origin.of_yojson json) in
      check causal_origin_t "roundtrip equal" origin decoded;
      check bool "exact JSON roundtrip" true
        (Yojson.Safe.equal json (Causal_origin.to_yojson decoded)))
    cases

let test_causal_origin_strict_decode_rejects_invalid () =
  let bad_inputs =
    [ `String "direct_message"
    ; `Assoc [ "kind", `String "unknown_kind" ]
    ; `Assoc [ "kind", `String "autonomous_cadence"; "extra", `String "nope" ]
    ; `Assoc [ "kind", `String "direct_message"; "channel", `String "   " ]
    ; `Assoc
        [ "kind", `String "delegated_turn"
        ; "parent_keeper", `String "alpha"
        ; "origin_turn_ref", `String "not-a-turn-ref"
        ]
    ; `Assoc
        [ "kind", `String "event_wake"
        ; "wake_kind", `String "bogus"
        ; "event_id", `String "ev-1"
        ]
    ; `Assoc
        [ "kind", `String "scheduled"
        ; "schedule_id", `String "s1"
        ; "schedule_id", `String "s2"
        ; "occurrence_id", `String "o1"
        ]
    ]
  in
  List.iter
    (fun json ->
      match Causal_origin.of_yojson json with
      | Ok _ ->
        failf "expected invalid causal_origin to be rejected: %s"
          (Yojson.Safe.to_string json)
      | Error _ -> ())
    bad_inputs

(* ── 2. Turn_record legacy decode + failure/cut persistence ─ *)

let sample_turn_record ?causal_origin ~trace_id ~absolute_turn () : Turn_record.t =
  { execution_ids = []
  ; keeper = "alpha"
  ; agent_name = "alpha"
  ; turn_kind = Turn_record.Direct
  ; trace_id
  ; absolute_turn
  ; turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn
  ; prompt_link = Prompt_capture_link.Legacy_prompt_link
  ; blocks = []
  ; input_components = None
  ; runtime_profile = "test-runtime"
  ; selected_model = None
  ; finish_reason = None
  ; tool_surface_ref = None
  ; context_window = None
  ; provider_context_window = None
  ; price_input_per_million = None
  ; price_output_per_million = None
  ; request_latency_ms = None
  ; ttfrc_ms = None
  ; request_wire_observation = None
  ; model_input_window = None
  ; response_observed_model_input = None
  ; refused_model_input = None
  ; raw_trace_run_ref = None
  ; request_observations = []
  ; sampling =
      { temperature = None; top_p = None; max_tokens = None; enable_thinking = None }
  ; usage = Turn_record.usage_unavailable
  ; turn_output_tokens = None
  ; causal_origin
  ; ts = 1_781_200_000.0
  }

let test_turn_record_causal_origin_roundtrip_and_legacy () =
  let parent_ref = Ids.Turn_ref.make ~trace_id:"trace-parent" ~absolute_turn:5 in
  let origin =
    Causal_origin.Delegated_turn
      { parent_keeper = "leader"
      ; origin_turn_ref = Some parent_ref
      ; operation_id = Some "kmsg-1"
      }
  in
  let with_origin =
    sample_turn_record ~causal_origin:origin ~trace_id:"trace-child" ~absolute_turn:2 ()
  in
  let encoded = Turn_record.to_json with_origin in
  let decoded = ok_or_fail (Turn_record.of_json encoded) in
  check (option causal_origin_t) "causal_origin roundtrips" (Some origin)
    decoded.causal_origin;
  let legacy_json =
    match encoded with
    | `Assoc fields -> `Assoc (List.remove_assoc "causal_origin" fields)
    | _ -> fail "expected JSON object"
  in
  let decoded_legacy = ok_or_fail (Turn_record.of_json legacy_json) in
  check (option causal_origin_t) "legacy row decodes with None" None
    decoded_legacy.causal_origin;
  check bool "re-encoding legacy row omits causal_origin" true
    (Yojson.Safe.equal legacy_json (Turn_record.to_json decoded_legacy))

let make_keeper_turn_record ~config ~keeper_name ~trace_id ~absolute_turn
    ~causal_origin =
  let meta =
    ok_or_fail
      (Masc_test_deps.meta_of_json_fixture
         (`Assoc [ "name", `String keeper_name; "activation_mode", `String "manual" ]))
  in
  let trace_typed = ok_or_fail (Keeper_id.Trace_id.of_string trace_id) in
  let tool_surface : Keeper_agent_tool_surface.tool_surface_metrics =
    { turn_lane = Lane_tool_optional; config_root = ""; runtime_config_path = None }
  in
  let accumulator =
    Keeper_run_tools_hook_accumulator.create
      ~meta
      ~tool_surface
      ~turn_started:(Mtime_clock.now ())
  in
  let requests =
    Keeper_turn_requests.create
      ~config
      ~keeper_name
      ~trace_id:trace_typed
      ~keeper_turn_id:absolute_turn
      ~accumulator
      ~built_tools:[]
      ~agent_cell:(ref None)
  in
  let raw_trace =
    Keeper_turn_raw_trace.create ~config ~keeper_name ~trace_id:trace_typed
  in
  let trajectory =
    Trajectory.create_accumulator
      ~masc_root:(Workspace.masc_dir config)
      ~keeper_name
      ~trace_id
      ()
  in
  let turn_ctx_cell = Keeper_tool_call_log.create_turn_ctx_cell () in
  let record = Keeper_turn_record.create
    ~config
    ~keeper_name
    ~turn_kind:Turn_record.Direct
    ~trace_id
    ~absolute_turn
    ~requested_runtime_id:"test-runtime"
    ~turn_budget:8192
    ~temperature:0.2
    ~turn_ctx_cell
    ~trajectory
    ~requests
    ~raw_trace
    ~causal_origin:(Some causal_origin)
  in
  record, requests, tool_surface

let saved_turn ~store ~keeper ~trace_id absolute_turn =
  let turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn in
  match Server_keeper_turn_records.read_exact ~store ~keeper ~turn_ref with
  | Ok (Some record, _) -> record
  | Ok (None, _) -> failf "missing persisted turn record #%d" absolute_turn
  | Error err ->
    failf "read_exact failed: %s"
      (Server_keeper_turn_records.exact_error_to_string err)

let test_keeper_turn_record_persists_causal_origin_on_failure_and_cut () =
  with_eio_temp_dir @@ fun dir ->
  let config = Workspace.default_config dir in
  let keeper_name = "alpha" in
  let trace_id = "trace-failure-lineage" in
  let parent_ref = Ids.Turn_ref.make ~trace_id:"trace-origin" ~absolute_turn:3 in
  let failure_origin =
    Causal_origin.Delegated_turn
      { parent_keeper = "coordinator-keeper"
      ; origin_turn_ref = Some parent_ref
      ; operation_id = Some "op-timeout-1"
      }
  in
  let rec_fail, _, _ =
    make_keeper_turn_record ~config ~keeper_name ~trace_id ~absolute_turn:1
      ~causal_origin:failure_origin
  in
  Keeper_turn_record.write rec_fail
    ~result:(Error (Agent_core.Error.Internal "provider request timeout"))
    ~answer:None;
  let cut_origin =
    Causal_origin.Patchbay_passage
      { event_id = Ids.Turn_ref.to_string parent_ref
      ; patch_id = None
      ; cable_id = None
      ; origin_turn_ref = Some parent_ref
      }
  in
  let rec_cut, _, _ =
    make_keeper_turn_record ~config ~keeper_name ~trace_id ~absolute_turn:2
      ~causal_origin:cut_origin
  in
  let raised = ref false in
  (try
     Keeper_turn_record.leave_one rec_cut (fun () -> failwith "simulated turn crash")
   with Failure _ -> raised := true);
  check bool "leave_one re-raised original failure" true !raised;
  let store = Keeper_types_support.keeper_turn_record_store config keeper_name in
  let read_origin absolute_turn =
    (saved_turn ~store ~keeper:keeper_name ~trace_id absolute_turn).causal_origin
  in
  check (option causal_origin_t)
    "failed/timeout turn record keeps causal_origin"
    (Some failure_origin)
    (read_origin 1);
  check (option causal_origin_t)
    "exception-cut turn record keeps causal_origin"
    (Some cut_origin)
    (read_origin 2)

let test_recorded_sampling_uses_last_runtime () =
  with_eio_temp_dir @@ fun dir ->
  let config = Workspace.default_config dir in
  let keeper_name = "alpha" and trace_id = "trace-sampling" in
  let store = Keeper_types_support.keeper_turn_record_store config keeper_name in
  let returned runtime_id tool_surface : Keeper_agent_result.run_result =
    let stop_reason = Runtime_agent.Completed { provider_turn_ordinal = 0 } in
    { response_text = "done"
    ; turn_outcome = Keeper_turn_outcome.of_result_surface ~response_text:"done" stop_reason
    ; terminal_effect_receipt = None
    ; model_used = "model"
    ; runtime_id
    ; max_context = 1000
    ; prompt_metrics =
        Keeper_agent_prompt_metrics.build_prompt_metrics
          ~system_prompt:"" ~dynamic_context:"" ~user_message:""
    ; ctx_composition =
        { input_tokens = None
        ; input_provenance = None
        ; attribution = Not_measured Dispatch_not_reached
        }
    ; runtime_observation = None
    ; turn_count = 1
    ; final_agent_core_turn_ordinal = Runtime_agent.final_provider_turn_ordinal stop_reason
    ; usage = Inference_utils.zero_usage
    ; usage_reported = false
    ; usage_scope = Per_request
    ; tool_calls = []
    ; completion_contract_result = Completion_observation_unknown
    ; operator_disposition = None
    ; official_client_settlement = None
    ; history = None
    ; cooperative_boundary = None
    ; trace_ref = None
    ; run_validation = None
    ; stop_reason
    ; inference_telemetry = None
    ; wire_prompt_tokens = None
    ; tool_surface
    }
  in
  let run absolute_turn label attempts outcome expected =
    let record, requests, tool_surface =
      make_keeper_turn_record ~config ~keeper_name ~trace_id ~absolute_turn
        ~causal_origin:(Causal_origin.Scheduled { schedule_id = "clock"; occurrence_id = None })
    in
    List.iteri
      (fun index (runtime_id, checkpoint_owner, sent) ->
        let native = checkpoint_owner = Runtime_execution.Masc_agent_core in
        Keeper_turn_requests.begin_attempt requests
          { routing_run_id = "route"; runtime_id; model = None; lane_attempt_index = index + 1
          ; checkpoint_owner; supports_request_only_context = native
          ; retains_outside_in_history = false; tool_result_inline_ceiling_bytes = 1024
          ; tool_surface_enabled = false
          ; usage_report = (if native then Each_agent_core_response else Client_usage_stream) };
        Option.iter
          (fun runtime_id ->
            Keeper_turn_requests.note_sent requests ~runtime_id ~body_bytes:271
              ~serialized:None ~projected_messages:None)
          sent)
      attempts;
    (match outcome with
     | `Answered id ->
       Keeper_turn_record.write record ~result:(Ok (returned id tool_surface)) ~answer:None
     | `Failed ->
       Keeper_turn_record.write record ~result:(Error (Agent_core.Error.Internal "timeout"))
         ~answer:None
     | `Cut ->
       (try Keeper_turn_record.leave_one record (fun () -> failwith "cut")
        with Failure _ -> ()));
    let saved = saved_turn ~store ~keeper:keeper_name ~trace_id absolute_turn in
    check (option (float 1e-8)) label expected saved.sampling.temperature;
    check (option (float 1e-8)) "no top_p supplied" None saved.sampling.top_p
  in
  let core id sent = id, Runtime_execution.Masc_agent_core, sent
  and official id = id, Runtime_execution.Official_client, None in
  let native = core "test-runtime" (Some "test-runtime")
  and client = official "test-client"
  and refused = core "test-runtime" None in
  run 1 "no dispatch" [] `Failed None;
  run 2 "client owns its sampling" [client] (`Answered "test-client") None;
  run 3 "native fallback keeps its preference" [client; native] (`Answered "test-runtime") (Some 0.2);
  run 4 "a client cannot inherit earlier native sampling" [native; client] (`Answered "test-client") None;
  run 5 "no preference from a different native runtime"
    [client; core "test-other" (Some "test-other")] `Failed None;
  run 6 "interrupted client" [official "test-runtime"] `Cut None;
  run 7 "matching native failure after request" [native] `Failed (Some 0.2);
  run 8 "native refused before request" [refused] `Failed None;
  run 9 "interrupted retry cannot reuse an earlier request" [native; refused] `Cut None;
  let retried = core "test-runtime" (Some "retry-runtime") in
  run 10 "retry body belongs to the other runtime" [retried] `Failed None;
  run 11 "retry answered on the observed runtime" [retried] (`Answered "retry-runtime") (Some 0.2)

let test_the_model_follows_the_attempt () =
  let module Context = Keeper_tool_call_log_context in
  let cell = Context.create_cell () in
  let model () = (Context.get_turn_context_record ~cell ()).model in
  check (option string) "no attempt, no model" None (model ());
  Context.set_attempt_model ~cell (Some "model-a");
  Context.set_turn_context ~cell ~runtime_profile:"runtime-a" ();
  check (option string) "the turn's policy leaves it" (Some "model-a") (model ());
  Context.set_attempt_model ~cell (Some "model-b");
  check (option string) "another attempt has its own" (Some "model-b") (model ());
  Context.set_attempt_model ~cell None;
  check (option string) "a runtime's own default is not the last one's model" None (model ())

(* ── 3. Keeper_causal_origin.of_turn & Chat operation payload ─ *)

let test_keeper_causal_origin_classification () =
  let parent_ref = Ids.Turn_ref.make ~trace_id:"trace-parent" ~absolute_turn:7 in
  let op_id = ok_or_fail (Keeper_operation_id.of_string "kmsg-op-7") in
  let sender_id = some_or_fail "keeper id" (Keeper_identity.Keeper_id.of_string "parent-k") in
  let delegated =
    Keeper_causal_origin.of_turn
      ~origin_turn_ref:parent_ref
      ~opening:(Keeper_turn_opening.Message { person_caller = None; dashboard_sender = None })
      ~speaker:(Keeper_turn_principal.Spoke (Keeper_input_speaker.Person (Keeper sender_id)))
      ~approval_admission:(Keeper_approval_origin.Direct_request op_id)
      ()
  in
  check causal_origin_t "delegated turn captures parent + Turn_ref"
    (Causal_origin.Delegated_turn
       { parent_keeper = "parent-k"
       ; origin_turn_ref = Some parent_ref
       ; operation_id = Some "kmsg-op-7"
       })
    delegated;
  let direct =
    Keeper_causal_origin.of_turn
      ~opening:(Keeper_turn_opening.Message { person_caller = None; dashboard_sender = None })
      ~speaker:(Keeper_turn_principal.Spoke (Keeper_input_speaker.Person Owner))
      ~approval_admission:(Keeper_approval_origin.Direct_request op_id)
      ()
  in
  check causal_origin_t "direct owner turn"
    (Causal_origin.Direct_message { channel = "dashboard"; operation_id = Some "kmsg-op-7" })
    direct;
  let pb_ref = Ids.Turn_ref.make ~trace_id:"trace-pb" ~absolute_turn:3 in
  let pb_stim : Keeper_event_queue.stimulus =
    { post_id = "patchbay-event:" ^ Ids.Turn_ref.to_string pb_ref
    ; urgency = Keeper_event_queue.Immediate
    ; arrived_at = 100.0
    ; payload =
        Keeper_event_queue.Patchbay_event
          { pe_event_id = Ids.Turn_ref.to_string pb_ref
          ; pe_sentence = "turn closed"
          ; pe_operator_summary = None
          ; pe_outcome = None
          ; pe_receiver_admitted = true
          ; pe_cue = None
          }
    }
  in
  let patchbay =
    Keeper_causal_origin.of_turn
      ~opening:(Keeper_turn_opening.Woken [ pb_stim ])
      ~speaker:(Keeper_turn_principal.Spoke (Keeper_input_speaker.Person Owner))
      ~approval_admission:Keeper_approval_origin.Unavailable
      ()
  in
  check causal_origin_t "patchbay wake recovers origin Turn_ref"
    (Causal_origin.Patchbay_passage
       { event_id = Ids.Turn_ref.to_string pb_ref
       ; patch_id = None
       ; cable_id = None
       ; origin_turn_ref = Some pb_ref
       })
    patchbay;
  let verify_ref = Ids.Turn_ref.make ~trace_id:"trace-sub" ~absolute_turn:4 in
  let verify_stim : Keeper_event_queue.stimulus =
    { post_id = "task-outcome:task-9"
    ; urgency = Keeper_event_queue.Normal
    ; arrived_at = 101.0
    ; payload =
        Keeper_event_queue.Task_outcome
          { to_task_id = "task-9"
          ; to_verification_id = "vrf-9"
          ; to_producer = "alpha"
          ; to_authority = Masc_domain.System_llm_agent { agent_run_id = "vrun-1" }
          }
    }
  in
  let verification =
    Keeper_causal_origin.of_turn
      ~verification_origin:(fun id -> if String.equal id "vrf-9" then Some verify_ref else None)
      ~opening:(Keeper_turn_opening.Woken [ verify_stim ])
      ~speaker:(Keeper_turn_principal.Spoke (Keeper_input_speaker.Person Owner))
      ~approval_admission:Keeper_approval_origin.Unavailable
      ()
  in
  check causal_origin_t "verification followup resolves producer Turn_ref"
    (Causal_origin.Verification_followup
       { task_id = "task-9"
       ; verification_id = "vrf-9"
       ; origin_turn_ref = Some verify_ref
       })
    verification;
  let cadence =
    Keeper_causal_origin.of_turn
      ~opening:Keeper_turn_opening.Cadence
      ~speaker:(Keeper_turn_principal.Spoke (Keeper_input_speaker.Person Owner))
      ~approval_admission:Keeper_approval_origin.Unavailable
      ()
  in
  check causal_origin_t "autonomous cadence" Causal_origin.Autonomous_cadence cadence;
  let empty_occ_sched_stim : Keeper_event_queue.stimulus =
    { post_id = "schedule-due:sched-legacy"
    ; urgency = Keeper_event_queue.Normal
    ; arrived_at = 102.0
    ; payload =
        Keeper_event_queue.Schedule_due
          { occurrence_id = ""
          ; schedule_instance_id = "inst-1"
          ; schedule_id = "sched-legacy"
          ; due_at = 102.0
          ; payload_digest = "deadbeef"
          ; title = None
          ; message = "run"
          ; result_delivery = None
          }
    }
  in
  let empty_occ_scheduled =
    Keeper_causal_origin.of_turn
      ~opening:(Keeper_turn_opening.Woken [ empty_occ_sched_stim ])
      ~speaker:(Keeper_turn_principal.Spoke (Keeper_input_speaker.Person Owner))
      ~approval_admission:Keeper_approval_origin.Unavailable
      ()
  in
  check causal_origin_t "empty occurrence_id normalizes to None"
    (Causal_origin.Scheduled { schedule_id = "sched-legacy"; occurrence_id = None })
    empty_occ_scheduled;
  let roundtripped =
    ok_or_fail (Causal_origin.of_yojson (Causal_origin.to_yojson empty_occ_scheduled))
  in
  check causal_origin_t "empty occurrence_id roundtrips cleanly"
    empty_occ_scheduled roundtripped

let test_turn_lineage_cell_and_without_turn () =
  Eio_main.run @@ fun _env ->
  let turn1_ref = Ids.Turn_ref.make ~trace_id:"trace-acp" ~absolute_turn:1 in
  let turn1_origin =
    Causal_origin.Direct_message { channel = "dashboard"; operation_id = Some "op-1" }
  in
  let turn2_ref = Ids.Turn_ref.make ~trace_id:"trace-acp" ~absolute_turn:2 in
  let turn2_origin =
    Causal_origin.Delegated_turn
      { parent_keeper = "leader"
      ; origin_turn_ref = Some turn1_ref
      ; operation_id = Some "op-2"
      }
  in
  let cell = Keeper_tool_call_log_context.create_cell () in
  Keeper_tool_call_log_context.set_turn_lineage
    ~cell
    ~trace_id:"trace-acp"
    ~keeper_turn_id:2
    ~causal_origin:turn2_origin;
  (* Later set_turn_context updates must preserve the stamped causal_origin. *)
  Keeper_tool_call_log.set_turn_context
    ~cell
    ~agent_name:"alpha"
    ~trace_id:"trace-acp"
    ~keeper_turn_id:2
    ();
  let ctx = Keeper_tool_call_log_context.get_turn_context_record ~cell () in
  check (option turn_ref_t) "source_turn_ref reads turn 2" (Some turn2_ref)
    (Keeper_tool_call_log_context.source_turn_ref ctx);
  check (option causal_origin_t) "source_causal_origin preserves turn 2" (Some turn2_origin)
    (Keeper_tool_call_log_context.source_causal_origin ctx);
  (* Simulate a pooled daemon or drainer forked inside Turn 1: without_turn masks all bindings. *)
  Dispatch_caller.with_keeper_turn ~keeper:"alpha" ~turn_ref:turn1_ref
    ~causal_origin:turn1_origin (fun () ->
      Dispatch_caller.without_turn (fun () ->
        check (option string) "without_turn clears keeper" None
          (Dispatch_caller.current_keeper ());
        check (option turn_ref_t) "without_turn clears turn_ref" None
          (Dispatch_caller.current_turn_ref ());
        check (option causal_origin_t) "without_turn clears causal_origin" None
          (Dispatch_caller.current_causal_origin ()));
      (* Explicit turn 2 context overrides Turn 1; absent context masks Turn 1. *)
      Dispatch_caller.with_keeper_turn
        ~keeper:"alpha"
        ?turn_ref:(Keeper_tool_call_log_context.source_turn_ref ctx)
        ?causal_origin:(Keeper_tool_call_log_context.source_causal_origin ctx)
        (fun () ->
          check (option turn_ref_t) "turn 2 overrides turn 1" (Some turn2_ref)
            (Dispatch_caller.current_turn_ref ());
          check (option causal_origin_t) "turn 2 causal_origin overrides turn 1"
            (Some turn2_origin) (Dispatch_caller.current_causal_origin ()));
      Dispatch_caller.with_keeper_turn ~keeper:"alpha" (fun () ->
        check (option turn_ref_t) "absent turn 2 masks turn 1 turn_ref" None
          (Dispatch_caller.current_turn_ref ());
        check (option causal_origin_t) "absent turn 2 masks turn 1 causal_origin" None
          (Dispatch_caller.current_causal_origin ())))

let test_chat_operation_source_origin_turn_ref () =
  let sender_id = some_or_fail "sender" (Keeper_identity.Keeper_id.of_string "alpha") in
  let continuation_channel =
    ok_or_fail (Keeper_continuation_channel.dashboard ~thread_id:"thread-beta")
  in
  let base_source =
    ok_or_fail
      (Keeper_chat_operation_payload.source_to_json
         ~submitted_by:"alpha"
         ~thread_id:"thread-beta"
         ~continuation_channel
         ~surface:Surface_ref.Agent
         ~channel:"agent"
         ~channel_user_id:""
         ~channel_user_name:""
         ~channel_workspace_id:""
         ~conversation_id:None
         ~external_message_id:None
         ~workspace_id:None
         ~extra_mentions:[]
         ~sender_keeper:(Some sender_id)
         ~user_row_origin:Keeper_chat_store.Needs_append)
  in
  let decoded_legacy =
    ok_or_fail (Keeper_chat_operation_payload.source_of_json base_source)
  in
  check (option turn_ref_t) "legacy source without origin_turn_ref decodes to None"
    None decoded_legacy.origin_turn_ref;
  let parent_ref = Ids.Turn_ref.make ~trace_id:"trace-alpha" ~absolute_turn:19 in
  let enriched =
    ok_or_fail
      (Keeper_chat_operation_payload.with_origin_turn_ref ~source:base_source parent_ref)
  in
  let decoded =
    ok_or_fail (Keeper_chat_operation_payload.source_of_json enriched)
  in
  check (option turn_ref_t) "enriched source preserves origin_turn_ref"
    (Some parent_ref) decoded.origin_turn_ref;
  (* Multi-turn batching: two delegated messages from the same Keeper across
     different turns must still batch into one turn. *)
  let second_parent_ref = Ids.Turn_ref.make ~trace_id:"trace-alpha" ~absolute_turn:20 in
  let enriched_second =
    ok_or_fail
      (Keeper_chat_operation_payload.with_origin_turn_ref ~source:base_source second_parent_ref)
  in
  let make_op id sequence source message : Keeper_chat_operation.t =
    let input =
      Keeper_chat_operation_payload.input_to_json
        ~message ~user_blocks:[] ~attachments:[]
        ~turn_instructions:None ~surface_context:None
    in
    let digest =
      ok_or_fail (Keeper_chat_operation.admission_digest ~source ~input)
    in
    { operation_id = ok_or_fail (Keeper_chat_operation.Operation_id.of_string id)
    ; sequence
    ; source
    ; input = Some input
    ; state = Keeper_chat_operation.Queued
    ; created_at = 1.0
    ; admission_digest = digest
    ; execution_digest = digest
    ; batch_membership = None
    }
  in
  let op1 = make_op "kmsg-batch-1" 1L enriched "first message" in
  let op2 = make_op "kmsg-batch-2" 2L enriched_second "second message" in
  match ok_or_fail (Keeper_chat_operation_batch.select op1 [ op1; op2 ]) with
  | None -> fail "messages from same Keeper across different origin_turn_ref must batch"
  | Some batch ->
    check int "both delegated turns batched together" 2 (List.length batch.members)

(* ── 4. Patchbay_passage outbound Turn_ref + legacy decode ── *)

let test_patchbay_passage_origin_turn_ref_and_legacy () =
  with_eio_temp_dir @@ fun dir ->
  let config = Workspace.default_config dir in
  let masc_root = Workspace.masc_dir config in
  let now = 1_781_200_100.0 in
  let ends : Patchbay_signal.cable_ends =
    { from_end = { FC.owner = FC.Mod_keeper "alpha"; port = FC.Out_turn_closed }
    ; to_end = { FC.target = FC.Mod_keeper "beta"; port = FC.In_keeper_inbox }
    }
  in
  let mk_envelope ~event_id ~actor : Patchbay_signal.trigger_envelope =
    { event_id
    ; source = FC.Mod_keeper "alpha"
    ; subject_key = "turn-closed"
    ; fact = Patchbay_signal.Turn_closed
    ; refs = []
    ; actor
    }
  in
  let turn_ref = Ids.Turn_ref.make ~trace_id:"trace-alpha" ~absolute_turn:14 in
  let receiver = Patchbay_passage.Keeper { name = "beta"; wake = FC.Wake_now } in
  (* Explicit origin_turn_ref *)
  Patchbay_keeper_delivery.record_passage ~patch_revision:None
    ~config ~now ~patch_id:"p1" ~cable_id:"c1" ~ends
    ~envelope:(mk_envelope ~event_id:"ev-explicit" ~actor:(Some "alpha"))
    ~receiver ~origin_turn_ref:turn_ref
    (Patchbay_passage.Delivered { row_id = Some "row-1" });
  (* No ambient fiber bleed: omitting origin_turn_ref inside an active Keeper turn
     must stay None so stored-row retries and queue drainers never borrow a turn. *)
  Dispatch_caller.with_keeper_turn ~keeper:"alpha" ~turn_ref (fun () ->
    Patchbay_keeper_delivery.record_passage ~patch_revision:None
      ~config ~now:(now +. 1.0) ~patch_id:"p1" ~cable_id:"c1" ~ends
      ~envelope:(mk_envelope ~event_id:"ev-no-ambient-same-actor" ~actor:(Some "alpha"))
      ~receiver
      (Patchbay_passage.Delivered { row_id = Some "row-2" });
    Patchbay_keeper_delivery.record_passage ~patch_revision:None
      ~config ~now:(now +. 2.0) ~patch_id:"p1" ~cable_id:"c1" ~ends
      ~envelope:(mk_envelope ~event_id:"ev-no-ambient-other-actor" ~actor:(Some "gamma"))
      ~receiver
      (Patchbay_passage.Delivered { row_id = Some "row-3" }));
  let lines =
    ok_or_fail
      (Patchbay_passage_store.cable_lines_at
         ~masc_root ~now:(now +. 10.0) ~patch_id:"p1" ~cable_id:"c1" ~ends ~limit:10)
  in
  check int "three passage lines persisted" 3 (List.length lines.newest);
  let find_ref event_id =
    let line =
      List.find
        (fun (l : Patchbay_passage.t) -> String.equal l.envelope.event_id event_id)
        lines.newest
    in
    line.origin_turn_ref
  in
  check (option turn_ref_t) "explicit origin_turn_ref persisted" (Some turn_ref)
    (find_ref "ev-explicit");
  check (option turn_ref_t) "omitted origin_turn_ref does not borrow same-actor fiber turn"
    None (find_ref "ev-no-ambient-same-actor");
  check (option turn_ref_t) "omitted origin_turn_ref does not borrow other-actor fiber turn"
    None (find_ref "ev-no-ambient-other-actor");
  (* Legacy JSON without origin_turn_ref *)
  let line_with_ref = List.hd lines.newest in
  let legacy_json =
    match Patchbay_passage.to_yojson line_with_ref with
    | `Assoc fields -> `Assoc (List.remove_assoc "origin_turn_ref" fields)
    | _ -> fail "expected JSON object"
  in
  let decoded_legacy = ok_or_fail (Patchbay_passage.of_yojson legacy_json) in
  check (option turn_ref_t) "legacy passage decodes with None" None
    decoded_legacy.origin_turn_ref;
  check bool "re-encoding legacy passage omits origin_turn_ref" true
    (Yojson.Safe.equal legacy_json (Patchbay_passage.to_yojson decoded_legacy))

(* ── 5. Verification outbound Turn_ref + legacy decode ────── *)

let test_verification_origin_turn_ref_and_legacy () =
  with_eio_temp_dir @@ fun dir ->
  let origin_turn_ref = Ids.Turn_ref.make ~trace_id:"trace-worker" ~absolute_turn:8 in
  let causal_origin =
    Causal_origin.Direct_message { channel = "dashboard"; operation_id = Some "op-8" }
  in
  let created =
    ok_or_fail
      (Verification.create_request
         ~base_path:dir
         ~task_id:"task-42"
         ~output:(`Assoc [ "summary", `String "proof ready" ])
         ~criteria:[ "unit tests pass" ]
         ~worker:"alpha"
         ~request_id:"vrf-causal-1"
         ~origin_turn_ref
         ~causal_origin
         ())
  in
  let loaded = ok_or_fail (Verification.load_request dir created.id) in
  check (option turn_ref_t) "verification persists origin_turn_ref"
    (Some origin_turn_ref) loaded.origin_turn_ref;
  check (option causal_origin_t) "verification persists causal_origin"
    (Some causal_origin) loaded.causal_origin;
  let legacy_json =
    match Verification.request_to_yojson loaded with
    | `Assoc fields ->
      `Assoc
        (fields
         |> List.remove_assoc "origin_turn_ref"
         |> List.remove_assoc "causal_origin")
    | _ -> fail "expected JSON object"
  in
  let decoded_legacy = ok_or_fail (Verification.request_of_yojson legacy_json) in
  check (option turn_ref_t) "legacy verification origin_turn_ref is None" None
    decoded_legacy.origin_turn_ref;
  check (option causal_origin_t) "legacy verification causal_origin is None" None
    decoded_legacy.causal_origin;
  check bool "legacy verification re-encode omits optional causal keys" true
    (Yojson.Safe.equal legacy_json (Verification.request_to_yojson decoded_legacy));
  let malformed =
    match legacy_json with
    | `Assoc fields -> `Assoc (("origin_turn_ref", `String "bad-ref") :: fields)
    | _ -> fail "expected JSON object"
  in
  (match Verification.request_of_yojson malformed with
   | Ok _ -> fail "malformed verification origin_turn_ref must fail decode"
   | Error _ -> ())

(* ── 6. reasoning_replay_laws projection into runtime-lens ─ *)

let latest_user_turn_capabilities : LP.Capabilities.capabilities =
  { LP.Capabilities.default_capabilities with
    supports_reasoning = true
  ; thinking_control_format = LP.Capabilities.Chat_template_kwargs
  ; preserve_thinking_control_format =
      LP.Capabilities.Chat_template_kwargs_preserve_thinking
  ; reasoning_replay_override =
      LP.Capabilities.Force_latest_user_turn_tool_calls
  }

let no_replay_capabilities : LP.Capabilities.capabilities =
  { LP.Capabilities.default_capabilities with
    supports_reasoning = true
  ; reasoning_replay_override = LP.Capabilities.Force_no_replay
  }

let make_provider_config ?preserve_thinking ~model_id ~capabilities () =
  LP.Provider_config.make
    ~kind:LP.Provider_config.OpenAI_compat
    ~model_id
    ~base_url:"https://provider.example"
    ~request_path:"/v1/chat/completions"
    ?preserve_thinking
    ~model_capabilities_override:capabilities
    ()

let mk_msg ?(metadata = []) role content : Agent_core.Types.message =
  { origin = LP.Types.Conversation
  ; role
  ; content
  ; name = None
  ; tool_call_id = None
  ; metadata
  }

let test_reasoning_replay_laws_verdict_cases () =
  let cfg_a =
    make_provider_config ~model_id:"model-a" ~capabilities:latest_user_turn_capabilities ()
  in
  let cfg_b =
    make_provider_config ~model_id:"model-b" ~capabilities:latest_user_turn_capabilities ()
  in
  let source_a =
    ok_or_fail (LP.Reasoning_dialect.reasoning_source_for_provider_config cfg_a)
  in
  let source_b =
    ok_or_fail (LP.Reasoning_dialect.reasoning_source_for_provider_config cfg_b)
  in
  let user_msg = mk_msg LP.Types.User [ LP.Types.Text "hello" ] in
  let assistant_tool_thinking ~metadata =
    mk_msg ~metadata LP.Types.Assistant
      [ LP.Types.Thinking { content = "plan"; signature = None }
      ; LP.Types.ToolUse { id = "call-1"; name = "read"; input = `Assoc [] }
      ]
  in
  (* Case 1: Compatible source in open exchange -> Admitted + Replay_reasoning *)
  let compatible =
    RR.evaluate_messages
      ~source_change_policy:Laws.Exclude_unselected
      ~boundary:Laws.Provider_dispatch
      ~tools_present:true
      ~runtime_id:"rt-a"
      ~provider_config:cfg_a
      [ user_msg
      ; assistant_tool_thinking ~metadata:(LP.Types.Reasoning_source.metadata source_a)
      ]
  in
  check string "compatible status" "admitted" (RR.status_to_string compatible.status);
  check (option bool) "compatible admitted" (Some true) compatible.admitted;
  check int "compatible count" 1 compatible.counts.admit_compatible;
  check int "compatible replay count" 1 compatible.counts.replay_reasoning;
  (* Case 2: Foreign source in closed prior turn under Exclude_unselected -> Admitted_with_exclusions *)
  let closed_prior_foreign =
    RR.evaluate_messages
      ~source_change_policy:Laws.Exclude_unselected
      ~boundary:Laws.Provider_dispatch
      ~tools_present:true
      ~runtime_id:"rt-a"
      ~provider_config:cfg_a
      [ assistant_tool_thinking ~metadata:(LP.Types.Reasoning_source.metadata source_b)
      ; user_msg
      ]
  in
  check string "closed-prior foreign status" "admitted_with_exclusions"
    (RR.status_to_string closed_prior_foreign.status);
  check (option bool) "closed-prior foreign admitted" (Some true)
    closed_prior_foreign.admitted;
  check int "admit_excluded count" 1 closed_prior_foreign.counts.admit_excluded;
  check int "drop_incompatible count" 1 closed_prior_foreign.counts.drop_incompatible;
  (* Case 3: Foreign source in open exchange -> Refused (Refuse_required) *)
  let open_foreign =
    RR.evaluate_messages
      ~source_change_policy:Laws.Exclude_unselected
      ~boundary:Laws.Provider_dispatch
      ~tools_present:true
      ~runtime_id:"rt-a"
      ~provider_config:cfg_a
      [ user_msg
      ; assistant_tool_thinking ~metadata:(LP.Types.Reasoning_source.metadata source_b)
      ]
  in
  check string "open-exchange foreign status" "refused"
    (RR.status_to_string open_foreign.status);
  check (option bool) "open-exchange foreign admitted" (Some false)
    open_foreign.admitted;
  check int "refuse_required count" 1 open_foreign.counts.refuse_required;
  (* Case 4: Missing reasoning source -> Refused (Refuse_unbound) *)
  let unbound =
    RR.evaluate_messages
      ~source_change_policy:Laws.Exclude_unselected
      ~boundary:Laws.Provider_dispatch
      ~tools_present:true
      ~runtime_id:"rt-a"
      ~provider_config:cfg_a
      [ user_msg; assistant_tool_thinking ~metadata:[] ]
  in
  check string "unbound status" "refused" (RR.status_to_string unbound.status);
  check int "refuse_unbound count" 1 unbound.counts.refuse_unbound;
  check int "drop_missing_source count" 1 unbound.counts.drop_missing_source;
  (* Case 5: No_replay policy -> Admitted + Drop_by_policy *)
  let cfg_no_replay =
    make_provider_config ~model_id:"model-no-replay" ~capabilities:no_replay_capabilities ()
  in
  let source_no_replay =
    ok_or_fail (LP.Reasoning_dialect.reasoning_source_for_provider_config cfg_no_replay)
  in
  let no_replay =
    RR.evaluate_messages
      ~runtime_id:"rt-nr"
      ~provider_config:cfg_no_replay
      [ user_msg
      ; assistant_tool_thinking
          ~metadata:(LP.Types.Reasoning_source.metadata source_no_replay)
      ]
  in
  check string "no_replay status" "admitted" (RR.status_to_string no_replay.status);
  check int "drop_by_policy count" 1 no_replay.counts.drop_by_policy;
  (* Case 5b: preserve_thinking = Some false on No_replay -> caller_excluded admits even unbound reasoning *)
  let cfg_caller_excluded =
    make_provider_config ~preserve_thinking:false ~model_id:"model-no-replay"
      ~capabilities:no_replay_capabilities ()
  in
  let caller_excluded =
    RR.evaluate_messages
      ~runtime_id:"rt-nr"
      ~provider_config:cfg_caller_excluded
      [ user_msg; assistant_tool_thinking ~metadata:[] ]
  in
  check string "caller_excluded status" "admitted"
    (RR.status_to_string caller_excluded.status);
  check bool "caller_excluded flag" true caller_excluded.caller_excluded;
  check (option bool) "caller_excluded admitted" (Some true) caller_excluded.admitted;
  (* Case 5c: Non-assistant message carrying Thinking block -> Refused (Invalid_reasoning_artifact_role) *)
  let non_assistant_thinking =
    RR.evaluate_messages
      ~runtime_id:"rt-a"
      ~provider_config:cfg_a
      [ mk_msg LP.Types.User [ LP.Types.Thinking { content = "forged"; signature = None } ] ]
  in
  check string "non-assistant thinking status" "refused"
    (RR.status_to_string non_assistant_thinking.status);
  check (option string) "non-assistant thinking refusal_kind"
    (Some "invalid_reasoning_artifact_role")
    (Option.map RR.refusal_kind_to_string non_assistant_thinking.refusal_kind);
  (* Case 5d: Non-assistant message carrying Reasoning_source stamp -> Refused *)
  let non_assistant_stamp =
    RR.evaluate_messages
      ~runtime_id:"rt-a"
      ~provider_config:cfg_a
      [ mk_msg ~metadata:(LP.Types.Reasoning_source.metadata source_a)
          LP.Types.User [ LP.Types.Text "hello" ]
      ]
  in
  check string "non-assistant source stamp status" "refused"
    (RR.status_to_string non_assistant_stamp.status);
  check (option string) "non-assistant source stamp refusal_kind"
    (Some "reasoning_source_on_non_assistant")
    (Option.map RR.refusal_kind_to_string non_assistant_stamp.refusal_kind);
  (* Case 6: No reasoning messages -> Admitted with 0 verdicts *)
  let empty =
    RR.evaluate_messages ~runtime_id:"rt-a" ~provider_config:cfg_a [ user_msg ]
  in
  check string "empty status" "admitted" (RR.status_to_string empty.status);
  check int "empty count" 0 empty.reasoning_message_count

let test_runtime_lens_projects_reasoning_replay_fallback () =
  with_temp_dir @@ fun dir ->
  let config = Workspace.default_config dir in
  let open Yojson.Safe.Util in
  (* 1. Cross-Keeper / unowned trace_id is rejected before reading checkpoint storage. *)
  let unowned_scan =
    Scan.make_runtime_manifest_scan
      ~path:(Filename.concat dir "manifest-unowned.jsonl")
      ~limit:8
      ~scan_line_limit:16
      ~scan_scope:"test"
  in
  let unowned_lens =
    RL.runtime_lens_json ~config ~keeper_name:"alpha"
      ~trace_id:"trace-owned-by-beta" unowned_scan
  in
  let rr_unowned = unowned_lens |> member "reasoning_replay" in
  check string "unowned trace status" "unavailable"
    (rr_unowned |> member "status" |> to_string);
  check string "unowned trace reason" "trace_not_owned"
    (rr_unowned |> member "reason" |> to_string);
  check bool "unowned admitted is null" true
    (Yojson.Safe.equal (rr_unowned |> member "admitted") `Null);
  check int "unowned reasoning_message_count" 0
    (rr_unowned |> member "reasoning_message_count" |> to_int);
  check int "unowned message_verdicts empty" 0
    (rr_unowned |> member "message_verdicts" |> to_list |> List.length);
  (* 2. Owned trace (manifest rows present for this Keeper) with unresolved runtime
     falls back cleanly to runtime_unresolved. *)
  let owned_row =
    Keeper_runtime_manifest.make
      ~keeper_name:"alpha"
      ~trace_id:"trace-alpha-1"
      ~keeper_turn_id:1
      ~agent_core_turn_count:1
      ~event:Keeper_runtime_manifest.Turn_finished
      ~status:"completed"
      ()
  in
  let owned_scan =
    Scan.update_runtime_manifest_scan
      (Scan.make_runtime_manifest_scan
         ~path:(Filename.concat dir "manifest-alpha.jsonl")
         ~limit:8
         ~scan_line_limit:16
         ~scan_scope:"test")
      owned_row
  in
  let owned_lens =
    RL.runtime_lens_json ~config ~keeper_name:"alpha"
      ~trace_id:"trace-alpha-1" owned_scan
  in
  let rr_owned = owned_lens |> member "reasoning_replay" in
  check string "owned unresolved status" "unavailable"
    (rr_owned |> member "status" |> to_string);
  check string "owned unresolved reason" "runtime_unresolved"
    (rr_owned |> member "reason" |> to_string);
  (* 3. Selected-turn checkpoint match check refuses evaluating historical Turn 1
     (Runtime A, agent_core_turn_count = 1) against later Turn 2 checkpoint (Runtime B),
     future turns, and zero/missing turn evidence. *)
  check bool "historical turn 1 rejected against turn 2 checkpoint from runtime B" false
    (RR.checkpoint_matches_selected_turn
       ~runtime_id:"rt-a"
       ~turn_id:1
       ~selected_turn_id:1
       ~unfiltered_latest_turn_id:2
       ~active_trace_matches:false
       ~meta_opt:None
       ~scan:owned_scan
       ~checkpoint_turn_count:2
       ~checkpoint_agent_name:"agent_core-rt-b"
       ());
  check bool "zero checkpoint turn_count rejected without positive evidence" false
    (RR.checkpoint_matches_selected_turn
       ~runtime_id:"rt-a"
       ~turn_id:1
       ~selected_turn_id:1
       ~unfiltered_latest_turn_id:1
       ~active_trace_matches:false
       ~meta_opt:None
       ~scan:owned_scan
       ~checkpoint_turn_count:0
       ~checkpoint_agent_name:"agent_core-rt-a"
       ());
  check bool "archived trace without unfiltered_latest_turn_id rejected" false
    (RR.checkpoint_matches_selected_turn
       ~runtime_id:"rt-a"
       ~turn_id:1
       ~selected_turn_id:1
       ~active_trace_matches:false
       ~meta_opt:None
       ~scan:owned_scan
       ~checkpoint_turn_count:1
       ~checkpoint_agent_name:"agent_core-rt-a"
       ());
  check bool "current turn 1 matches turn 1 checkpoint from runtime A" true
    (RR.checkpoint_matches_selected_turn
       ~runtime_id:"rt-a"
       ~turn_id:1
       ~selected_turn_id:1
       ~unfiltered_latest_turn_id:1
       ~active_trace_matches:false
       ~meta_opt:None
       ~scan:owned_scan
       ~checkpoint_turn_count:1
       ~checkpoint_agent_name:"agent_core-rt-a"
       ())

let disk_runtime_toml =
  {|
[runtime]
default = "main"
[providers.test_provider]
display-name = "Test Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
max-concurrent = 1
[runtime.orders.main]
steps = [{ service = "test_provider", model = "test-model" }]
[runtime.services.test_provider.models.test-model]
max-context = 8192
tools-support = true
streaming = true
|}

let make_disk_checkpoint ~session_id ~agent_name ~turn_count ~messages : Agent_core.Checkpoint.t =
  { provider_binding = None
  ; version = Agent_core.Checkpoint.checkpoint_version
  ; session_id
  ; agent_name
  ; model = "test-model"
  ; system_prompt = None
  ; messages
  ; usage = Agent_core.Types.empty_usage
  ; turn_count
  ; created_at = 1_781_200_000.0
  ; tools = []
  ; tool_choice = None
  ; disable_parallel_tool_use = false
  ; temperature = None
  ; top_p = None
  ; top_k = None
  ; min_p = None
  ; reasoning_effort = None
  ; enable_thinking = None
  ; preserve_thinking = None
  ; response_format = Agent_core.Types.Off
  ; cache_system_prompt = false
  ; context = Agent_core.Context.create_sync ()
  ; pending_input = None
  ; working_context = None
  }

let test_runtime_lens_read_disk_backed_checkpoint_and_ownership () =
  with_eio_temp_dir @@ fun dir ->
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime_config_commit.For_testing.restore snapshot)
  @@ fun () ->
  let toml_path = Filename.concat dir "runtime.toml" in
  Fs_compat.save_file toml_path disk_runtime_toml;
  ok_or_fail (Runtime.init_default ~config_path:toml_path);
  let runtime_id =
    match Runtime.get_runtime_ids () with
    | id :: _ -> id
    | [] -> fail "expected loaded runtime id from test runtime.toml"
  in
  let config = Workspace.default_config dir in
  let alpha_trace = "trace-alpha-disk" in
  let beta_trace = "trace-beta-disk" in
  let write_keeper_meta ~name ~trace_id ~last_turn_id ~total_turns =
    let base =
      ok_or_fail
        (Masc_test_deps.meta_of_json_fixture
           (`Assoc [ "name", `String name; "activation_mode", `String "manual" ]))
    in
    let typed_trace = ok_or_fail (Keeper_id.Trace_id.of_string trace_id) in
    let meta =
      { base with
        runtime =
          { base.runtime with
            trace_id = typed_trace
          ; last_turn_id
          ; usage = { base.runtime.usage with total_turns }
          }
      }
    in
    ok_or_fail (Keeper_meta_store.replace_snapshot config meta)
  in
  (* Intentionally diverge last_turn_id (5) from usage.total_turns (2) to
     simulate earlier turns that ended between Allocate_turn and usage commit. *)
  write_keeper_meta ~name:"alpha" ~trace_id:alpha_trace ~last_turn_id:5 ~total_turns:2;
  write_keeper_meta ~name:"beta" ~trace_id:beta_trace ~last_turn_id:1 ~total_turns:1;
  let save_ckpt ~keeper_name ~trace_id ~turn_count =
    let session_dir = Keeper_types_support.keeper_session_dir config trace_id in
    Fs_compat.mkdir_p session_dir;
    let ckpt =
      make_disk_checkpoint
        ~session_id:trace_id
        ~agent_name:("agent_core-" ^ runtime_id)
        ~turn_count
        ~messages:
          [ mk_msg LP.Types.User [ LP.Types.Text "hello" ]
          ; mk_msg LP.Types.Assistant [ LP.Types.Text "world" ]
          ]
    in
    ignore
      (ok_or_fail
         (Keeper_checkpoint_store.save_agent_core_for_keeper
            ~keeper_name
            ~session_dir
            ~history_retained:2
            ~boundary:Agent_core.Checkpoint_objects.Turn_closes
            ckpt))
  in
  save_ckpt ~keeper_name:"alpha" ~trace_id:alpha_trace ~turn_count:5;
  save_ckpt ~keeper_name:"beta" ~trace_id:beta_trace ~turn_count:1;
  let make_scan ~keeper_name ~trace_id rows =
    let init =
      Scan.make_runtime_manifest_scan
        ~path:(Filename.concat dir (keeper_name ^ "-" ^ trace_id ^ ".jsonl"))
        ~limit:8
        ~scan_line_limit:16
        ~scan_scope:"test"
    in
    List.fold_left Scan.update_runtime_manifest_scan init rows
  in
  let turn5_row =
    Keeper_runtime_manifest.make
      ~keeper_name:"alpha"
      ~trace_id:alpha_trace
      ~keeper_turn_id:5
      ~agent_core_turn_count:5
      ~runtime_id
      ~event:Keeper_runtime_manifest.Turn_finished
      ~status:"completed"
      ()
  in
  let turn4_row =
    Keeper_runtime_manifest.make
      ~keeper_name:"alpha"
      ~trace_id:alpha_trace
      ~keeper_turn_id:4
      ~agent_core_turn_count:4
      ~runtime_id
      ~event:Keeper_runtime_manifest.Turn_finished
      ~status:"completed"
      ()
  in
  (* 1. Owned matching latest turn (turn 5 == last_turn_id 5 despite total_turns 2)
     on a ?turn_id=-filtered scan -> Admitted *)
  let scan_turn5 = make_scan ~keeper_name:"alpha" ~trace_id:alpha_trace [ turn5_row ] in
  let v_ready =
    RR.read ~config ~keeper_name:"alpha" ~trace_id:alpha_trace
      ~turn_id:5 ~selected_turn_id:5 ~full_scan:scan_turn5 ~scan:scan_turn5 ()
  in
  check string "owned matching turn 5 status" "admitted"
    (RR.status_to_string v_ready.status);
  check (option bool) "owned matching turn 5 admitted" (Some true) v_ready.admitted;
  let open Yojson.Safe.Util in
  let ready_json = RR.to_json v_ready in
  check string "honest evaluation_scope" "checkpoint_recomputed"
    (ready_json |> member "evaluation_scope" |> to_string);
  check string "honest tools_present_source" "checkpoint_tools"
    (ready_json |> member "tools_present_source" |> to_string);
  (* 2. Nonexistent future turn (?turn_id=99, empty filtered scan) -> Unavailable Checkpoint_turn_mismatch *)
  let empty_scan = make_scan ~keeper_name:"alpha" ~trace_id:alpha_trace [] in
  let v_future =
    RR.read ~config ~keeper_name:"alpha" ~trace_id:alpha_trace
      ~turn_id:99 ~selected_turn_id:99 ~scan:empty_scan ()
  in
  check string "future turn status" "unavailable" (RR.status_to_string v_future.status);
  check (option string) "future turn reason" (Some "checkpoint_turn_mismatch")
    (Option.map RR.unavailable_reason_to_string v_future.reason);
  (* 3. Older historical turn (?turn_id=4 on a ?turn_id=-filtered scan while last_turn_id=5) -> Unavailable *)
  let scan_turn4 = make_scan ~keeper_name:"alpha" ~trace_id:alpha_trace [ turn4_row ] in
  let v_older =
    RR.read ~config ~keeper_name:"alpha" ~trace_id:alpha_trace
      ~turn_id:4 ~selected_turn_id:4 ~full_scan:scan_turn4 ~scan:scan_turn4 ()
  in
  check string "older turn 4 status" "unavailable" (RR.status_to_string v_older.status);
  check (option string) "older turn 4 reason" (Some "checkpoint_turn_mismatch")
    (Option.map RR.unavailable_reason_to_string v_older.reason);
  (* 4. Cross-Keeper real checkpoint on disk (alpha requesting beta's trace_id) -> Trace_not_owned *)
  let beta_forged_scan = make_scan ~keeper_name:"alpha" ~trace_id:beta_trace [] in
  let v_cross =
    RR.read ~config ~keeper_name:"alpha" ~trace_id:beta_trace
      ~scan:beta_forged_scan ()
  in
  check string "cross-keeper status" "unavailable" (RR.status_to_string v_cross.status);
  check (option string) "cross-keeper reason" (Some "trace_not_owned")
    (Option.map RR.unavailable_reason_to_string v_cross.reason)

let () =
  run "causal_origin_and_runtime_lens"
    [ ( "causal_origin"
      , [ test_case "all closed constructors roundtrip" `Quick
            test_causal_origin_roundtrip_all_variants
        ; test_case "strict decode rejects invalid inputs" `Quick
            test_causal_origin_strict_decode_rejects_invalid
        ] )
    ; ( "turn_record"
      , [ test_case "causal_origin roundtrip and legacy decode" `Quick
            test_turn_record_causal_origin_roundtrip_and_legacy
        ; test_case "failure/timeout and exception-cut turn records preserve causal_origin"
            `Quick
            test_keeper_turn_record_persists_causal_origin_on_failure_and_cut
        ; test_case "sampling follows the actual Keeper attempt" `Quick
            test_recorded_sampling_uses_last_runtime
        ; test_case "the model follows the attempt" `Quick test_the_model_follows_the_attempt
        ; test_case "Keeper_causal_origin.of_turn classification" `Quick
            test_keeper_causal_origin_classification
        ; test_case "turn_ctx_cell lineage and Dispatch_caller.without_turn prevent pooled-host leaks"
            `Quick
            test_turn_lineage_cell_and_without_turn
        ; test_case "Keeper_chat_operation_payload origin_turn_ref roundtrip, legacy, and multi-turn batching"
            `Quick
            test_chat_operation_source_origin_turn_ref
        ] )
    ; ( "patchbay_and_verification"
      , [ test_case "Patchbay_passage outbound Turn_ref and legacy decode" `Quick
            test_patchbay_passage_origin_turn_ref_and_legacy
        ; test_case "Verification outbound Turn_ref/Causal_origin and legacy decode"
            `Quick
            test_verification_origin_turn_ref_and_legacy
        ] )
    ; ( "runtime_lens_reasoning_replay"
      , [ test_case "Reasoning_replay_laws verdicts across continuity/projection cases"
            `Quick
            test_reasoning_replay_laws_verdict_cases
        ; test_case "runtime_lens_json projects clean fallback when no verdict exists"
            `Quick
            test_runtime_lens_projects_reasoning_replay_fallback
        ; test_case "RR.read disk-backed checkpoint matching, future/older turn rejection, and cross-keeper isolation"
            `Quick
            test_runtime_lens_read_disk_backed_checkpoint_and_ownership
        ] )
    ]

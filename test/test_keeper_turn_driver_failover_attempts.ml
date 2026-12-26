open Test_keeper_turn_driver_failover_fixture

module Runtime_manifest = Masc.Keeper_runtime_manifest
module Keeper_walk_owner = Masc.Keeper_walk_owner
module Keeper_walk_order = Masc.Keeper_walk_order
module Keeper_walk_rest = Masc.Keeper_walk_rest
module Keeper_lane_walk = Masc.Keeper_lane_walk
module Keeper_turn_driver = Masc.Keeper_turn_driver
module Keeper_attempt_admission = Masc.Keeper_attempt_admission

module Progress = Masc.Keeper_checkpoint_progress

module Agent_run_receipt = Masc.Keeper_agent_run_receipt.For_testing
module Run_facts = Masc.Keeper_run_facts

let dispatch_disposition : Masc.Keeper_attempt_dispatch.t Alcotest.testable =
  Alcotest.testable
    (fun fmt d -> Format.pp_print_string fmt (Masc.Keeper_attempt_dispatch.to_string d))
    ( = )

let advised_catalog =
  {|[[providers]]
id = "own"
kind = "openai_compat"
base_url = "http://127.0.0.1:9"
request_path = "/v1/chat/completions"
auth = "none"
capabilities_base = "openai_chat"

[[models]]
model_id = "advised"
provider_name = "own"
base = "openai_chat"
max_context_tokens = 200000
max_output_tokens = 128
supports_tools = true
supports_native_streaming = false
recommended_temperature = 1.0

[[models]]
model_id = "plain"
provider_name = "own"
base = "openai_chat"
max_context_tokens = 200000
max_output_tokens = 128
supports_tools = true
supports_native_streaming = false
|}

let advised_toml ~endpoint =
  Printf.sprintf
    {|
[runtime]
default = "silent"

[providers.own]
display-name = "Own"
protocol = "openai-compatible-http"
endpoint = %S

[runtime.orders.silent]
steps = [{ service = "own", model = "advised" }]

[runtime.orders.stated]
steps = [{ service = "own", model = "advised", temperature = 0.2 }]

[runtime.orders.unadvised]
steps = [{ service = "own", model = "plain" }]

[runtime.services.own.models.advised]
max-context = 200000
tools-support = true
streaming = false

[runtime.services.own.models.plain]
max-context = 200000
tools-support = true
streaming = false
|}
    endpoint

(* The Keeper's default is one number for every model, and the card of a model
   can ask for another. A turn names its order, so the number is the step's to
   say and not the turn's. *)
let test_a_silent_step_is_sent_what_its_model_recommends () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  let server =
    Exact_output_fixture.start_server ~sw ~net:env#net ~clock:env#clock
      (Exact_output_fixture.Reply
         (Exact_output_fixture.openai_response (`Assoc [ "answer", `String "asked" ])))
  in
  with_model_catalog_content advised_catalog (fun () ->
    with_runtime_config
      (advised_toml ~endpoint:server.Exact_output_fixture.base_url)
      (fun () ->
         let keeper_name = "advised-test" and trace_id = "advised-run" in
         let base_path = Filename.get_temp_dir_name () in
         let keeper_default = Masc.Keeper_config.keeper_unified_temperature () in
         let meta =
           match
             Masc_test_deps.meta_of_json_fixture
               (`Assoc [ "name", `String keeper_name; "trace_id", `String trace_id ])
           with
           | Ok meta -> meta
           | Error detail -> Alcotest.fail detail
         in
         let announced order =
           match
             Masc.Keeper_unified_turn_pre_dispatch.build_runtime_execution
               ~meta ~runtime_id:order ~deferred_runtime_lane:None
           with
           | Ok execution -> execution.temperature
           | Error error -> Alcotest.fail (Agent_core.Error.to_string error)
         in
         let sent order =
           match
             Keeper_turn_driver.run_named
               ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id })
               ~raw_trace:None ~walk_owner:Keeper_walk_owner.One_shot_walk
               ~system_prompt:"You are the runtime failover test Keeper."
               ~runtime_id:order ~keeper_name ~base_path
               ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
               ~temperature:keeper_default ~agent_core_tools:[] ~goal:"answer once"
               ~sw ~net:env#net ()
           with
           | Error error ->
             Alcotest.failf "%s was not answered: %s" order (Agent_core.Error.to_string error)
           | Ok _ ->
             (match List.rev (Exact_output_fixture.request_bodies server) with
              | [] -> Alcotest.failf "%s asked nobody" order
              | body :: _ ->
                Yojson.Safe.Util.(
                  Yojson.Safe.from_string body |> member "temperature" |> to_number))
         in
         List.iter
           (fun (label, order, expected) ->
              Alcotest.(check (float 1e-9)) label expected (sent order);
              Alcotest.(check (float 1e-9)) (label ^ ", as announced") expected (announced order))
           [ "a step that says nothing", "silent", 1.0
           ; "a step that states one keeps it", "stated", 0.2
           ; "a model no card speaks for", "unadvised", keeper_default
           ]))

let event_name event = Runtime_manifest.event_kind_to_string event

let decision_runtime_id = function
  | _, _, Some decision -> string_member "runtime_id" decision
  | event, _, None ->
    Alcotest.failf "missing decision for event %s" (event_name event)

let test_prior_checkpoint_appends_current_goal_once () =
  with_runtime_config runtime_toml_with_lane (fun () ->
    Eio_main.run
    @@ fun env ->
    Eio.Switch.run
    @@ fun sw ->
    Masc_test_deps.init_eio_clock ~sw env;
    let prior_checkpoint =
      { (checkpoint_with_session_id "prior-session") with
        messages =
          [ message ~role:Agent_core.Types.User [ Agent_core.Types.Text "prior goal" ] ]
      }
    in
    let agent_ref = ref None in
    let current_goal = "current goal" in
    (match
       Keeper_turn_driver.run_named ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = prior_checkpoint.session_id }) ~raw_trace:None ~walk_owner:Masc.Keeper_walk_owner.One_shot_walk
         ~system_prompt:"You are the runtime failover test Keeper."
         ~runtime_id:"primary.test_model"
         ~keeper_name:"prior-checkpoint-current-goal"
         ~base_path:(Filename.get_temp_dir_name ()) ~media_store:(Tool_blob_media_store.of_base_path ~base_path:(Filename.get_temp_dir_name ()))
         ~agent_core_tools:[]
         ~goal:current_goal

         ~agent_core_checkpoint:prior_checkpoint
         ~agent_ref
         ~sw
         ~net:env#net
         ()
     with
     | Error _ -> ()
     | Ok _ ->
       Alcotest.fail
         "invalid provider endpoints unexpectedly completed the resumed run");
    let messages =
      match !agent_ref with
      | Some agent -> (Agent_core.Agent.state agent).messages
      | None -> Alcotest.fail "expected resumed AGENT_CORE agent"
    in
    let user_messages =
      List.filter
        (fun (entry : Agent_core.Types.message) ->
           entry.role = Agent_core.Types.User)
        messages
    in
    let current_goal_count =
      List.fold_left
        (fun count (entry : Agent_core.Types.message) ->
           match entry.role, entry.content with
           | Agent_core.Types.User, [ Agent_core.Types.Text text ]
             when String.equal text current_goal ->
             count + 1
           | _ -> count)
        0
        messages
    in
    Alcotest.(check int)
      "prior user plus one current user"
      2
      (List.length user_messages);
    Alcotest.(check int)
      "current goal appended exactly once"
      1
      current_goal_count)

(* A 402 belongs to the candidate's account, so the walk moves to
   the next candidate in the same turn and does not call the first one again. *)
let test_attempt_loop_moves_past_payment_required () =
  let attempts = ref [] in
  let events = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:(fun runtime_id -> runtime_id)
      ~emit_runtime_manifest:(emit_manifest_collector events)
      ~run_attempt:(fun ~idx:_ ~runtime_id candidate ->
        attempts := !attempts @ [ runtime_id ];
        match candidate with
        | "dead.vision_model" ->
          attempt_without_effect
            (Error
               (Agent_core.Error.Api
                  (Llm_provider.Retry.PaymentRequired
                     { status = 402; retry_after = None; message = "Insufficient Balance" })))
            None
        | "live.vision_model" -> attempt_without_effect (Ok runtime_id) None
        | other -> Alcotest.failf "unexpected candidate %s" other)
      [ "dead.vision_model"; "live.vision_model" ]
  in
  (match result with
   | Ok runtime_id ->
     Alcotest.(check string) "the live candidate answers" "live.vision_model" runtime_id
   | Error error ->
     Alcotest.failf
       "the walk stopped at the 402: %s"
       (Agent_core.Error.to_string error));
  Alcotest.(check (list string))
    "each candidate is called once, in order"
    [ "dead.vision_model"; "live.vision_model" ]
    !attempts

(* A candidate a reload removed is a binding that cannot serve, so the walk
   moves to the next candidate in the same turn instead of stopping at the
   missing head with live candidates still untried. *)
let test_attempt_loop_moves_past_missing_candidate () =
  let missing_error =
    match
      Keeper_turn_driver.For_testing.resolve_runtime_candidates [ "runtime.definitely-missing" ]
    with
    | Error e -> e
    | Ok _ -> Alcotest.fail "missing candidate unexpectedly resolved"
  in
  let attempts = ref [] in
  let events = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:(fun runtime_id -> runtime_id)
      ~emit_runtime_manifest:(emit_manifest_collector events)
      ~run_attempt:(fun ~idx:_ ~runtime_id candidate ->
        attempts := !attempts @ [ runtime_id ];
        match candidate with
        | "gone.test_model" -> attempt_without_effect (Error missing_error) None
        | "live.test_model" -> attempt_without_effect (Ok runtime_id) None
        | other -> Alcotest.failf "unexpected candidate %s" other)
      [ "gone.test_model"; "live.test_model" ]
  in
  (match result with
   | Ok runtime_id ->
     Alcotest.(check string) "the live candidate answers" "live.test_model" runtime_id
   | Error error ->
     Alcotest.failf
       "the walk stopped at the missing head: %s"
       (Agent_core.Error.to_string error));
  Alcotest.(check (list string))
    "each candidate is called once, in order"
    [ "gone.test_model"; "live.test_model" ]
    !attempts

(* #38402: an official-client Gate or checkpoint continuation is bound to the
   runtime that settled its vendor session. The turn driver asks every
   candidate the same admission question; a candidate that is another runtime
   is refused with a refusal the walk moves past, so a lane that lists the
   continuation's runtime second still reaches it. A task-reference
   (checkpoint) continuation and a Gate continuation pass the same admission:
   the task reference and the Gate session check run inside the runtime's
   adapter, after it, so no other runtime reaches either check. *)
let continuation_walk ~continuation_runtime_id ~original_attempt candidates =
  let attempts = ref [] in
  let events = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates
      ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:(fun runtime_id -> runtime_id)
      ~emit_runtime_manifest:(emit_manifest_collector events)
      ~run_attempt:(fun ~idx:_ ~runtime_id candidate ->
        attempts := !attempts @ [ runtime_id ];
        let admitted =
          Keeper_attempt_admission.continuation
            ~continuation_runtime_id:(Some continuation_runtime_id)
            ~attempt_runtime_id:candidate
            ~checkpoint_owner:Runtime_execution.Official_client
        in
        match admitted with
        | Error error -> attempt_without_effect (Error error) None
        | Ok () -> attempt_without_effect (original_attempt runtime_id) None)
      candidates
  in
  result, !attempts

let test_continuation_walk_reaches_its_original_runtime () =
  let result, attempts =
    continuation_walk ~continuation_runtime_id:"claude.original_model"
      ~original_attempt:(fun runtime_id -> Ok runtime_id)
      [ "codex.other_model"; "claude.original_model" ]
  in
  (match result with
   | Ok runtime_id ->
     Alcotest.(check string) "the original runtime takes the continuation"
       "claude.original_model" runtime_id
   | Error error ->
     Alcotest.failf "the walk stopped before the original runtime: %s"
       (Agent_core.Error.to_string error));
  Alcotest.(check (list string))
    "the other runtime is refused, then the original runs"
    [ "codex.other_model"; "claude.original_model" ]
    attempts

let test_continuation_admission_names_other_runtime () =
  let refusal_of = function
    | Ok () -> None
    | Error error -> Keeper_official_client_session_refusal.of_core_error error
  in
  Alcotest.(check bool) "another runtime is refused as bound to another runtime" true
    (refusal_of
       (Keeper_attempt_admission.continuation
          ~continuation_runtime_id:(Some "claude.original_model")
          ~attempt_runtime_id:"codex.other_model"
          ~checkpoint_owner:Runtime_execution.Official_client)
     = Some Keeper_official_client_session_refusal.Continuation_on_other_runtime);
  Alcotest.(check bool) "the original runtime is admitted" true
    (Keeper_attempt_admission.continuation
       ~continuation_runtime_id:(Some "claude.original_model")
       ~attempt_runtime_id:"claude.original_model"
       ~checkpoint_owner:Runtime_execution.Official_client
     = Ok ());
  Alcotest.(check bool) "a turn without a continuation is admitted" true
    (Keeper_attempt_admission.continuation
       ~continuation_runtime_id:None
       ~attempt_runtime_id:"codex.other_model"
       ~checkpoint_owner:Runtime_execution.Masc_agent_core
     = Ok ());
  Alcotest.(check bool)
    "the original id now running Agent Core is not a refusal the walk passes"
    true
    (refusal_of
       (Keeper_attempt_admission.continuation
          ~continuation_runtime_id:(Some "claude.original_model")
          ~attempt_runtime_id:"claude.original_model"
          ~checkpoint_owner:Runtime_execution.Masc_agent_core)
     = None)

(* A refusal of the durable session itself stops the walk where it is met:
   the next candidate is never called. *)
let test_session_refusal_every_candidate_meets_stops_walk () =
  List.iter
    (fun refusal ->
       let code = Keeper_official_client_session_refusal.code refusal in
       let result, attempts =
         continuation_walk ~continuation_runtime_id:"claude.original_model"
           ~original_attempt:(fun (_ : string) ->
             Error (Keeper_official_client_session_refusal.core_error refusal))
           [ "claude.original_model"; "codex.other_model" ]
       in
       (match result with
        | Ok runtime_id -> Alcotest.failf "%s: the walk answered from %s" code runtime_id
        | Error error ->
          Alcotest.(check bool) (code ^ ": the walk ends with the refusal") true
            (Keeper_official_client_session_refusal.of_core_error error = Some refusal));
       Alcotest.(check (list string))
         (code ^ ": the next candidate is never called")
         [ "claude.original_model" ]
         attempts)
    [ Keeper_official_client_session_refusal.Task_reference_unbound
    ; Keeper_official_client_session_refusal.Gate_continuation_unresumable
    ]

let test_attempt_loop_stops_on_nonretryable_failure () =
  let attempts = ref [] in
  let events = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:(fun runtime_id -> runtime_id)
      ~emit_runtime_manifest:(emit_manifest_collector events)
      ~run_attempt:(fun ~idx:_ ~runtime_id candidate ->
        attempts := !attempts @ [ runtime_id ];
        match candidate with
        | "primary.test_model" ->
          attempt_without_effect
            (Error (Agent_core.Error.Internal "primary terminal failure"))
            None
        | "fallback.test_model" -> attempt_without_effect (Ok runtime_id) None
        | other -> Alcotest.failf "unexpected candidate %s" other)
      [ "primary.test_model"; "fallback.test_model" ]
  in
  (match result with
   | Ok runtime_id -> Alcotest.failf "unexpected fallback success: %s" runtime_id
   | Error (Agent_core.Error.Internal msg) ->
     Alcotest.(check string) "primary error preserved" "primary terminal failure" msg
   | Error e ->
     Alcotest.failf "expected primary Internal error, got %s" (Agent_core.Error.to_string e));
  Alcotest.(check (list string))
    "attempted candidates"
    [ "primary.test_model" ]
    !attempts;
  let events = List.rev !events in
  Alcotest.(check (list string))
    "manifest events"
    (List.map event_name
       [
         Runtime_manifest.Runtime_routed;
         Runtime_manifest.Runtime_failed;
       ])
    (List.map (fun (event, _, _) -> event_name event) events);
  Alcotest.(check (list string))
    "manifest runtime ids"
    [ "primary.test_model"; "primary.test_model" ]
    (List.map decision_runtime_id events);
  List.iter (fun (event, _, decision) ->
      match event, decision with
      | Runtime_manifest.Runtime_failed, Some json ->
          let open Yojson.Safe.Util in
          Alcotest.(check string) "failed attempt usage is unresolved" "unresolved"
            (json |> member "attempt_usage_status" |> to_string);
          Alcotest.(check bool) "failure is not zero-token consumption" true
            (json |> member "attempt_total_usage" = `Null)
      | _ -> ()) events

let test_failed_lane_receipt_counts_missing_tail () =
  let run = Run_facts.create () in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~on_attempt_error:(fun ~runtime_id ~attempt ~dispatch error ->
        Run_facts.candidate_failed run ~runtime_id ~index:attempt ~dispatch error)
      ~run_attempt:(fun ~idx ~runtime_id:_ candidate ->
        match candidate with
        | "resolved.test_model" ->
          (* Production's [on_runtime_attempt] sees this materialized runtime
             before dispatch. *)
          Run_facts.candidate_called run ~index:idx;
          attempt_without_effect
            (Error (retryable_network_error "resolved candidate failed"))
            None
        | "missing.test_model" ->
          (* A disappeared runtime never reaches [on_runtime_attempt]; its
             typed attempt error is the only receipt observation. *)
          attempt_without_effect
            (Error (Agent_core.Error.Internal "runtime candidate missing"))
            None
        | other -> Alcotest.failf "unexpected candidate %s" other)
      [ "resolved.test_model"; "missing.test_model" ]
  in
  (match result with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "a lane with no winning candidate must fail");
  let count, fallback =
    Agent_run_receipt.lane_attempt_facts
      ~turn_succeeded:false
      ~last_attempt_index:(Run_facts.facts run).last_candidate
  in
  Alcotest.(check int) "receipt retains both routed candidates" 2 count;
  Alcotest.(check bool) "total failure is not a successful fallback" false fallback

let test_attempt_loop_retries_transport_failure_before_checkpoint () =
  let attempts = ref [] in
  let events = ref [] in
  let checkpoint_progress = Progress.create () in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:(fun runtime_id -> runtime_id)
      ~emit_runtime_manifest:(emit_manifest_collector events)
      ~allow_retry:(fun ~runtime_id:_ ~attempt:_ _error ->
        Progress.same_run_retry_allowed checkpoint_progress)
      ~run_attempt:(fun ~idx:_ ~runtime_id candidate ->
        attempts := !attempts @ [ runtime_id ];
        match candidate with
        | "primary.test_model" ->
          attempt_without_effect
            (Error (retryable_network_error "primary network failed"))
            None
        | "fallback.test_model" -> attempt_without_effect (Ok runtime_id) None
        | other -> Alcotest.failf "unexpected candidate %s" other)
      [ "primary.test_model"; "fallback.test_model" ]
  in
  (match result with
   | Ok runtime_id ->
     Alcotest.(check string) "fallback selected" "fallback.test_model" runtime_id
   | Error e ->
     Alcotest.failf
       "expected fallback success, got %s"
       (Agent_core.Error.to_string e));
  Alcotest.(check (list string))
    "attempted candidates"
    [ "primary.test_model"; "fallback.test_model" ]
    !attempts;
  Alcotest.(check bool)
    "transport failed before any checkpoint stage"
    true
    (Progress.same_run_retry_allowed checkpoint_progress);
  let events = List.rev !events in
  Alcotest.(check (list string))
    "manifest events"
    (List.map event_name
       [
         Runtime_manifest.Runtime_routed;
         Runtime_manifest.Runtime_failed;
         Runtime_manifest.Runtime_routed;
         Runtime_manifest.Runtime_completed;
       ])
    (List.map (fun (event, _, _) -> event_name event) events)

let native_settlement_fixture runtime_id : Masc.Keeper_official_client_session_store.t =
  {client_kind=Masc.Keeper_official_client_session_store.Codex;runtime_id;
   phase=Masc.Keeper_official_client_session_store.Settled {session_id="winning-session";turn_id="winning-turn"};
   turn_count=1;
   tool_surface_sha256=Agent_core_sha256.digest_string "winning tools";last_recovery_resolution=None;
   last_transient_release=None;context_frontier=None;updated_at=1.}

let test_cross_owner_fallback_returns_winning_runtime_authority () =
  with_runtime_config runtime_toml_checkpoint_lane (fun () ->
    let runtime runtime_id =
      match Runtime.get_runtime_by_id runtime_id with
      | Some runtime -> runtime
      | None -> Alcotest.failf "missing runtime %s" runtime_id
    in
    let primary = runtime "codex.codex" in
    let fallback = runtime "primary.test_model" in
    let result =
      Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
        ~runtime_id:"checkpoint_lane"
        ~runtime_id_of:(fun (runtime : Runtime_instance.t) -> runtime.id)
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~run_attempt:(fun ~idx ~runtime_id runtime ->
          if String.equal runtime_id primary.id
          then
            attempt_without_effect
              (Keeper_turn_driver.For_testing.selected_runtime_result
                 ~official_client_settlement:(native_settlement_fixture primary.id)
                 runtime ~lane_attempt_index:idx
                 (Error (retryable_network_error "primary failed")))
              None
          else
            attempt_without_effect
              (Keeper_turn_driver.For_testing.selected_runtime_result
                 runtime
                 ~lane_attempt_index:idx
                 (Ok (completed_run_result ())))
              None)
        [ primary; fallback ]
    in
    match result with
    | Error error ->
      Alcotest.failf
        "expected fallback success, got %s"
        (Agent_core.Error.to_string error)
    | Ok selected ->
      Alcotest.(check bool) "failed native candidate cannot transfer its receipt to Core fallback"
        true (selected.official_client_settlement = None);
      Alcotest.(check string)
        "selected runtime id"
        "primary.test_model"
        selected.Keeper_turn_driver.selected_runtime_id;
      Alcotest.(check int)
        "selected context window"
        (Runtime_instance.max_context_of_runtime fallback)
        selected.selected_max_context;
      Alcotest.(check int)
        "fallback candidate wins at lane index 1 (primary at 0 failed first)"
        1
        selected.lane_attempt_index;
      (match selected.checkpoint_owner with
       | Runtime_execution.Masc_agent_core -> ()
       | Runtime_execution.Official_client ->
         Alcotest.fail "fallback checkpoint owner must be AGENT_CORE"))

let test_first_candidate_success_keeps_lane_attempt_index_zero () =
  with_runtime_config runtime_toml_checkpoint_lane (fun () ->
    let primary = Runtime.get_runtime_by_id "codex.codex" in
    let primary =
      match primary with
      | Some runtime -> runtime
      | None -> Alcotest.fail "missing runtime codex.codex"
    in
    let result =
      Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
        ~runtime_id:"checkpoint_lane"
        ~runtime_id_of:(fun (runtime : Runtime_instance.t) -> runtime.id)
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~run_attempt:(fun ~idx ~runtime_id:_ (runtime : Runtime_instance.t) ->
          attempt_without_effect
            (Keeper_turn_driver.For_testing.selected_runtime_result
               ~official_client_settlement:(native_settlement_fixture runtime.id)
               runtime
               ~lane_attempt_index:idx
               (Ok (completed_run_result ())))
            None)
        [ primary ]
    in
    match result with
    | Error error ->
      Alcotest.failf
        "expected first-candidate success, got %s"
        (Agent_core.Error.to_string error)
    | Ok selected ->
      Alcotest.(check bool) "winning native candidate keeps its exact producer settlement"
        true (selected.official_client_settlement = Some (native_settlement_fixture primary.id));
      Alcotest.(check int)
        "no rotation: lane_attempt_index stays 0"
        0
        selected.Keeper_turn_driver.lane_attempt_index)

let test_official_protocol_time () =
  let module Attempt = Masc.Keeper_official_client_attempt in
  let module Clock = Attempt.Response_clock in
  let run report =
    Eio_main.run (fun _ ->
      Attempt.run ~event_bus:None ~keeper_name:"protocol-clock"
        ~effect_cell:(Attempt.Effect_cell.create ())
        (fun ~result_scope:_ recorder ->
          report recorder.response_clock;
          Error (retryable_network_error "fixture")))
  in
  let retry clock =
    Clock.record ~quota_reset_at:800. clock 5.;
    Clock.restart clock
  in
  let local = run retry in
  Alcotest.(check (option (float 0.))) "restarting forgets the previous reset" None
    local.quota_reset_at;
  Alcotest.(check (float 0.)) "local refusal uses its own return time" 12.
    (Attempt.result_time ~now:(fun () -> 12.) local);
  let finished = run (fun clock ->
      retry clock;
      Clock.record ~quota_reset_at:900. clock 10.) in
  Alcotest.(check (float 0.)) "cleanup cannot move the return time" 10.
    (Attempt.result_time ~now:(fun () -> Alcotest.fail "sampled after cleanup") finished);
  Alcotest.(check (option (float 0.))) "the reset belongs to the final attempt"
    (Some 900.) finished.quota_reset_at;
  let recovered = run (fun clock ->
      Clock.record ~quota_reset_at:800. clock 5.;
      Clock.record clock 6.) in
  Alcotest.(check (option (float 0.))) "the last return replaces both fields"
    None recovered.quota_reset_at

let test_preparation_marker_requires_no_prior_dispatch () =
  let module Internal = Keeper_internal_error in
  let error = Internal.guidance_preparation_unavailable ~field:"managed.guidance" "missing asset" in
  let run ?(probe = false) first =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"preparation" ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~composed_request_of:(fun ~attempt ->
        if probe && attempt = 0 then Keeper_lane_walk.Scope_probe_only else Keeper_lane_walk.Not_composed)
      ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
        if String.equal runtime_id "entered" then
          let cause =
            if probe then Agent_core.Error.Api
              (Llm_provider.Retry.RateLimited { retry_after = Some 60.; message = "probe" })
            else retryable_network_error "unknown transport result"
          in
          attempt_without_effect (Error cause) None
        else attempt_rejected_before_dispatch error)
      (if first then ["entered";"preparation"] else ["preparation"]) in
  let failure = function Error error -> error | Ok _ -> Alcotest.fail "expected preparation failure" in
  Alcotest.(check bool) "positive preparation failure retains marker" true
    (Option.is_some (Internal.guidance_preparation_failure (failure (run false))));
  Alcotest.(check bool) "prior entered/unknown transport removes retry authority" true
    (Option.is_none (Internal.guidance_preparation_failure (failure (run true))));
  Alcotest.(check bool) "a probe did not send the turn before the next preparation failure" true
    (Option.is_some (Internal.guidance_preparation_failure (failure (run ~probe:true true))));
  let module Attempt = Masc.Keeper_official_client_attempt in
  let enter error =
    Eio_main.run (fun _ ->
      Attempt.run ~event_bus:None ~keeper_name:"dispatch-test"
        ~effect_cell:(Attempt.Effect_cell.create ())
        (fun ~result_scope:_ _recorder -> Error error))
  in
  let prepared = enter error in
  Alcotest.check dispatch_disposition "finalized preparation marker retains local refusal"
    Masc.Keeper_attempt_dispatch.Rejected_before_dispatch
    (Attempt.dispatch_evidence prepared ~finalized:prepared.result);
  let ordinary = Agent_core.Error.Config (Agent_core.Error.InvalidConfig {field="other";detail="not a witness"}) in
  Alcotest.check dispatch_disposition "finalized Config supersedes the entered client's preparation marker"
    Masc.Keeper_attempt_dispatch.Dispatched
    (Attempt.dispatch_evidence prepared ~finalized:(Error ordinary));
  Alcotest.check dispatch_disposition "unknown transport failure keeps conservative dispatch"
    Masc.Keeper_attempt_dispatch.Dispatched
    (Attempt.dispatch_of_client_result (Error (retryable_network_error "partial write or unknown outcome")));
  Alcotest.check dispatch_disposition "binding refusal is rejected before dispatch"
    Masc.Keeper_attempt_dispatch.Rejected_before_dispatch
    (Attempt.dispatch_of_client_result (Error
         (Agent_core.Error.Api
            (Llm_provider.Retry.InvalidRequest
               { message = "auth status: invalid JSON"
               ; reason = Llm_provider.Retry.Attempt_rejected }))));
  let busy =
    Keeper_provider_refusal.core_error
      (Keeper_provider_refusal.Account_busy { provider = "provider"; account_id = "account" })
  in
  let before = Attempt.refused_before_dispatch busy in
  let entered = enter busy in
  Alcotest.check dispatch_disposition "account admission declined before calling the client"
    Masc.Keeper_attempt_dispatch.Rejected_before_dispatch
    (Attempt.dispatch_evidence before ~finalized:before.result);
  Alcotest.check dispatch_disposition "the same error from an entered client has no local witness"
    Masc.Keeper_attempt_dispatch.Dispatched
    (Attempt.dispatch_evidence entered ~finalized:entered.result)
;;

let test_attempt_loop_retries_provider_wire_failure_same_turn () =
  let attempts = ref [] in
  let deferred = ref 0 in
  let events = ref [] in
  let provider_wire_error =
    Agent_core.Error.Provider
      (Llm_provider.Error.ProviderWireError
         { provider = "test-provider"
         ; format = Llm_provider.Http_error.Sse
         ; kind = Llm_provider.Http_error.Malformed_payload
         ; detail = "malformed SSE payload"
         })
  in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:(fun runtime_id -> runtime_id)
      ~emit_runtime_manifest:(emit_manifest_collector events)
      ~retry_deferral:
        { Keeper_lane_walk.continuation = Keeper_lane_walk.Restart_cycle
        ; on_deferred = (fun _ -> incr deferred)
        }
      ~run_attempt:(fun ~idx:_ ~runtime_id candidate ->
        attempts := !attempts @ [ runtime_id ];
        match candidate with
        | "primary.test_model" ->
          attempt_without_effect (Error provider_wire_error) None
        | "fallback.test_model" -> attempt_without_effect (Ok runtime_id) None
        | other -> Alcotest.failf "unexpected candidate %s" other)
      [ "primary.test_model"; "fallback.test_model" ]
  in
  (match result with
   | Ok runtime_id ->
     Alcotest.(check string)
       "malformed provider stream rotates within the same turn"
       "fallback.test_model"
       runtime_id
   | Error error ->
     Alcotest.failf
       "expected same-turn provider-wire fallback, got %s"
       (Agent_core.Error.to_string error));
  Alcotest.(check (list string))
    "provider-wire failure advances to the next lane candidate"
    [ "primary.test_model"; "fallback.test_model" ]
    !attempts;
  Alcotest.(check int)
    "provider-wire failure does not create a deferred whole-runtime retry"
    0
    !deferred;
  let events = List.rev !events in
  Alcotest.(check int) "both candidate attempts remain observable" 4 (List.length events)

let check_effect_disposition_blocks_same_turn_retry label effect_disposition =
  let attempts = ref [] in
  let deferred = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~allow_retry:(fun ~runtime_id:_ ~attempt:_ _ -> true)
      ~retry_deferral:(collecting_deferral Keeper_lane_walk.Restart_cycle deferred)
      ~runtime_id:"primary.test_model"
      ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id candidate ->
        attempts := !attempts @ [ runtime_id ];
        match candidate with
        | "primary.test_model" ->
          ( Error (retryable_network_error "primary failed after possible effect")
          , None
          , effect_disposition
          , Masc.Keeper_attempt_dispatch.Dispatched )
        | "fallback.test_model" ->
          Alcotest.failf "%s allowed duplicate-capable fallback" label
        | other -> Alcotest.failf "unexpected candidate %s" other)
      [ "primary.test_model"; "fallback.test_model" ]
  in
  (match result with
   | Error error ->
     (match Keeper_internal_error.classify_masc_internal_error error with
      | Some
          (Keeper_internal_error.Provider_attempt_effect_fenced
             { runtime_id = "primary.test_model"
             ; effect_disposition = observed
             ; cause
             }) ->
        Alcotest.(check bool)
          (label ^ " keeps the exact effect disposition")
          true
          (observed = effect_disposition);
        Alcotest.(check bool)
          (label ^ " keeps what failed the attempt")
          true
          (match cause with
           | Keeper_internal_error.Fenced_core core ->
             String.length core.Keeper_request_failure_core.message > 0
           | Keeper_internal_error.Fenced_masc _ -> true)
      | Some other ->
        Alcotest.failf
          "%s returned wrong typed failure %s"
          label
          (Keeper_internal_error.kind_of_masc_internal_error other)
      | None -> Alcotest.failf "%s dropped the typed effect fence" label)
   | Ok _ -> Alcotest.failf "%s unexpectedly succeeded" label);
  Alcotest.(check (list string))
    (label ^ " attempts only the effect owner")
    [ "primary.test_model" ]
    !attempts;
  (* The input is still queued. Without a suffix the next turn would send it to
     the candidate that just failed. The suffix does not start that turn: the
     input could change something outside a second time. *)
  Alcotest.(check (list (pair string (list string))))
    (label ^ " hands the candidate it did not reach to the next turn")
    [ "primary.test_model", [ "fallback.test_model" ] ]
    (List.map
       (fun (hint : Keeper_walk_order.deferred_runtime_lane) ->
          hint.Keeper_walk_order.failed_runtime_id, Keeper_walk_order.deferred_runtime_ids hint)
       !deferred);
  Alcotest.(check (list bool))
    (label ^ " gives no reason for that turn")
    [ false ]
    (List.map Keeper_walk_order.deferred_lane_opens_a_turn !deferred)

let test_attempt_loop_stops_after_effect_attempt () =
  check_effect_disposition_blocks_same_turn_retry
    "effect attempted"
    Masc.Keeper_provider_attempt_effect.Effect_attempted

let test_attempt_loop_fails_closed_without_effect_observation () =
  check_effect_disposition_blocks_same_turn_retry
    "observation unavailable"
    Masc.Keeper_provider_attempt_effect.Observation_unavailable

let test_no_effect_observed_and_account_busy_rotate_to_backup () =
  (* Observed stream drop with zero tool calls ([No_effect_observed]) and
     non-blocking seat contention ([Account_busy]) both rotate cleanly to
     candidate #2 without fencing. *)
  let attempts = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates
      ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id candidate ->
        attempts := !attempts @ [ runtime_id ];
        match candidate with
        | "primary.test_model" ->
          attempt_without_effect
            (Error
               (Keeper_provider_refusal.core_error
                  (Keeper_provider_refusal.Account_busy
                     { provider = "primary"; account_id = "acct-1" })))
            None
        | "secondary.test_model" ->
          attempt_without_effect
            (Error (retryable_network_error "observed stream dropped before any tool call"))
            None
        | "backup.test_model" ->
          attempt_without_effect (Ok "backup-answered") None
        | other -> Alcotest.failf "unexpected candidate %s" other)
      [ "primary.test_model"; "secondary.test_model"; "backup.test_model" ]
  in
  Alcotest.(check (list string))
    "Account_busy and No_effect_observed rotate cleanly to backup"
    [ "primary.test_model"; "secondary.test_model"; "backup.test_model" ]
    !attempts;
  match result with
  | Ok "backup-answered" -> ()
  | Ok other -> Alcotest.failf "unexpected ok %s" other
  | Error err ->
    Alcotest.failf "expected backup success after Account_busy + No_effect_observed, got %s"
      (Agent_core.Error.to_string err)

let test_effect_fence_outranks_an_earlier_overflow () =
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id:_ candidate ->
        match candidate with
        | "small.test_model" ->
          attempt_without_effect
            (Error
               (Agent_core.Error.Api
                  (Agent_core.Retry.ContextOverflow
                     { message = "small context"; limit = Some 1024 })))
            None
        | "effect-owner.test_model" ->
          ( Error (retryable_network_error "failed after an effect")
          , None
          , Masc.Keeper_provider_attempt_effect.Effect_attempted
          , Masc.Keeper_attempt_dispatch.Dispatched )
        | other -> Alcotest.failf "unexpected candidate %s" other)
      [ "small.test_model"; "effect-owner.test_model" ]
  in
  match result with
  | Error error ->
    (match Keeper_internal_error.classify_masc_internal_error error with
     | Some
         (Keeper_internal_error.Provider_attempt_effect_fenced
            { runtime_id = "effect-owner.test_model"
            ; effect_disposition =
                Masc.Keeper_provider_attempt_effect.Effect_attempted
            ; _
            }) ->
       ()
     | Some other ->
       Alcotest.failf
         "later effect fence was replaced by %s"
         (Keeper_internal_error.kind_of_masc_internal_error other)
     | None -> Alcotest.fail "later effect fence was replaced by the first overflow")
  | Ok _ -> Alcotest.fail "effect-fenced lane unexpectedly succeeded"

let test_attempt_loop_blocks_no_progress_when_gate_denies () =
  let attempts = ref [] in
  let gate_calls = ref [] in
  let events = ref [] in
  let checkpoint_after_primary = checkpoint_with_session_id "after-primary" in
  let primary_error = accept_empty_no_progress_error "primary.test_model" in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:(fun runtime_id -> runtime_id)
      ~emit_runtime_manifest:(emit_manifest_collector events)
      ~allow_accept_no_progress_retry:(fun ~runtime_id ~attempt error ->
        gate_calls
        := ( runtime_id,
             attempt,
             Keeper_turn_driver.For_testing.accept_no_progress_should_try_next error )
           :: !gate_calls;
        false)
      ~run_attempt:(fun ~idx:_ ~runtime_id candidate ->
        attempts := !attempts @ [ runtime_id ];
        match candidate with
        | "primary.test_model" ->
          attempt_without_effect
            (Error primary_error)
            (Some checkpoint_after_primary)
        | "fallback.test_model" ->
          Alcotest.fail "no-progress retry gate should block fallback candidate"
        | other -> Alcotest.failf "unexpected candidate %s" other)
      [ "primary.test_model"; "fallback.test_model" ]
  in
  (match result with
   | Error err ->
     Alcotest.(check string)
       "primary no-progress error preserved"
       (Agent_core.Error.to_string primary_error)
       (Agent_core.Error.to_string err)
   | Ok runtime_id ->
     Alcotest.failf "unexpected fallback success: %s" runtime_id);
  Alcotest.(check (list string))
    "attempted candidates"
    [ "primary.test_model" ]
    !attempts;
  (match List.rev !gate_calls with
   | [ (runtime_id, attempt, should_try_next) ] ->
     Alcotest.(check string) "gate runtime" "primary.test_model" runtime_id;
     Alcotest.(check int) "gate attempt" 0 attempt;
     Alcotest.(check bool)
       "gate sees no-progress error"
       true
       should_try_next
   | calls ->
     Alcotest.failf "expected one no-progress gate call, got %d"
       (List.length calls));
  let events = List.rev !events in
  Alcotest.(check (list string))
    "manifest events"
    (List.map event_name
       [
         Runtime_manifest.Runtime_routed;
         Runtime_manifest.Runtime_failed;
       ])
    (List.map (fun (event, _, _) -> event_name event) events)

let accept_no_progress_error ~response_shape ~stop_reason scope =
  Keeper_internal_error.core_error_of_masc_internal_error
    (Keeper_internal_error.Accept_rejected
       { scope
       ; model = Some "runtime"
       ; reason_kind = Some Keeper_internal_error.Accept_no_usable_progress
       ; response_shape
       ; stop_reason
       ; reason = "no usable progress"
       })

(* The three answers the accept gate reads as no progress: nothing, thinking
   only, and a reply cut off at the token limit. *)
let no_progress_heads =
  [ ( "empty"
    , accept_no_progress_error
        ~response_shape:(Some Keeper_internal_error.Accept_response_empty)
        ~stop_reason:None )
  ; ( "thinking only"
    , accept_no_progress_error
        ~response_shape:(Some Keeper_internal_error.Accept_response_thinking_only)
        ~stop_reason:None )
  ; ( "truncated"
    , accept_no_progress_error
        ~response_shape:(Some Keeper_internal_error.Accept_response_blank_text_only)
        ~stop_reason:(Some Agent_core.Types.MaxTokens) )
  ]

(* This pins a premise the deletion of the direct-path rotation relies on, not
   code that deletion changed: with that rotation gone, the lane walk is the
   only way a turn reaches another runtime after a head that made no progress.
   If the walk ever stops at the head, the deletion becomes a regression, and
   this test is what breaks.

   With the walk's default gates, a head that made no progress moves the same
   turn to the lane's next candidate. The defaults are what the one production
   caller passes while no checkpoint stage has been reached: [allow_retry] is
   [same_run_retry_allowed], which is true before a checkpoint and false after
   it, and then the head defers to the next keeper cycle instead. *)
let test_attempt_loop_moves_past_no_progress_by_default () =
  List.iter
    (fun (shape, head_error) ->
       Alcotest.(check bool)
         (shape ^ " is a no-progress answer")
         true
         (Keeper_turn_driver.For_testing.accept_no_progress_should_try_next
            (head_error "primary.test_model"));
       let attempts = ref [] in
       let events = ref [] in
       let result =
         Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
           ~runtime_id:"resilient"
           ~runtime_id_of:(fun runtime_id -> runtime_id)
           ~emit_runtime_manifest:(emit_manifest_collector events)
           ~run_attempt:(fun ~idx:_ ~runtime_id candidate ->
             attempts := !attempts @ [ runtime_id ];
             match candidate with
             | "primary.test_model" ->
               attempt_without_effect (Error (head_error "primary.test_model")) None
             | "fallback.test_model" -> attempt_without_effect (Ok runtime_id) None
             | other -> Alcotest.failf "unexpected candidate %s" other)
           [ "primary.test_model"; "fallback.test_model" ]
       in
       (match result with
        | Ok runtime_id ->
          Alcotest.(check string)
            (shape ^ ": the next lane candidate served")
            "fallback.test_model"
            runtime_id
        | Error err ->
          Alcotest.failf
            "%s: no-progress head ended the walk: %s"
            shape
            (Agent_core.Error.to_string err));
       Alcotest.(check (list string))
         (shape ^ ": the walk tried the head, then the next lane candidate")
         [ "primary.test_model"; "fallback.test_model" ]
         !attempts)
    no_progress_heads

let test_attempt_loop_does_not_gate_network_retry () =
  let attempts = ref [] in
  let gate_called = ref false in
  let events = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:(fun runtime_id -> runtime_id)
      ~emit_runtime_manifest:(emit_manifest_collector events)
      ~allow_accept_no_progress_retry:(fun ~runtime_id:_ ~attempt:_ _ ->
        gate_called := true;
        false)
      ~run_attempt:(fun ~idx:_ ~runtime_id candidate ->
        attempts := !attempts @ [ runtime_id ];
        match candidate with
        | "primary.test_model" ->
          attempt_without_effect
            (Error (retryable_network_error "primary network failed"))
            None
        | "fallback.test_model" -> attempt_without_effect (Ok runtime_id) None
        | other -> Alcotest.failf "unexpected candidate %s" other)
      [ "primary.test_model"; "fallback.test_model" ]
  in
  (match result with
   | Ok runtime_id ->
     Alcotest.(check string) "fallback selected" "fallback.test_model" runtime_id
   | Error e ->
     Alcotest.failf
       "expected fallback success, got %s"
       (Agent_core.Error.to_string e));
  Alcotest.(check bool)
    "network retry does not call no-progress gate"
    false
    !gate_called;
  Alcotest.(check (list string))
    "attempted candidates"
    [ "primary.test_model"; "fallback.test_model" ]
    !attempts;
  Alcotest.(check int)
    "network retry still emits all manifest events"
    4
    (List.length !events)

let test_http_429_preserves_unknown_scope_and_fallback () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    Runtime_quota_window.reset_for_testing ();
    Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
      let attempts = ref [] in
      let result = Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
        ~runtime_id:"quota_lane" ~runtime_id_of:Fun.id
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
          attempts := !attempts @ [runtime_id];
          attempt_without_effect (match runtime_id with
            | "shared_a.test_model" -> Error (rate_limit_error_from_a_429
                ~body:{|{"error":{"message":"rate limited"}}|} ())
            | "shared_b.test_model" -> Error (Agent_core.Error.Provider
                (Llm_provider.Error.RateLimit
                  { provider = "shared_b"; retry_after = None; detail = "rate limited" }))
            | "other.test_model" -> Ok runtime_id
            | other -> Alcotest.failf "unexpected candidate %s" other) None)
        ["shared_a.test_model"; "shared_b.test_model"; "other.test_model"] in
      Alcotest.(check (list string)) "both unknown-scope refusals allow sibling and disjoint fallback"
        ["shared_a.test_model"; "shared_b.test_model"; "other.test_model"] !attempts;
      (match result with
       | Ok id -> Alcotest.(check string) "disjoint candidate completes" "other.test_model" id
       | Error error -> Alcotest.failf "fallback failed: %s" (Agent_core.Error.to_string error));
      List.iter (fun id ->
        (match observed_candidate id with
         | Some
             { Runtime_candidate_backpressure.rate_limit =
                 Some (Runtime_candidate_backpressure.Unknown_scope_rate_limit { retry_after = None; _ })
             ; failed_attempt = None
             } -> ()
         | Some _ | None ->
           Alcotest.fail "rate limit must retain unknown scope and absent hint");
        let scope = Option.get (Runtime.quota_scope_of_runtime_id id) in
        Alcotest.(check bool) "no credential quota inferred" false
          (Runtime_quota_window.is_exhausted ~scope ~now:(Unix.gettimeofday ())))
        ["shared_a.test_model"; "shared_b.test_model"];
      Alcotest.(check (list string)) "independent later resolution demotes only observed candidates"
        ["other.test_model"; "shared_a.test_model"; "shared_b.test_model"]
        (backpressure_order ["shared_a.test_model"; "shared_b.test_model"; "other.test_model"])))
;;

let test_attempt_context_tracks_remaining_untried_candidates () =
  let observed = ref [] in
  let busy_err =
    Keeper_provider_refusal.core_error
      (Keeper_provider_refusal.Account_busy { provider = "p1"; account_id = "acct-1" })
  in
  let _ =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates
      ~walk_owner:Keeper_walk_owner.One_shot_walk
      ~runtime_id:"seat_lane"
      ~runtime_id_of:Fun.id
      ~candidate_dispatchable:(fun _ -> true)
      ~on_attempt_context:(fun ~has_remaining_candidates ->
        observed := has_remaining_candidates :: !observed)
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id:_ _ ->
        attempt_without_effect (Error busy_err) None)
      [ "primary.m"; "backup.m" ]
  in
  Alcotest.(check (list bool))
    "primary sees remaining untried backup; final candidate sees none"
    [ true; false ]
    (List.rev !observed);
  let observed_resumed = ref [] in
  let _ =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates
      ~walk_owner:Keeper_walk_owner.One_shot_walk
      ~runtime_id:"seat_lane"
      ~runtime_id_of:Fun.id
      ~candidate_dispatchable:(fun _ -> true)
      ~member_of:(fun id ->
        if String.equal id "already_failed.m" then Keeper_walk_order.Failed_last else Keeper_walk_order.Untried)
      ~on_attempt_context:(fun ~has_remaining_candidates ->
        observed_resumed := has_remaining_candidates :: !observed_resumed)
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id:_ _ ->
        attempt_without_effect (Error busy_err) None)
      [ "last_untried.m"; "already_failed.m" ]
  in
  Alcotest.(check (list bool))
    "Failed_last tail does not count as an untried backup candidate"
    [ false; false ]
    (List.rev !observed_resumed)
;;

let test_seat_contention_rest_of_failure_is_non_fault_backoff () =
  let now = 1_700_000_000.0 in
  let account_busy =
    Keeper_provider_refusal.core_error
      (Keeper_provider_refusal.Account_busy { provider = "claude"; account_id = "acct-seat-1" })
  in
  let key_refused =
    Keeper_provider_refusal.core_error
      (Keeper_provider_refusal.Key_refused { provider = "openai"; detail = "401" })
  in
  (match
     Keeper_walk_rest.seat_contention_rest_of_failure
       ~now ~error:account_busy ~assignment_id:"lane-a" None
   with
   | Some { Keeper_walk_rest.release_at; waiting_on; basis = Keeper_walk_rest.Failure_response } ->
     Alcotest.(check bool) "rest releases strictly in the future" true (release_at > now);
     Alcotest.(check string) "waiting_on identifies contended account" "acct-seat-1" waiting_on
   | Some { Keeper_walk_rest.basis = Keeper_walk_rest.Observed_path_rest | Keeper_walk_rest.Retry_floor _ | Keeper_walk_rest.Stated_walk_wait _; _ } | None ->
     Alcotest.fail "expected non-fault contention rest for Account_busy without deferred suffix");
  let deferred =
    Keeper_turn_driver.For_testing.make_deferred_runtime_lane
      ~assignment_id:"lane-a"
      ~failed_runtime_id:"a.m"
      ~next_runtime_id:"b.m"
      ~later_runtime_ids:[]
      ~failure:account_busy
  in
  Alcotest.(check bool)
    "deferred backup suffix does not rest on Account_busy"
    true
    (Option.is_none
       (Keeper_walk_rest.seat_contention_rest_of_failure
          ~now ~error:account_busy ~assignment_id:"lane-a" (Some deferred)));
  Alcotest.(check bool)
    "Key_refused is not classified as seat contention backoff"
    true
    (Option.is_none
       (Keeper_walk_rest.seat_contention_rest_of_failure
          ~now ~error:key_refused ~assignment_id:"lane-a" None));
  Alcotest.(check bool)
    "ordinary server error is not classified as seat contention backoff"
    true
    (Option.is_none
       (Keeper_walk_rest.seat_contention_rest_of_failure
          ~now
          ~error:(Agent_core.Error.Api (Llm_provider.Retry.ServerError { status = 500; message = "err" }))
          ~assignment_id:"lane-a"
          None))
;;

let test_attempt_loop_reorders_shared_quota_sibling_same_turn () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    Runtime_quota_window.reset_for_testing ();
    Fun.protect
      ~finally:Runtime_quota_window.reset_for_testing
      (fun () ->
         let attempts = ref [] in
         let result =
           Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
             ~runtime_id:"quota_lane"
             ~runtime_id_of:Fun.id
             ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
             ~run_attempt:(fun ~idx:_ ~runtime_id _candidate ->
               attempts := !attempts @ [ runtime_id ];
               match runtime_id with
               | "shared_a.test_model" ->
                 attempt_without_effect
                   (Error
                      (Agent_core.Error.Provider
                         (Llm_provider.Error.HardQuota
                            { provider = "shared_a"
                            ; refusal = Llm_provider.Retry.Limit_spent
                            ; retry_after = Some 300.0
                            ; detail = "account quota exhausted"
                            })))
                   None
               | "other.test_model" -> attempt_without_effect (Ok runtime_id) None
               | "shared_b.test_model" ->
                 Alcotest.fail
                   "same-credential sibling must move behind the unrelated account"
               | other -> Alcotest.failf "unexpected candidate %s" other)
             [ "shared_a.test_model"; "shared_b.test_model"; "other.test_model" ]
         in
         (match result with
          | Ok runtime_id ->
            Alcotest.(check string)
              "unrelated account serves the turn"
              "other.test_model"
              runtime_id
          | Error error ->
            Alcotest.failf
              "expected unrelated fallback success: %s"
              (Agent_core.Error.to_string error));
         Alcotest.(check (list string))
           "new quota window reorders the remaining walk immediately"
           [ "shared_a.test_model"; "other.test_model" ]
           !attempts))

let test_typed_checkpoint_is_the_same_run_retry_authority () =
  let progress = Progress.create () in
  let primary_error = retryable_network_error "response-stage failure" in
  let events = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates
      ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient" ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(emit_manifest_collector events)
      ~allow_retry:(fun ~runtime_id:_ ~attempt:_ _ -> Progress.same_run_retry_allowed progress)
      ~run_attempt:(fun ~idx:_ ~runtime_id:_ candidate ->
        if candidate <> "primary.test_model" then
          Alcotest.fail "checkpoint stage must block same-run fallback";
        let snapshot = progress_snapshot Agent_core.Agent.After_tool_results_appended in
        Alcotest.(check (result unit string)) "stage without an owner" (Ok ())
          (Progress.observe_sink progress None snapshot);
        attempt_without_effect (Error primary_error) None)
      [ "primary.test_model"; "fallback.test_model" ]
  in
  Alcotest.(check (result string string)) "original error returned"
    (Error (Agent_core.Error.to_string primary_error))
    (Result.map_error Agent_core.Error.to_string result);
  Alcotest.(check int) "only routed and failed manifests emitted" 2 (List.length !events)
;;

let test_attempt_loop_preserves_last_core_error () =
  let events = ref [] in
  let observed_errors = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:(fun runtime_id -> runtime_id)
      ~emit_runtime_manifest:(emit_manifest_collector events)
      ~on_attempt_error:(fun ~runtime_id ~attempt ~dispatch:_ error ->
        observed_errors := (runtime_id, attempt, error) :: !observed_errors)
      ~run_attempt:(fun ~idx:_ ~runtime_id _candidate ->
        attempt_without_effect
          (Error (retryable_network_error (runtime_id ^ " failed")))
          None)
      [ "primary.test_model"; "fallback.test_model" ]
  in
  (match result with
   | Ok _ -> Alcotest.fail "expected final candidate error"
   | Error (Agent_core.Error.Api (Agent_core.Retry.NetworkError { message; _ })) ->
     Alcotest.(check string)
       "last candidate error preserved"
       "fallback.test_model failed"
       message
   | Error e ->
     Alcotest.failf
       "expected final network error, got %s"
       (Agent_core.Error.to_string e));
  let events = List.rev !events in
  Alcotest.(check (list string))
    "failed runtime ids"
    [ "primary.test_model"; "fallback.test_model" ]
    (events
     |> List.filter (fun (event, _, _) ->
       match event with
       | Runtime_manifest.Runtime_failed -> true
       | _ -> false)
     |> List.map decision_runtime_id)
  ;
  let observed_errors = List.rev !observed_errors in
  Alcotest.(check (list (pair string int)))
    "typed attempt observer sees every candidate without changing the terminal error"
    [ "primary.test_model", 0; "fallback.test_model", 1 ]
    (List.map (fun (runtime_id, attempt, _) -> runtime_id, attempt) observed_errors);
  Alcotest.(check bool)
    "attempt observer preserves typed retryability"
    true
    (List.exists
       (fun (_, _, error) -> Agent_core.Error.is_retryable error)
       observed_errors)

let serving_constraint () =
  Llm_provider.Serving_constraint.make
    ~source_kind:Llm_provider.Serving_constraint.Probe
    ~source_ref:"probe://incident/2793"
    ~checked_at_unix_s:0
    ~confidence:Llm_provider.Serving_constraint.High
    ~expires_at_unix_s:200
    ~accepted_through:524298
    ~rejected_from:524299
    ()
  |> Result.get_ok

let input_capacity_error reason =
  Agent_core.Error.Api
    (Agent_core.Retry.InputCapacity
       { message = "typed input-capacity admission"
       ; constraint_ = serving_constraint ()
       ; reason
       })

(* A typed InputCapacity is this binding's [Admission]
   (RFC-one-slot-fault-judgment-for-every-walk.md §3.2): the
   declared input capacity was exceeded, or the input could not be measured,
   before dispatch — a fact about this candidate's binding, not the request.
   Another declared candidate may accept the same semantic input, so the walk
   advances, matching what the exact walk already does for [Binding Admission].
   The typed error stays on the failing candidate's receipt; the lane moves on. *)
let test_attempt_loop_input_capacity_advances_to_measurable_candidate () =
  let attempts = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:(fun runtime_id -> runtime_id)
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id candidate ->
        attempts := !attempts @ [ runtime_id ];
        match candidate with
        | "unmeasurable.test_model" ->
          attempt_without_effect
            (Error
               (input_capacity_error
                  (Agent_core.Retry.Token_measurement_unavailable
                     Llm_provider.Input_token_count.Anthropic_messages_count_tokens)))
            None
        | "measurable.test_model" ->
          (* The measurable candidate serves the same input. *)
          attempt_without_effect (Ok runtime_id) None
        | other ->
          Alcotest.failf
            "MASC advanced to unexpected candidate %s"
            other)
      [ "unmeasurable.test_model"; "measurable.test_model" ]
  in
  (match result with
   | Ok _ -> ()
   | Error error ->
     Alcotest.failf
       "InputCapacity (Admission) should rotate to the measurable candidate: %s"
       (Agent_core.Error.to_string error));
  Alcotest.(check (list string))
    "InputCapacity rotates past the unmeasurable candidate"
    [ "unmeasurable.test_model"; "measurable.test_model" ]
    !attempts

(* A typed ContextOverflow is a per-candidate capacity bound: a later lane
   candidate with a larger context window can still serve the same turn, so
   the walk must continue instead of treating the 400 mapping as terminal. *)
let test_attempt_loop_overflow_tries_next_candidate () =
  let attempts = ref [] in
  let events = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:(fun runtime_id -> runtime_id)
      ~emit_runtime_manifest:(emit_manifest_collector events)
      ~run_attempt:(fun ~idx:_ ~runtime_id candidate ->
        attempts := !attempts @ [ runtime_id ];
        match candidate with
        | "small.test_model" ->
          attempt_without_effect
            (Error (context_overflow_error "prompt exceeds context window"))
            None
        | "large.test_model" -> attempt_without_effect (Ok runtime_id) None
        | other -> Alcotest.failf "unexpected candidate %s" other)
      [ "small.test_model"; "large.test_model" ]
  in
  (match result with
   | Ok runtime_id ->
     Alcotest.(check string)
       "larger-context candidate serves the turn"
       "large.test_model"
       runtime_id
   | Error e ->
     Alcotest.failf
       "expected larger-context fallback success, got %s"
       (Agent_core.Error.to_string e));
  Alcotest.(check (list string))
    "overflow continues the lane walk"
    [ "small.test_model"; "large.test_model" ]
    !attempts

(* When every candidate overflows, the last typed ContextOverflow must be
   preserved so the lane classifier
   ([Keeper_unified_turn_execution.declared_lane_failure_of_error]) still
   reports the capacity bound. *)
let test_attempt_loop_overflow_on_last_candidate_is_terminal () =
  let attempts = ref [] in
  let events = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:(fun runtime_id -> runtime_id)
      ~emit_runtime_manifest:(emit_manifest_collector events)
      ~run_attempt:(fun ~idx:_ ~runtime_id _candidate ->
        attempts := !attempts @ [ runtime_id ];
        attempt_without_effect
          (Error (context_overflow_error (runtime_id ^ " overflow")))
          None)
      [ "small.test_model"; "smaller.test_model" ]
  in
  (match result with
   | Ok _ -> Alcotest.fail "expected terminal overflow"
   | Error err ->
     Alcotest.(check bool)
       "typed overflow preserved through lane exhaustion"
       true
       (is_provider_context_overflow err));
  Alcotest.(check (list string))
    "every candidate attempted before terminal overflow"
    [ "small.test_model"; "smaller.test_model" ]
    !attempts

(* #26530: an overflow on an earlier candidate must survive lane exhaustion.
   Live incident 2026-07-31: glm overflowed, the ollama fallback then failed
   with a rate limit, and the lane returned that rate limit — hiding the
   deterministic capacity bound from the failure route while every cycle
   replayed the same oversized checkpoint. *)
let test_attempt_loop_exhaustion_preserves_earlier_overflow () =
  let attempts = ref [] in
  let attempt_errors = ref [] in
  let lane_terminal = ref None in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:(fun runtime_id -> runtime_id)
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~on_attempt_error:(fun ~runtime_id ~attempt ~dispatch _error ->
        attempt_errors := !attempt_errors @ [ runtime_id, attempt, dispatch ])
      ~on_lane_terminal_error:(fun terminal -> lane_terminal := Some terminal)
      ~composed_request_of:(fun ~attempt ->
        (* The overflowed request was large; the fallback's was small. *)
        match attempt with
        | 0 -> Keeper_lane_walk.Composed { transmitted_bytes = 300_000 }
        | _ -> Keeper_lane_walk.Composed { transmitted_bytes = 1_200 })
      ~run_attempt:(fun ~idx:_ ~runtime_id candidate ->
        attempts := !attempts @ [ runtime_id ];
        match candidate with
        | "small.test_model" ->
          attempt_without_effect
            (Error (context_overflow_error "prompt exceeds context window"))
            (Some (checkpoint_with_session_id runtime_id))
        | "fallback.test_model" ->
          attempt_without_effect
            (Error
               (Agent_core.Error.Api
                  (Agent_core.Retry.RateLimited
                     { retry_after = None; message = "weekly usage limit" })))
            (Some (checkpoint_with_session_id runtime_id))
        | other -> Alcotest.failf "unexpected candidate %s" other)
      [ "small.test_model"; "fallback.test_model" ]
  in
  (match result with
   | Ok _ -> Alcotest.fail "expected exhausted lane"
   | Error err ->
     Alcotest.(check bool)
       "typed overflow outranks the fallback rate limit"
       true
       (is_provider_context_overflow err));
  Alcotest.(check (list string))
    "both candidates attempted"
    [ "small.test_model"; "fallback.test_model" ]
    !attempts;
  (* The last candidate the walk dispatched and the candidate whose error the
     lane returned are two facts: the fallback was dispatched last, the
     overflow came from the first candidate. *)
  Alcotest.(check (list (triple string int dispatch_disposition)))
    "every candidate's own error is observed with its dispatch disposition"
    [ "small.test_model", 0, Masc.Keeper_attempt_dispatch.Dispatched
    ; "fallback.test_model", 1, Masc.Keeper_attempt_dispatch.Dispatched
    ]
    !attempt_errors;
  match !lane_terminal with
  | None -> Alcotest.fail "exhausted lane must report which candidate's error it returned"
  | Some (terminal : Keeper_lane_walk.lane_terminal_error) ->
    Alcotest.(check string)
      "the lane error originates from the overflowed first candidate, not \
       the last dispatched fallback"
      "small.test_model"
      terminal.origin_runtime_id;
    Alcotest.(check string) "checkpoint belongs to earlier terminal-error origin, not last candidate"
      "small.test_model" (Option.get terminal.checkpoint_after).session_id;
    Alcotest.(check int) "origin attempt index is the first walk index" 0 terminal.origin_attempt;
    (* RFC-0521 §4.3: the failed-cycle line sizes the request of the
       candidate whose error it reports, not the last dispatched one. *)
    Alcotest.(check string)
      "the composed request belongs to the overflow's attempt"
      "300000"
      (Keeper_lane_walk.composed_request_to_string terminal.last_composed_request);
    Alcotest.(check bool)
      "the reported lane error is the overflow itself"
      true
      (is_provider_context_overflow terminal.lane_error)

(* Overflow precedence applies only to an exhausted lane: a walk stopped
   mid-lane by a non-retryable error keeps that stopping error, which is the
   immediate operator signal. *)
let test_attempt_loop_midwalk_terminal_outranks_observed_overflow () =
  let attempts = ref [] in
  let lane_terminal = ref None in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:(fun runtime_id -> runtime_id)
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~on_lane_terminal_error:(fun terminal -> lane_terminal := Some terminal)
      ~run_attempt:(fun ~idx:_ ~runtime_id candidate ->
        attempts := !attempts @ [ runtime_id ];
        match candidate with
        | "small.test_model" ->
          attempt_without_effect
            (Error (context_overflow_error "prompt exceeds context window"))
            None
        | "broken.test_model" ->
          attempt_without_effect
            (Error (Agent_core.Error.Internal "hard mid-lane failure"))
            None
        | other ->
          Alcotest.failf "walk must stop before candidate %s" other)
      [ "small.test_model"; "broken.test_model"; "fallback.test_model" ]
  in
  (match result with
   | Ok _ -> Alcotest.fail "expected mid-lane stop"
   | Error (Agent_core.Error.Internal msg) ->
     Alcotest.(check string)
       "stopping error preserved"
       "hard mid-lane failure"
       msg
   | Error e ->
     Alcotest.failf
       "expected stopping Internal error, got %s"
       (Agent_core.Error.to_string e));
  Alcotest.(check (list string))
    "walk stopped at the terminal candidate"
    [ "small.test_model"; "broken.test_model" ]
    !attempts;
  match !lane_terminal with
  | None -> Alcotest.fail "a mid-lane stop must report which candidate's error it returned"
  | Some (terminal : Keeper_lane_walk.lane_terminal_error) ->
    Alcotest.(check (pair string int))
      "the lane error originates from the candidate the walk stopped on"
      ("broken.test_model", 1)
      (terminal.origin_runtime_id, terminal.origin_attempt)

(* A candidate the walk refuses before dispatch is still an attempt error,
   but it reaches the observer as [Rejected_before_dispatch] so a consumer
   can keep it as evidence without naming it as the runtime that answered. *)
let test_attempt_loop_reports_pre_dispatch_refusal_disposition () =
  let attempt_errors = ref [] in
  let lane_terminal = ref None in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:(fun runtime_id -> runtime_id)
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~on_attempt_error:(fun ~runtime_id ~attempt ~dispatch _error ->
        attempt_errors := !attempt_errors @ [ runtime_id, attempt, dispatch ])
      ~on_lane_terminal_error:(fun terminal -> lane_terminal := Some terminal)
      ~run_attempt:(fun ~idx:_ ~runtime_id:_ candidate ->
        match candidate with
        | "resolved.test_model" ->
          attempt_without_effect
            (Error (retryable_network_error "resolved candidate failed"))
            None
        | "missing.test_model" ->
          attempt_rejected_before_dispatch
            (Agent_core.Error.Internal "runtime candidate missing")
        | other -> Alcotest.failf "unexpected candidate %s" other)
      [ "resolved.test_model"; "missing.test_model" ]
  in
  (match result with
   | Ok _ -> Alcotest.fail "expected the refused tail to end the lane"
   | Error (Agent_core.Error.Internal msg) ->
     Alcotest.(check string) "refusal error preserved" "runtime candidate missing" msg
   | Error e ->
     Alcotest.failf "expected the refusal error, got %s" (Agent_core.Error.to_string e));
  Alcotest.(check (list (triple string int dispatch_disposition)))
    "the dispatched candidate and the refused tail carry distinct dispositions"
    [ "resolved.test_model", 0, Masc.Keeper_attempt_dispatch.Dispatched
    ; "missing.test_model", 1, Masc.Keeper_attempt_dispatch.Rejected_before_dispatch
    ]
    !attempt_errors;
  match !lane_terminal with
  | None -> Alcotest.fail "the lane must report which candidate's error it returned"
  | Some (terminal : Keeper_lane_walk.lane_terminal_error) ->
    Alcotest.(check (pair string int))
      "the lane error originates from the refused tail"
      ("missing.test_model", 1)
      (terminal.origin_runtime_id, terminal.origin_attempt)

let test_unmodeled_empty_response_does_not_replay_candidates () =
  let error = Agent_core.Provider_failure_attribution.core_error_of_http_error ~provider:"fixture"
    (Llm_provider.Http_error.ProviderFailure
      {kind=Llm_provider.Http_error.Empty_completion {stop_reason=Llm_provider.Types.Unknown "future_stop"};
       message="original diagnostic"}) in
  let attempts = ref [] in
  let result, hints, rows = same_path_walk ~continuation:resume_chat_operation ["first";"next"]
    (fun ~save candidate ->
      attempts := candidate :: !attempts;
      save Agent_core.Agent.After_tool_results_appended Wrote;
      error) in
  Alcotest.(check (list string)) "one provider attempt" ["first"] (List.rev !attempts);
  Alcotest.(check int) "no deferred whole-runtime retry" 0 (List.length hints);
  Alcotest.(check (list string)) "no same-path resume decision" [] rows;
  Alcotest.(check (result string string)) "original failure is retained"
    (Error (Agent_core.Error.to_string error)) (Result.map_error Agent_core.Error.to_string result)
;;

let access_error_from_http code =
  Agent_core.Provider_failure_attribution.core_error_of_http_error
    ~provider:"candidate-access-fixture"
    (Llm_provider.Http_error.HttpError
       { code; body = Llm_provider.Http_error.Received "candidate access denied"; retry_after_header = None })
;;

(* Exercise the lane with both API and official-client error carriage. Codex
   uses its real boundary projection so a configuration-error regression cannot
   be hidden by constructing the expected core error in the fixture. *)
let candidate_access_errors =
  [ "HTTP 401", access_error_from_http 401
  ; "HTTP 403", access_error_from_http 403
  ; "Claude authentication",
    Agent_core.Error.Provider
      (Llm_provider.Error.AuthError
         { provider = "claude_code"; detail = "login required" })
  ; "Claude authorization",
    Agent_core.Error.Provider
      (Llm_provider.Error.AuthorizationError
         { provider = "claude_code"; detail = "access denied" })
  ; "Codex subscription",
    Masc.Keeper_codex_runtime.For_testing.codex_error_to_core_error ~runtime_id:"first"
      (Runtime_codex_error.Subscription_required "login required")
  ]
;;

let test_candidate_access_denial_reaches_the_next_declared_runtime () =
  List.iter (fun (label, denied) ->
    let attempts = ref [] in
    let result = Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"access-lane" ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
        attempts := runtime_id :: !attempts;
        attempt_without_effect
          (if runtime_id = "denied" then Error denied else Ok runtime_id) None)
      ["denied"; "available"] in
    (match result with
     | Ok selected -> Alcotest.(check string) "available candidate finishes" "available" selected
     | Error error -> Alcotest.failf "%s stopped the lane: %s" label (Agent_core.Error.to_string error));
    Alcotest.(check (list string)) "walk stays inside declared candidates"
      ["denied"; "available"] (List.rev !attempts)) candidate_access_errors
;;

let test_access_failover_preserves_effect_and_caller_authority () =
  List.iter (fun (_label, denied) ->
    List.iter (fun disposition ->
      let attempts = ref 0 in
      let result = Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
        ~runtime_id:"access-lane" ~runtime_id_of:Fun.id
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
          incr attempts;
          if runtime_id <> "denied" then Alcotest.fail "possible effect was replayed";
          ( Error denied
          , None
          , disposition
          , Masc.Keeper_attempt_dispatch.Dispatched ))
        ["denied"; "available"] in
      Alcotest.(check int) "effect owner attempted once" 1 !attempts;
      match result with
      | Error error ->
        (match Keeper_internal_error.classify_masc_internal_error error with
         | Some (Keeper_internal_error.Provider_attempt_effect_fenced { effect_disposition; _ }) ->
           Alcotest.(check bool) "exact effect disposition preserved" true
             (effect_disposition = disposition)
         | _ -> Alcotest.fail "access error lost the effect fence")
      | Ok _ -> Alcotest.fail "effectful access denial unexpectedly succeeded")
      [Masc.Keeper_provider_attempt_effect.Effect_attempted;
       Masc.Keeper_provider_attempt_effect.Observation_unavailable];
    let attempts = ref 0 in
    let deferred = ref [] in
    let result = Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~allow_retry:(fun ~runtime_id:_ ~attempt:_ _ -> false)
      ~retry_deferral:(collecting_deferral Keeper_lane_walk.Restart_cycle deferred)
      ~runtime_id:"access-lane" ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id:_ _ ->
        incr attempts; attempt_without_effect (Error denied) None)
      ["denied"; "available"] in
    Alcotest.(check bool) "caller denial remains an error" true (Result.is_error result);
    Alcotest.(check int) "caller denies immediate second attempt" 1 !attempts;
    Alcotest.(check int) "existing deferred retry path retains the successor" 1 (List.length !deferred))
    candidate_access_errors
;;

let test_exhausted_access_errors_rotate_and_deterministic_requests_remain_terminal () =
  (* A request body that is not valid JSON is this binding's [Admission]
     (RFC-one-slot-fault-judgment-for-every-walk.md §3.2 absorbs
     [Json_parse_error] into [Admission]): the refusal
     happened before dispatch, so another declared candidate may accept the
     same input. The walk rotates, matching the exact walk's [Binding
     Admission] advance. The superseded contract that kept Json_parse_error
     terminal (#37631) is retired by the one-closed-judgment RFC. *)
  let unparsed_request =
    Agent_core.Error.Api
      (Agent_core.Retry.InvalidRequest
         { message = "request body is not valid JSON"
         ; reason = Agent_core.Retry.Json_parse_error
         })
  in
  let cases =
    (* Json_parse_error is now Admission: rotates to the next candidate. *)
    (unparsed_request, ["first"; "last"])
    (* HTTP 400 carries no machine-readable reason, so the lane walk advances to
       the next declared candidate (attempt_rejected_should_try_next). *)
    :: (access_error_from_http 400, ["first"; "last"])
    :: (Masc.Keeper_codex_runtime.For_testing.codex_error_to_core_error ~runtime_id:"first"
          (Runtime_codex_error.Invalid_config "bad path"), ["first"])
    :: List.map (fun (_, error) -> error, ["first"; "last"])
         candidate_access_errors
  in
  List.iter (fun (denied, expected) ->
    let attempts = ref [] in
    let result = Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"access-lane" ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
        attempts := runtime_id :: !attempts; attempt_without_effect (Error denied) None)
      ["first"; "last"] in
    Alcotest.(check (list string)) "no candidate beyond the declared suffix"
      expected (List.rev !attempts);
    match result with
    | Error error -> Alcotest.(check string) "original terminal diagnostic retained"
        (Agent_core.Error.to_string denied) (Agent_core.Error.to_string error)
    | Ok _ -> Alcotest.fail "exhausted lane unexpectedly succeeded") cases
;;

(* The pipeline answers a request it refused to send with [Attempt_rejected].
   Only when no request of the attempt was serialized for sending did no
   provider see it; a refusal after an earlier request went out, and every
   provider answer, stay dispatched. *)
let test_a_pipeline_refusal_is_not_a_dispatched_attempt () =
  let dispatch = Masc.Keeper_agent_core_candidate.dispatch_of_result in
  let pipeline_refusal =
    Agent_core.Error.Api
      (Llm_provider.Retry.InvalidRequest
         { message = "output reservation unknown"
         ; reason = Llm_provider.Retry.Attempt_rejected
         })
  in
  let provider_refusal =
    Agent_core.Error.Api
      (Llm_provider.Retry.InvalidRequest
         { message = "bad parameter"
         ; reason = Llm_provider.Retry.Unknown_invalid_request
         })
  in
  Alcotest.check dispatch_disposition "refused before any request went out"
    Masc.Keeper_attempt_dispatch.Rejected_before_dispatch
    (dispatch ~request_serialized:false (Error pipeline_refusal));
  Alcotest.check dispatch_disposition "refused after an earlier request went out"
    Masc.Keeper_attempt_dispatch.Dispatched
    (dispatch ~request_serialized:true (Error pipeline_refusal));
  Alcotest.check dispatch_disposition "a provider's refusal"
    Masc.Keeper_attempt_dispatch.Dispatched
    (dispatch ~request_serialized:true (Error provider_refusal));
  Alcotest.check dispatch_disposition "a network failure after sending"
    Masc.Keeper_attempt_dispatch.Dispatched
    (dispatch ~request_serialized:true (Error (retryable_network_error "reset")));
  let window_counted_locally =
    Agent_core.Error.Api
      (Llm_provider.Retry.ContextOverflow { message = "window"; limit = None })
  in
  Alcotest.check dispatch_disposition "a window the pipeline counted before sending"
    Masc.Keeper_attempt_dispatch.Rejected_before_dispatch
    (dispatch ~request_serialized:false (Error window_counted_locally));
  Alcotest.check dispatch_disposition "the same window refused by the provider"
    Masc.Keeper_attempt_dispatch.Dispatched
    (dispatch ~request_serialized:true (Error window_counted_locally));
  Alcotest.check dispatch_disposition "no declared context limit"
    Masc.Keeper_attempt_dispatch.Rejected_before_dispatch
    (dispatch ~request_serialized:false
       (Error
          (Agent_core.Error.Config
             (Agent_core.Error.InvalidConfig { field = "max_context"; detail = "none" }))));
  Alcotest.check dispatch_disposition "a transport failure with no request serialized"
    Masc.Keeper_attempt_dispatch.Dispatched
    (dispatch ~request_serialized:false (Error (retryable_network_error "count")));
  let unreadable_media =
    Agent_core.Error.Media
      (Agent_core.History.Missing_bytes (Agent_core.History.stored_of_raw "absent"))
  in
  Alcotest.check dispatch_disposition "history media the store could not read"
    Masc.Keeper_attempt_dispatch.Rejected_before_dispatch
    (dispatch ~request_serialized:false (Error unreadable_media));
  Alcotest.check dispatch_disposition "a media failure after a request went out"
    Masc.Keeper_attempt_dispatch.Dispatched
    (dispatch ~request_serialized:true (Error unreadable_media))
;;

let suites =
  [ ( "attempt loop"
    , [ Alcotest.test_case
            "attempt loop moves past a 402"
            `Quick
            test_attempt_loop_moves_past_payment_required
      ; Alcotest.test_case
            "attempt loop moves past a missing candidate"
            `Quick
            test_attempt_loop_moves_past_missing_candidate
      ; Alcotest.test_case "continuation walk reaches its original runtime" `Quick
            test_continuation_walk_reaches_its_original_runtime
      ; Alcotest.test_case "continuation admission names another runtime" `Quick
            test_continuation_admission_names_other_runtime
      ; Alcotest.test_case "session refusal every candidate meets stops the walk" `Quick
            test_session_refusal_every_candidate_meets_stops_walk
      ; Alcotest.test_case
            "a silent step is sent what its model recommends"
            `Quick
            test_a_silent_step_is_sent_what_its_model_recommends
      ; Alcotest.test_case
            "prior checkpoint appends current goal once"
            `Quick
            test_prior_checkpoint_appends_current_goal_once
      ; Alcotest.test_case
            "attempt loop stops on nonretryable failure"
            `Quick
            test_attempt_loop_stops_on_nonretryable_failure
      ; Alcotest.test_case
            "failed lane receipt counts missing tail"
            `Quick
            test_failed_lane_receipt_counts_missing_tail
      ; Alcotest.test_case
            "transport failure before checkpoint safely falls back"
            `Quick
            test_attempt_loop_retries_transport_failure_before_checkpoint
      ; Alcotest.test_case
            "cross-owner fallback returns winning runtime authority"
            `Quick
            test_cross_owner_fallback_returns_winning_runtime_authority
      ; Alcotest.test_case
            "first-candidate success keeps lane_attempt_index at 0"
            `Quick
            test_first_candidate_success_keeps_lane_attempt_index_zero
      ; Alcotest.test_case "protocol time belongs to the selected return" `Quick
            test_official_protocol_time
      ; Alcotest.test_case "preparation retry requires all attempts undispatched" `Quick
            test_preparation_marker_requires_no_prior_dispatch
      ; Alcotest.test_case
            "provider-wire failure rotates in the same turn"
            `Quick
            test_attempt_loop_retries_provider_wire_failure_same_turn
      ; Alcotest.test_case
            "effect attempt blocks same-turn fallback"
            `Quick
            test_attempt_loop_stops_after_effect_attempt
      ; Alcotest.test_case
            "missing effect observation fails closed"
            `Quick
            test_attempt_loop_fails_closed_without_effect_observation
      ; Alcotest.test_case
            "No_effect_observed and Account_busy rotate cleanly to backup"
            `Quick
            test_no_effect_observed_and_account_busy_rotate_to_backup
      ; Alcotest.test_case
            "effect fence outranks an earlier overflow"
            `Quick
            test_effect_fence_outranks_an_earlier_overflow
      ; Alcotest.test_case
            "attempt loop blocks no-progress when gate denies"
            `Quick
            test_attempt_loop_blocks_no_progress_when_gate_denies
      ; Alcotest.test_case
            "attempt loop moves past no-progress by default"
            `Quick
            test_attempt_loop_moves_past_no_progress_by_default
      ; Alcotest.test_case
            "attempt loop does not gate network retry"
            `Quick
            test_attempt_loop_does_not_gate_network_retry
      ; Alcotest.test_case
            "hard quota reorders shared sibling in same turn"
            `Quick
            test_attempt_loop_reorders_shared_quota_sibling_same_turn
      ; Alcotest.test_case
            "actual HTTP 429 preserves unknown scope and disjoint fallback"
            `Quick
            test_http_429_preserves_unknown_scope_and_fallback
      ; Alcotest.test_case
            "typed checkpoint is same-run retry authority"
            `Quick
            test_typed_checkpoint_is_the_same_run_retry_authority
      ; Alcotest.test_case
            "attempt loop preserves last Agent Core error"
            `Quick
            test_attempt_loop_preserves_last_core_error
      ; Alcotest.test_case
            "context overflow tries next lane candidate"
            `Quick
            test_attempt_loop_overflow_tries_next_candidate
      ; Alcotest.test_case
            "input capacity does not advance MASC lane"
            `Quick
            test_attempt_loop_input_capacity_advances_to_measurable_candidate
      ; Alcotest.test_case
            "context overflow on last candidate stays terminal"
            `Quick
            test_attempt_loop_overflow_on_last_candidate_is_terminal
      ; Alcotest.test_case
            "lane exhaustion preserves earlier overflow"
            `Quick
            test_attempt_loop_exhaustion_preserves_earlier_overflow
      ; Alcotest.test_case
            "mid-lane terminal outranks observed overflow"
            `Quick
            test_attempt_loop_midwalk_terminal_outranks_observed_overflow
      ; Alcotest.test_case
            "pre-dispatch refusal reaches the observer as rejected_before_dispatch"
            `Quick
            test_attempt_loop_reports_pre_dispatch_refusal_disposition
      ; Alcotest.test_case "unmodeled response does not replay candidates" `Quick
            test_unmodeled_empty_response_does_not_replay_candidates
      ; Alcotest.test_case "candidate access denial tries the next runtime" `Quick
            test_candidate_access_denial_reaches_the_next_declared_runtime
      ; Alcotest.test_case "access failover preserves effect and caller authority" `Quick
            test_access_failover_preserves_effect_and_caller_authority
      ; Alcotest.test_case "access exhaustion rotates and deterministic requests remain terminal" `Quick
            test_exhausted_access_errors_rotate_and_deterministic_requests_remain_terminal
      ; Alcotest.test_case
            "a pipeline refusal is not a dispatched attempt"
            `Quick
            test_a_pipeline_refusal_is_not_a_dispatched_attempt
      ; Alcotest.test_case
            "P1-2 attempt context tracks remaining untried candidates"
            `Quick
            test_attempt_context_tracks_remaining_untried_candidates
      ; Alcotest.test_case
            "P1-2 Account_busy seat contention yields non-fault contention backoff"
            `Quick
            test_seat_contention_rest_of_failure_is_non_fault_backoff
      ] )
  ]

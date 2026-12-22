(* The completion-authority judgement call runs on the
   dedicated [verifier_exact] exact-output lane: lane resolution returns the
   admitted slots in frozen declaration order, and [review] fails over in that
   order when a slot produces no usable verdict. *)

module AR = Masc.Task.Anti_rationalization
module Exact_output = Agent_core.Exact_output

let request : AR.review_request =
  { agent_name = "test-keeper"
  ; task_title = "finish concrete task"
  ; task_description = "Implement and verify a concrete task."
  ; completion_notes = "Implemented the change and ran the focused test."
  ; task_id = "test-task"
  ; evidence_refs = []
  ; evidence_images = []
  }
;;

(* Every review is handed a lookup surface. The reviewer is stubbed here, so
   the surface is carried and never dispatched. *)
let lookup : AR.lookup_surface =
  { schemas = []
  ; dispatch =
      (fun ~name ~args:_ ->
         Alcotest.failf "lookup %s dispatched under a stubbed reviewer" name)
  }
;;

let lookup_root = AR.Producer_tree []

let configure_prompt_registry () =
  Prompt_registry.set_markdown_dir
    (Filename.concat (Masc_test_deps.find_project_root ()) "config/prompts")
;;

let with_lane_and_reviewer ~slots ~reviewer f =
  let saved_slots = Atomic.get Workspace_hooks.get_verifier_exact_lane_slots_fn in
  let saved_reviewer = Atomic.get AR.run_llm_reviewer_fn in
  Fun.protect
    ~finally:(fun () ->
      Atomic.set Workspace_hooks.get_verifier_exact_lane_slots_fn saved_slots;
      Atomic.set AR.run_llm_reviewer_fn saved_reviewer)
    (fun () ->
       Atomic.set Workspace_hooks.get_verifier_exact_lane_slots_fn
         (fun () -> Result.map (List.map (fun id -> id, Types_core.Catalog_slot)) (slots ()));
       Atomic.set AR.run_llm_reviewer_fn reviewer;
       f ())
;;

let review_with (req : AR.review_request) () =
  AR.review
    ~question:
      { AR.completion_contract = None
      ; required_evidence = []
      ; evidence_posture = AR.Note_only
      ; few_shot_block = ""; confirmation = None
      }
    ~lookup
    ~lookup_root
    ~provider_rest:Masc.Verification_retry.provider_rest
    ~base_path:(Filename.get_temp_dir_name ())
    req
;;

let review () = review_with request ()

(* A reviewer that answers per slot and records the attempt order. *)
let recording_reviewer calls behaviors =
  fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime ~candidate_kind:_ ~prompt:_ ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_ ~attempt_continuation:_ ~on_runtime_attempt_error:_ () ->
    calls := !calls @ [ evaluator_runtime ];
    match List.assoc_opt evaluator_runtime behaviors with
    | Some behavior -> Result.map
        (fun verdict -> {AR.selected_runtime_id=evaluator_runtime; evaluator_execution = None;verdict}) behavior
    | None ->
      Error
        (Agent_core.Error.Internal
           ("unexpected evaluator slot " ^ evaluator_runtime))
;;

let rate_limited =
  Error
    (Agent_core.Error.Api
       (Agent_core.Error.Retry.RateLimited
          { retry_after = None; message = "rate limited" }))
;;

let budget_refusal =
  Error
    (Agent_core.Error.Agent
       (Agent_core.Error.HookExecutionFailed
          { hook_name = "model_input_projection"
          ; stage = "turn:parse"
          ; tool_name = None
          ; tool_use_id = None
          ; detail = "newest conversation atom does not fit the model input budget"
          }))
;;

let test_failover_follows_declared_slot_order () =
  let calls = ref [] in
  with_lane_and_reviewer
    ~slots:(fun () -> Ok [ "slot-a"; "slot-b"; "slot-c" ])
    ~reviewer:
      (recording_reviewer
         calls
         [ "slot-a", rate_limited; "slot-b", Ok (Some (AR.Approve "")) ])
    (fun () ->
       let result = review () in
       Alcotest.(check (list string))
         "attempts follow the declared slot order and stop at the first verdict"
         [ "slot-a"; "slot-b" ]
         !calls;
       Alcotest.(check string)
         "gate"
         "structured_tool"
         (AR.gate_to_string result.AR.gate);
       Alcotest.(check string)
         "the winning slot is the recorded evaluator runtime"
         "slot-b"
         result.evaluator_runtime;
       match result.verdict with
       | Some (AR.Approve _) -> ()
       | Some (AR.Reject { reason; flaws = _ }) -> Alcotest.failf "unexpected reject: %s" reason
       | None -> Alcotest.fail "failover lost the second slot's verdict")
;;

let test_first_slot_success_never_fails_over () =
  let calls = ref [] in
  with_lane_and_reviewer
    ~slots:(fun () -> Ok [ "slot-a"; "slot-b" ])
    ~reviewer:(recording_reviewer calls [ "slot-a", Ok (Some (AR.Approve "")) ])
    (fun () ->
       let result = review () in
       Alcotest.(check (list string)) "one attempt only" [ "slot-a" ] !calls;
       Alcotest.(check string) "evaluator runtime" "slot-a" result.evaluator_runtime)
;;

let test_invalid_verdict_fails_over () =
  let calls = ref [] in
  with_lane_and_reviewer
    ~slots:(fun () -> Ok [ "slot-a"; "slot-b" ])
    ~reviewer:
      (recording_reviewer
         calls
         [ "slot-a", Ok None; "slot-b", Ok (Some (AR.Reject { reason = "missing evidence"; flaws = None })) ])
    (fun () ->
       let result = review () in
       Alcotest.(check (list string))
         "a reply without a verdict tool call yields to the next slot"
         [ "slot-a"; "slot-b" ]
         !calls;
       Alcotest.(check string) "evaluator runtime" "slot-b" result.evaluator_runtime;
       match result.verdict with
       | Some (AR.Reject { reason; flaws = _ }) ->
         Alcotest.(check string) "reason" "missing evidence" reason
       | Some (AR.Approve _) -> Alcotest.fail "unexpected approve"
       | None -> Alcotest.fail "failover lost the second slot's verdict")
;;

let test_exhaustion_preserves_any_retryable_attempt () =
  let calls = ref [] in
  with_lane_and_reviewer
    ~slots:(fun () -> Ok [ "slot-a"; "slot-b" ])
    ~reviewer:
      (recording_reviewer calls [ "slot-a", rate_limited; "slot-b", budget_refusal ])
    (fun () ->
       let result = review () in
       Alcotest.(check (list string)) "both slots tried" [ "slot-a"; "slot-b" ] !calls;
       Alcotest.(check string)
         "gate"
         "evaluator_unavailable"
         (AR.gate_to_string result.AR.gate);
       Alcotest.(check string)
         "the last attempted slot is the reported evaluator runtime"
         "slot-b"
         result.evaluator_runtime;
       Alcotest.(check (list string))
         "a transient slot is not masked by a later non-retryable fallback, and the retry \
          follows it, not the final diagnostic"
         ["slot-a"] result.retryable_runtimes;
       Alcotest.(check bool) "no fabricated verdict" true (Option.is_none result.verdict))
;;

let test_nested_runtime_retryable_attempt_survives_terminal_error () =
  with_lane_and_reviewer
    ~slots:(fun () -> Ok [ "slot-a" ])
    ~reviewer:
      (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_ ~prompt:_
           ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_
           ~attempt_continuation:_ ~on_runtime_attempt_error () ->
         on_runtime_attempt_error
           ~runtime_id:"glm.test-model"
           ~attempt:0
           ~dispatch:Masc.Keeper_attempt_dispatch.Dispatched
           (Agent_core.Error.Api
              (Agent_core.Error.Retry.RateLimited
                 { retry_after = None; message = "rate limited" }));
         budget_refusal)
    (fun () ->
       let result = review () in
       Alcotest.(check (list string))
         "a nested transient candidate is not masked by its terminal fallback and keeps its \
          own rest identity"
         ["glm.test-model"] result.retryable_runtimes;
       Alcotest.(check string)
         "terminal fallback remains the reported reason"
         (match budget_refusal with
          | Error error -> Agent_core.Error.to_string error
          | Ok _ -> Alcotest.fail "budget refusal fixture must be an error")
         (Option.value result.fallback_reason ~default:""))
;;

let test_nested_retry_does_not_invent_a_serving_outer_slot () =
  with_lane_and_reviewer
    ~slots:(fun () -> Ok ["outer-slot"])
    ~reviewer:(fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_ ~prompt:_
        ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_
        ~attempt_continuation:_ ~on_runtime_attempt_error () ->
      let failure = Agent_core.Error.Api
          (Agent_core.Error.Retry.RateLimited
             {retry_after=Some 300.0; message="nested rate limit"}) in
      on_runtime_attempt_error ~runtime_id:"nested-provider" ~attempt:1
        ~dispatch:Masc.Keeper_attempt_dispatch.Dispatched failure;
      Error failure)
    (fun () ->
      let result = review () in
      Alcotest.(check (list string)) "only dispatched retryable candidates own the retry"
        ["nested-provider"] result.retryable_runtimes)
;;

let test_exhaustion_reports_all_nonretryable_attempts () =
  let calls = ref [] in
  with_lane_and_reviewer
    ~slots:(fun () -> Ok [ "slot-a"; "slot-b" ])
    ~reviewer:
      (recording_reviewer
         calls
         [ "slot-a", budget_refusal; "slot-b", budget_refusal ])
    (fun () ->
       let result = review () in
       Alcotest.(check (list string)) "both slots tried" [ "slot-a"; "slot-b" ] !calls;
       Alcotest.(check (list string))
         "all typed evaluator errors are non-retryable, so no retryable candidate is invented"
         [] result.retryable_runtimes)
;;

(* task-2402 (2026-10-20): the review's last slot answered a 429 hard quota
   that stated a 2,025-second reset, and the review stopped for good because
   the in-call retry predicate calls every [HardQuota] non-retryable. The
   constitution keeps an awaiting submission reviewed with no retry cap,
   waiting only until a refusing slot's provider rest ends. Two catalog rows,
   so one path can rest on its own quota scope while the other serves. *)
let resting_slot = "quota_slot.test_model"
let serving_slot = "serving_slot.test_model"
let rest_sec = 2024.751

let with_rest_runtimes f =
  let saved = Runtime.For_testing.snapshot () in
  let path = Filename.temp_file "verifier-provider-rest-" ".toml" in
  Fun.protect
    ~finally:(fun () ->
      Runtime_quota_window.reset_for_testing ();
      Runtime.For_testing.restore saved;
      Sys.remove path)
    (fun () ->
       Out_channel.with_open_bin path (fun out -> output_string out {|[runtime]
default = "main"
[runtime.orders.main]
steps = [
  { service = "quota_slot", model = "test_model" },
  { service = "serving_slot", model = "test_model" },
]
[providers.quota_slot]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1/v1"
[providers.serving_slot]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:2/v1"
[runtime.services.quota_slot.models.test_model]
max-context = 200000
tools-support = true
[runtime.services.serving_slot.models.test_model]
max-context = 200000
tools-support = true
|});
       (match Runtime.init_default ~config_path:path with
        | Ok () -> ()
        | Error detail -> Alcotest.fail detail);
       Runtime_quota_window.reset_for_testing ();
       f ())
;;

let resting_scope () = Option.get (Runtime.quota_scope_of_runtime_id resting_slot)

let claude_code_hard_quota ~retry_after =
  Agent_core.Error.Provider
    (Llm_provider.Error.HardQuota
       { provider = "claude_code"
       ; retry_after
       ; detail = "Claude Code quota blocked (rate_limit=rejected api_status=429)"
       })
;;

let account_refused =
  Agent_core.Error.Api
    (Agent_core.Error.Retry.AuthorizationError { message = "usage window exhausted" })
;;

(* The walk inside a slot reports its own candidate's failure before the slot
   answers with the same error, which is the live shape; a slot whose walk
   reports nothing is classified from its terminal error alone. *)
let failing_slot_reviewer ~reports_attempt error =
  fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime ~candidate_kind:_ ~prompt:_ ?system_prompt:_ ?goal_blocks:_
      ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_ ~attempt_continuation:_ ~on_runtime_attempt_error () ->
    if reports_attempt
    then
      on_runtime_attempt_error
        ~runtime_id:evaluator_runtime
        ~attempt:0
        ~dispatch:Masc.Keeper_attempt_dispatch.Dispatched
        error;
    Error error
;;

let reviewed_stop ~slot ~reports_attempt error =
  with_lane_and_reviewer
    ~slots:(fun () -> Ok [ slot ])
    ~reviewer:(failing_slot_reviewer ~reports_attempt error)
    (fun () -> Masc.Completion_authority_agent.For_testing.not_reviewed_of_result (review ()))
;;

(* The rest the provider walk records for each refusal shape: the reset a
   hard quota states ([note_quota]), and the reset of a spent usage window it
   reads after a 403 ([Runtime_provider_usage_read]). The classification
   reads that record, so the refusal's error class does not decide. *)
let test_a_provider_rest_retries_the_review_when_the_rest_ends () =
  let module CA = Masc.Completion_authority_agent.For_testing in
  with_rest_runtimes (fun () ->
    List.iter
      (fun (shape, error) ->
         List.iter
           (fun reports_attempt ->
              let label =
                Printf.sprintf "%s, %s" shape
                  (if reports_attempt then "walk-reported" else "terminal-only")
              in
              let now = Unix.gettimeofday () in
              Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused ~scope:(resting_scope ()) ~resets_at:(now +. rest_sec);
              let cause = reviewed_stop ~slot:resting_slot ~reports_attempt error in
              (match cause with
               | CA.Not_reviewed { retryable_runtimes; _ } ->
                 Alcotest.(check (list string))
                   (label ^ ": the resting slot can review again")
                   [ resting_slot ]
                   retryable_runtimes
               | CA.Execution_pending _ | CA.Execution_repair_required _
               | CA.Infrastructure_unavailable _ | CA.Commit_failed _ | CA.Raised _ ->
                 Alcotest.fail "a verdict-less review is recorded as Not_reviewed");
              (match CA.retry_request_of_stop_cause cause with
               | CA.Retry_requested -> ()
               | CA.Observe_original_requested | CA.No_retry_requested ->
                 Alcotest.failf "%s: a provider rest with a stated reset stopped the review" label);
              Alcotest.(check (float 0.001))
                (label ^ ": the retry waits until the stated reset, not the pulse")
                rest_sec
                (CA.retry_delay_sec ~retry_interval_sec:60.0 ~now cause);
              (match cause with
               | CA.Not_reviewed fields ->
                 let with_serving_slot =
                   CA.Not_reviewed
                     { fields with retryable_runtimes = [ resting_slot; serving_slot ] }
                 in
                 Alcotest.(check (float 0.001))
                   (label ^ ": a candidate that already serves keeps the pulse")
                   60.0
                   (CA.retry_delay_sec ~retry_interval_sec:60.0 ~now with_serving_slot)
               | CA.Execution_pending _ | CA.Execution_repair_required _
               | CA.Infrastructure_unavailable _ | CA.Commit_failed _ | CA.Raised _ -> ());
              Runtime_quota_window.reset_for_testing ())
           [ true; false ])
      [ "hard quota with a stated reset", claude_code_hard_quota ~retry_after:(Some rest_sec)
      ; "403 with a spent usage window", account_refused
      ])
;;

let test_a_rest_expiring_inside_one_slot_still_retries () =
  let module Driver = Masc.Keeper_turn_driver in
  let module CA = Masc.Completion_authority_agent.For_testing in
  with_rest_runtimes (fun () ->
    List.iter
      (fun (label, first_error) ->
         let reviewer ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime ~candidate_kind:_ ~prompt:_
             ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_
             ~attempt_continuation:_ ~on_runtime_attempt_error () =
           Driver.For_testing.attempt_runtime_candidates
             ~walk_owner:Driver.One_shot_walk
             ~runtime_id:evaluator_runtime ~runtime_id_of:Fun.id
             ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
             ~on_attempt_error:on_runtime_attempt_error
             ~read_usage_after_account_refusal:(fun candidate ->
               if candidate = resting_slot then
                 Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused ~scope:(resting_scope ())
                   ~resets_at:(Unix.gettimeofday () +. rest_sec))
             ~run_attempt:(fun ~idx:_ ~runtime_id candidate ->
               let error =
                 if candidate = resting_slot then first_error
                 else (
                   (* Advance the real quota store's expiry boundary while
                      the second candidate owns the slot; no sleep or wall
                      clock race is needed to prune the first candidate's
                      previously stated rest. *)
                   let release_at =
                     match Runtime_quota_window.active_until ~scope:(resting_scope ())
                         ~now:(Unix.gettimeofday ()) with
                     | Some release_at -> release_at
                     | None -> Alcotest.fail "the first refusal must record its rest"
                   in
                   Alcotest.(check (option (float 0.))) "the later candidate outlives reset"
                     None (Runtime_quota_window.active_until ~scope:(resting_scope ()) ~now:release_at);
                   Agent_core.Error.Config
                     (Agent_core.Error.InvalidConfig { field = runtime_id; detail = "unusable fallback" }))
               in
               Error error, None, Masc.Keeper_provider_attempt_effect.No_effect_observed,
               Masc.Keeper_attempt_dispatch.Dispatched)
             [ resting_slot; serving_slot ]
         in
         let cause = with_lane_and_reviewer
             ~slots:(fun () -> Ok [ resting_slot ]) ~reviewer
             (fun () -> CA.not_reviewed_of_result (review ())) in
         (match cause with
          | CA.Not_reviewed { retryable_runtimes; _ } ->
            Alcotest.(check (list string)) label [ resting_slot ] retryable_runtimes
          | CA.Execution_pending _ | CA.Execution_repair_required _
               | CA.Infrastructure_unavailable _ | CA.Commit_failed _ | CA.Raised _ ->
            Alcotest.fail "the exhausted slot is Not_reviewed");
         Alcotest.(check (float 0.)) "an expired rest retries on the normal pulse"
           60. (CA.retry_delay_sec ~retry_interval_sec:60. ~now:(Unix.gettimeofday ()) cause);
         Runtime_quota_window.reset_for_testing ())
      [ "hard quota reset expires inside the slot", claude_code_hard_quota ~retry_after:(Some rest_sec)
      ; "403 usage reset expires inside the slot", account_refused ])
;;

(* task-4954 (2026-12-14): the first slot's provider rested on a stated
   reset, and the second slot answered without calling the report tool. The
   answering slot was left out of the retry, so the review waited 22 hours
   for the first slot's reset while the second slot kept serving. *)
let test_a_slot_that_answers_without_a_report_reviews_again_on_the_pulse () =
  let module CA = Masc.Completion_authority_agent.For_testing in
  with_rest_runtimes (fun () ->
    let now = Unix.gettimeofday () in
    Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
      ~scope:(resting_scope ()) ~resets_at:(now +. rest_sec);
    let reviewer ~base_path ?sw ?execution_owner ~evaluator_runtime ~candidate_kind ~prompt
        ?system_prompt ?goal_blocks ~report_tool_schema ~lookup ~on_tool_result
        ~attempt_continuation ~on_runtime_attempt_error () =
      if evaluator_runtime = resting_slot then
        failing_slot_reviewer ~reports_attempt:true
          (claude_code_hard_quota ~retry_after:(Some rest_sec))
          ~base_path ?sw ?execution_owner ~evaluator_runtime ~candidate_kind ~prompt
          ?system_prompt ?goal_blocks ~report_tool_schema ~lookup ~on_tool_result
          ~attempt_continuation ~on_runtime_attempt_error ()
      else Ok {AR.selected_runtime_id=evaluator_runtime; evaluator_execution=None; verdict=None} in
    let observed = ref [] in
    let cause = with_lane_and_reviewer
        ~slots:(fun () -> Ok [ resting_slot; serving_slot ]) ~reviewer
        (fun () ->
           CA.not_reviewed_of_result
             (AR.run
                ~on_execution:(fun observation -> observed := !observed @ [ observation ])
                ~log_info:ignore ~log_warn:ignore
                ~render_prompt:(fun () -> Ok "review prompt")
                ~lookup
                ~provider_rest:Masc.Verification_retry.provider_rest
                ~base_path:(Filename.get_temp_dir_name ())
                ())) in
    (match cause with
     | CA.Not_reviewed { retryable_runtimes; _ } ->
       Alcotest.(check (list string)) "the answering slot can review again beside the resting one"
         [ resting_slot; serving_slot ] retryable_runtimes
     | CA.Execution_pending _ | CA.Execution_repair_required _
     | CA.Infrastructure_unavailable _ | CA.Commit_failed _ | CA.Raised _ ->
       Alcotest.fail "a verdict-less review is recorded as Not_reviewed");
    Alcotest.(check (float 0.001)) "the retry keeps the pulse, not the other slot's reset"
      60.0 (CA.retry_delay_sec ~retry_interval_sec:60.0 ~now cause);
    Alcotest.(check bool) "the host learns that the reply carried no report" true
      (List.exists (function
         | AR.Reply_received { runtime_id; report = AR.No_report_call } -> runtime_id = serving_slot
         | AR.Reply_received { report = AR.Verdict_reported; _ } | AR.Admission_refused
         | AR.Attempt_failed _ -> false) !observed))
;;

let test_a_lone_slot_that_answers_without_a_report_arms_a_retry () =
  let module CA = Masc.Completion_authority_agent.For_testing in
  let calls = ref [] in
  let cause = with_lane_and_reviewer
      ~slots:(fun () -> Ok [ "slot-a" ])
      ~reviewer:(recording_reviewer calls [ "slot-a", Ok None ])
      (fun () -> CA.not_reviewed_of_result (review ())) in
  (match cause with
   | CA.Not_reviewed { retryable_runtimes; _ } ->
     Alcotest.(check (list string)) "the slot that answered is the retry" [ "slot-a" ] retryable_runtimes
   | CA.Execution_pending _ | CA.Execution_repair_required _
   | CA.Infrastructure_unavailable _ | CA.Commit_failed _ | CA.Raised _ ->
     Alcotest.fail "a verdict-less review is recorded as Not_reviewed");
  match CA.retry_request_of_stop_cause cause with
  | CA.Retry_requested -> ()
  | CA.Observe_original_requested | CA.No_retry_requested ->
    Alcotest.fail "an answer without a report stopped the review"
;;

(* Failures that time alone does not change still stop and leave the move to
   the producer or the operator: a refused credential, a configuration error,
   a quota whose end the provider never stated (the walk records it as an
   observed rest with no reset), and a 403 the walk recorded no window for. *)
let test_failures_time_does_not_change_still_stop_the_review () =
  let module CA = Masc.Completion_authority_agent.For_testing in
  with_rest_runtimes (fun () ->
    List.iter
      (fun (label, record_rest, error) ->
         record_rest ();
         let cause = reviewed_stop ~slot:resting_slot ~reports_attempt:true error in
         (match cause with
          | CA.Not_reviewed { retryable_runtimes; _ } ->
            Alcotest.(check (list string)) (label ^ ": no candidate can review again") []
              retryable_runtimes
          | CA.Execution_pending _ | CA.Execution_repair_required _
               | CA.Infrastructure_unavailable _ | CA.Commit_failed _ | CA.Raised _ ->
            Alcotest.fail "a verdict-less review is recorded as Not_reviewed");
         (match CA.retry_request_of_stop_cause cause with
          | CA.Observe_original_requested | CA.No_retry_requested -> ()
          | CA.Retry_requested -> Alcotest.failf "%s armed a retry" label);
         Runtime_quota_window.reset_for_testing ())
      [ ( "auth refused"
        , ignore
        , Agent_core.Error.Api (Agent_core.Error.Retry.AuthError { message = "invalid api key" }) )
      ; ( "invalid config"
        , ignore
        , Agent_core.Error.Config
            (Agent_core.Error.InvalidConfig { field = "verification.system"; detail = "missing" }) )
      ; ( "hard quota with no stated reset"
        , (fun () -> Runtime_quota_window.note_observed_exhausted ~source:Runtime_quota_window.Provider_quota_refused ~scope:(resting_scope ()))
        , claude_code_hard_quota ~retry_after:None )
      ; "403 with no recorded window", ignore, account_refused
      ])
;;

(* Recorded images ride to the reviewer as attached blocks
   after the prompt text. An imageless request sends no blocks at all — the
   prompt string stays the whole goal, as before this channel existed. *)
let image_request =
  { request with
    evidence_images =
      [ { AR.image_reference = "artifact:shot.png"
        ; image_sha256 = "e3b0c442"
        ; image_bytes = 3
        ; image_media_type = "image/png"
        ; image_body_base64 = "aGk="
        }
      ]
  }
;;

let test_recorded_images_ride_to_the_reviewer_as_blocks () =
  let received = ref None in
  with_lane_and_reviewer
    ~slots:(fun () -> Ok [ "slot-a" ])
    ~reviewer:
      (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_ ~prompt:_ ?system_prompt:_ ?goal_blocks
           ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_
           ~attempt_continuation:_ ~on_runtime_attempt_error:_ () ->
         received := goal_blocks;
         Ok {AR.selected_runtime_id="slot-a"; evaluator_execution = None;verdict=Some (AR.Approve "")})
    (fun () ->
       ignore (review_with image_request ());
       (match !received with
        | Some
            [ Agent_core.Types.Text prompt
            ; Agent_core.Types.Image { media_type; source = Agent_core.Types.Stored stored } ] ->
          Alcotest.(check string)
            "the image block carries the recorded media type" "image/png"
            media_type;
          Alcotest.(check bool)
            "the image block names the recorded body" true
            (stored = Agent_core.History.stored_of_raw "hi");
          Alcotest.(check bool) "the prompt text rides as the first block" true
            (String.length prompt > 0)
        | blocks ->
          Alcotest.failf "expected the prompt text and one image block, got %s"
            (match blocks with
             | None -> "no blocks"
             | Some blocks ->
               Printf.sprintf "%d blocks" (List.length blocks)));
       ignore (review ());
       Alcotest.(check bool) "an imageless review sends no blocks" true
         (!received = None))
;;

let test_unconfigured_lane_is_unavailable_not_rerouted () =
  with_lane_and_reviewer
    ~slots:
      (fun () ->
         Error
           "exact-output lane \"verifier_exact\" is not configured")
    ~reviewer:(recording_reviewer (ref []) [])
    (fun () ->
       let result = review () in
       Alcotest.(check string)
         "gate"
         "evaluator_unavailable"
         (AR.gate_to_string result.AR.gate);
       Alcotest.(check string)
         "no runtime is invented for a missing lane"
         "unresolved"
         result.evaluator_runtime;
       (* An unconfigured lane produces no evaluator call, so there is no
          typed error to classify and no candidate to retry: the lane is
          missing from configuration and repeating the review on a timer
          would not add it. *)
       Alcotest.(check (list string))
         "no evaluator error to classify"
         []
         result.retryable_runtimes;
       match result.fallback_reason with
       | Some detail ->
         Alcotest.(check bool)
           "the deferral names the lane"
           true
           (String_util.contains_substring detail "verifier_exact")
       | None -> Alcotest.fail "unconfigured lane must carry a reason")
;;

let test_acquired_candidate_kinds_survive_failover () =
  let seen = ref [] in
  let reviewer ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime ~candidate_kind ~prompt:_
      ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_
      ~attempt_continuation:_ ~on_runtime_attempt_error:_ () =
    seen := !seen @ [evaluator_runtime, candidate_kind];
    Atomic.set Workspace_hooks.get_verifier_exact_lane_slots_fn
      (fun () -> Error "new acquisition is now fenced");
    if evaluator_runtime = "catalog" then rate_limited
    else Ok {AR.selected_runtime_id=evaluator_runtime; evaluator_execution = None; verdict=Some (AR.Approve "")}
  in
  with_lane_and_reviewer ~slots:(fun () -> Error "installed below") ~reviewer
    (fun () ->
      Atomic.set Workspace_hooks.get_verifier_exact_lane_slots_fn
        (fun () -> Ok ["catalog", Types_core.Catalog_slot; "cli", Types_core.Cli_slot]);
      let result = review () in
      Alcotest.(check bool) "already acquired kinds survive later acquisition refusal" true
        (!seen = ["catalog", Types_core.Catalog_slot; "cli", Types_core.Cli_slot]);
      Alcotest.(check string) "failover reaches the acquired CLI candidate" "cli" result.evaluator_runtime)
;;

let test_explicit_override_never_consults_the_lane () =
  let calls = ref [] in
  with_lane_and_reviewer
    ~slots:(fun () -> Error "lane must not be consulted")
    ~reviewer:(recording_reviewer calls [ "explicit-runtime", Ok (Some (AR.Approve "")) ])
    (fun () ->
       let result =
         AR.review
           ~evaluator_runtime:"explicit-runtime"
           ~lookup
           ~lookup_root
           ~provider_rest:Masc.Verification_retry.provider_rest
           ~question:
             { AR.completion_contract = None
             ; required_evidence = []
             ; evidence_posture = AR.Note_only
             ; few_shot_block = ""; confirmation = None
             }
           ~base_path:(Filename.get_temp_dir_name ())
           request
       in
       Alcotest.(check (list string)) "single attempt" [ "explicit-runtime" ] !calls;
       Alcotest.(check string)
         "evaluator runtime"
         "explicit-runtime"
         result.evaluator_runtime)
;;

(* ------------------------------------------------------------ *)
(* Lane resolution through the published exact-output registry  *)
(* ------------------------------------------------------------ *)

let verifier_catalog =
  {|
[[providers]]
id = "verifier_provider"
kind = "openai_compat"
base_url = "http://127.0.0.1:1"
request_path = "/v1/chat/completions"
auth = "none"
capabilities_base = "openai_chat_extended"

[[models]]
model_id = "verifier-model"
provider_name = "verifier_provider"
max_context_tokens = 8192
max_output_tokens = 1024
supports_response_format_json = true
supports_structured_output = false
input_per_million = 1.0

[[targets]]
id = "http.verifier-a"
provider_ref = "verifier_provider"
model_id = "verifier-model"

[[targets]]
id = "http.verifier-b"
provider_ref = "verifier_provider"
model_id = "verifier-model"

[[targets]]
id = "http.target-only"
provider_ref = "verifier_provider"
model_id = "verifier-model"
|}
;;

let load_verifier_snapshot () =

  match
    Exact_output.load_resolver_snapshot
      ~target_binding_policy:Exact_output.Exclude_unbound_targets
      ~catalog:
        (Exact_output.Full_replacement
           { source = "test-verifier-lane"; contents = verifier_catalog })
      ()
  with
  | Ok snapshot -> snapshot
  | Error _ -> Alcotest.fail "verifier lane test catalog should load"
;;

(* Runs before any publication below: with no registry the judgement path
   defers loudly instead of inventing a runtime. *)
let test_unpublished_registry_is_an_explicit_error () =
  match Result.map (List.map fst) (Runtime.verifier_exact_lane_slots ()) with
  | Error detail ->
    Alcotest.(check bool)
      "error explains the registry is not published"
      true
      (String_util.contains_substring detail "not been published")
  | Ok slots ->
    Alcotest.failf "unexpected slots without a published registry: %s"
      (String.concat ", " slots)
;;

let with_configured_verifier_cli f =
  let saved = Runtime.For_testing.snapshot () in
  let path = Filename.temp_file "verifier-cli-runtime-" ".toml" in
  Fun.protect ~finally:(fun () -> Runtime.For_testing.restore saved; Sys.remove path) (fun () ->
    Out_channel.with_open_bin path (fun out -> output_string out {|[providers.official]
protocol = "claude-code"
command = "fixture-not-executed"
[providers.http]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1/v1"
[runtime]
default = "main"
[runtime.orders.main]
steps = [
  { service = "claude-code", model = "verifier" },
  { service = "http", model = "verifier-a" },
  { service = "http", model = "verifier-b" },
]
[runtime.services.claude-code.models.verifier]
max-context = 400000
[runtime.services.http.models.verifier-a]
max-context = 8192
tools-support = true
[runtime.services.http.models.verifier-a.capabilities]
supports-system-prompt = true
[runtime.services.http.models.verifier-b]
max-context = 8192
tools-support = true
[runtime.services.http.models.verifier-b.capabilities]
supports-system-prompt = true
|});
    (match Runtime.init_default ~config_path:path with
     | Ok () -> () | Error detail -> Alcotest.fail detail);
    f ())
;;

let test_lane_resolution_preserves_frozen_order_and_drops_rejected_slots () =
  with_configured_verifier_cli @@ fun () ->
  let snapshot = load_verifier_snapshot () in
  (match
     Runtime.publish_exact_output_registry ~cli_runtime_ids:[ "official.verifier" ]
       ~lanes:
         [ { Runtime_schema.owner = Runtime_schema.Builtin Standalone_lane.Verifier
           ; enabled = true
           ; steps = Own []
           ; slot_ids =
               [ "http.verifier-b"; "verifier-missing"; "http.verifier-a"; "official.verifier" ]
           ; max_output_tokens = Some 4_096; thinking = None
           }
         ; { Runtime_schema.owner = Runtime_schema.Builtin Standalone_lane.Librarian
           ; enabled = true
           ; steps = Own []
           ; slot_ids = [ "http.verifier-a" ]
           ; max_output_tokens = Some 4_096; thinking = None
           }
         ]
       snapshot
   with
   | Ok _ -> ()
   | Error detail -> Alcotest.failf "lane publication failed: %s" detail);
  match Result.map (List.map fst) (Runtime.verifier_exact_lane_slots ()) with
  | Error detail -> Alcotest.failf "verifier_exact lane should resolve: %s" detail
  | Ok slots ->
    Alcotest.(check (list string))
      "admitted slots keep declaration order; the catalog-missing slot is dropped"
      [ "http.verifier-b"; "http.verifier-a"; "official.verifier" ]
      slots
;;

(* verifier_exact, 2026-09-02: an operator put the keeper-turn runtime id
   ollama_cloud.ollama-cloud-deepseek-v4-flash-0731 in the lane, and the boot
   report said the catalog had moved on. The diagnosis has to say which of
   the two registries the id belongs to. *)
let test_rejected_slot_diagnosis_names_a_runtime_id () =
  let slot : Runtime_exact_output_registry.rejected_slot =
    { lane_id = "verifier_exact"
    ; position = 2
    ; slot_id = "ollama_cloud.ollama-cloud-deepseek-v4-flash-0731"
    }
  in
  let as_runtime id =
    if String.equal id slot.slot_id then Some ("ollama_cloud", "deepseek-v4-flash:0731") else None
  in
  let classify ~declared_target_rejected ~configured_runtime =
    Runtime_exact_output_registry.For_testing.classify_rejected_slot
      slot
      ~declared_target_rejected
      ~configured_runtime
  in
  (match classify ~declared_target_rejected:(fun _ -> false) ~configured_runtime:as_runtime with
   | Runtime_exact_output_registry.Configured_runtime_only { provider_id; api_name } ->
     Alcotest.(check string) "provider" "ollama_cloud" provider_id;
     Alcotest.(check string) "api-name" "deepseek-v4-flash:0731" api_name
   | Runtime_exact_output_registry.Declared_target_binding_rejected
   | Runtime_exact_output_registry.Unknown_to_both_registries ->
     Alcotest.fail "a slot that is a configured runtime id must be diagnosed as one");
  (* A declared target whose binding was rejected wins over the runtime
     lookup even when the same string is also a runtime id. *)
  (match classify ~declared_target_rejected:(fun _ -> true) ~configured_runtime:as_runtime with
   | Runtime_exact_output_registry.Declared_target_binding_rejected -> ()
   | Runtime_exact_output_registry.Configured_runtime_only _
   | Runtime_exact_output_registry.Unknown_to_both_registries ->
     Alcotest.fail "a declared target with a rejected binding must be named as such");
  (match classify ~declared_target_rejected:(fun _ -> false) ~configured_runtime:(fun _ -> None) with
   | Runtime_exact_output_registry.Unknown_to_both_registries -> ()
   | Runtime_exact_output_registry.Configured_runtime_only _
   | Runtime_exact_output_registry.Declared_target_binding_rejected ->
     Alcotest.fail "an id no registry knows is unknown to both");
  (* Through a published registry: the fixture snapshot rejects no binding,
     so the verdict comes from the runtime lookup alone. *)
  let snapshot = load_verifier_snapshot () in
  (match
     Runtime.publish_exact_output_registry ~cli_runtime_ids:[ "official.verifier" ]
       ~lanes:
         [ { Runtime_schema.owner = Runtime_schema.Builtin Standalone_lane.Verifier
           ; enabled = true
           ; steps = Own []
           ; slot_ids = [ "http.verifier-a"; "verifier-missing" ]
           ; max_output_tokens = Some 4_096; thinking = None
           }
         ]
       snapshot
   with
   | Ok _ -> ()
   | Error detail -> Alcotest.failf "lane publication failed: %s" detail);
  match Runtime_exact_output_registry.current () with
  | Error error ->
    Alcotest.failf
      "registry should be published: %s"
      (Runtime_exact_output_registry.publication_error_to_string error)
  | Ok registry ->
    (match Runtime_exact_output_registry.rejected_slots registry with
     | [ rejected ] ->
       Alcotest.(check string) "rejected slot" "verifier-missing" rejected.slot_id;
       (match
          Runtime_exact_output_registry.diagnose_rejected_slot
            (Runtime_exact_output_registry.resolver_snapshot registry)
            rejected
            ~configured_runtime:(fun _ -> None)
        with
        | Runtime_exact_output_registry.Unknown_to_both_registries -> ()
        | Runtime_exact_output_registry.Configured_runtime_only _
        | Runtime_exact_output_registry.Declared_target_binding_rejected ->
          Alcotest.fail "a slot no registry knows is unknown to both");
       (match
          Runtime_exact_output_registry.diagnose_rejected_slot
            (Runtime_exact_output_registry.resolver_snapshot registry)
            rejected
            ~configured_runtime:(fun _ -> Some ("ollama_cloud", "deepseek-v4-flash:0731"))
        with
        | Runtime_exact_output_registry.Configured_runtime_only _ -> ()
        | Runtime_exact_output_registry.Unknown_to_both_registries
        | Runtime_exact_output_registry.Declared_target_binding_rejected ->
          Alcotest.fail "a runtime id with no same-id target is Configured_runtime_only")
     | slots ->
       Alcotest.failf "expected one rejected slot, got %d" (List.length slots))
;;

(* ------------------------------------------------------------ *)
(* A cli slot that cannot judge (#37179)                        *)
(* ------------------------------------------------------------ *)

(* [verifier_exact] dispatches each slot as a judge, so a cli slot naming a
   client that cannot suppress native tools is unusable there. It used to load
   and then fail every review with Evaluator_unavailable, one per attempt,
   because the first rejected id failed the whole lane — and first-run setup
   in v0.35.15-20 wrote exactly such a slot. *)
let mixed_client_config =
  {|[providers.official]
protocol = "claude-code"
command = "fixture-not-executed"
max-concurrent = 2
[providers.native_only]
protocol = "codex-app-server"
command = "fixture-not-executed"
max-concurrent = 2
[providers.http]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1/v1"
[runtime]
default = "main"
[runtime.orders.main]
steps = [
  { service = "claude-code", model = "verifier" },
  { service = "codex", model = "verifier" },
  { service = "http", model = "verifier-a" },
]
[runtime.services.claude-code.models.verifier]
max-context = 400000
[runtime.services.codex.models.verifier]
max-context = 400000
[runtime.services.http.models.verifier-a]
max-context = 8192
tools-support = true
[runtime.services.http.models.verifier-a.capabilities]
supports-system-prompt = true
|}
;;

let judging_catalog_slot = "http.verifier-a"

(* Declared in the frozen catalog but named by no runtime binding. Judgement
   dispatches a catalog slot by runtime id, so this one can never judge. *)
let target_only_catalog_slot = "http.target-only"

let judging_client = "official.verifier"
let native_only_client = "native_only.verifier"

let with_mixed_verifier_clients ?(config = mixed_client_config) f =
  let saved = Runtime.For_testing.snapshot () in
  let path = Filename.temp_file "verifier-mixed-clients-" ".toml" in
  Fun.protect
    ~finally:(fun () ->
      Runtime.For_testing.restore saved;
      Sys.remove path)
    (fun () ->
       Out_channel.with_open_bin path (fun out -> output_string out config);
       (match Runtime.init_default ~config_path:path with
        | Ok () -> ()
        | Error detail -> Alcotest.fail detail);
       f path)
;;

(* [official_clients] are written after [slot_ids] in the lane's one list and
   are the CLI set boot would hand the registry. *)
let publish_verifier_lane ~slot_ids ~official_clients =
  match
    Runtime.publish_exact_output_registry ~cli_runtime_ids:official_clients
      ~lanes:
        [ { Runtime_schema.owner = Runtime_schema.Builtin Standalone_lane.Verifier
          ; enabled = true
          ; steps = Own []
          ; slot_ids = slot_ids @ official_clients
          ; max_output_tokens = Some 4_096; thinking = None
          }
        ]
      (load_verifier_snapshot ())
  with
  | Ok _ -> ()
  | Error detail -> Alcotest.failf "lane publication failed: %s" detail
;;

(* The Lanes projection an operator reads. Going through [snapshot_json] keeps
   the assertion on the surface that is actually served. *)
let verifier_lane_projection () =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Masc.Standalone_lane_projection.snapshot_json ()
  |> Yojson.Safe.Util.member "lanes"
  |> Yojson.Safe.Util.to_list
  |> List.find (fun lane ->
    String.equal
      (Yojson.Safe.Util.(lane |> member "lane_id" |> to_string))
      (Standalone_lane.to_id Standalone_lane.Verifier))
;;

let projected_strings lane key =
  Yojson.Safe.Util.(lane |> member key |> to_list |> List.map to_string)
;;

(* The CLI slots the projection says the registry admitted, from the one
   declared list. *)
let admitted_cli_slots lane =
  Yojson.Safe.Util.(
    lane
    |> member "declared_slots"
    |> to_list
    |> List.filter (fun slot ->
      String.equal (member "kind" slot |> to_string) "cli" && member "admitted" slot |> to_bool)
    |> List.map (fun slot -> member "id" slot |> to_string))
;;

let test_rejected_cli_slot_leaves_the_lane_usable () =
  with_mixed_verifier_clients
  @@ fun _path ->
  publish_verifier_lane
    ~slot_ids:[ judging_catalog_slot ]
    ~official_clients:[ native_only_client; judging_client ];
  Alcotest.(check bool) "retained CLI kind cannot admit an HTTP runtime" true
    (Result.is_error (Runtime.verifier_exact_slot_admission
      ~candidate_kind:Types_core.Cli_slot ~runtime_id:judging_catalog_slot));
  (match Result.map (List.map fst) (Runtime.verifier_exact_lane_slots ()) with
   | Error detail ->
     Alcotest.failf "one unusable cli slot must not fail the lane: %s" detail
   | Ok slots ->
     Alcotest.(check (list string))
       "the lane keeps its catalog slot and the cli slot that can judge"
       [ judging_catalog_slot; judging_client ]
       slots);
  let lane = verifier_lane_projection () in
  Alcotest.(check (list string))
    "the projection shows only the cli slot that can judge"
    [ judging_client ]
    (admitted_cli_slots lane);
  Alcotest.(check (list string))
    "the unusable cli slot is shown as dropped"
    [ native_only_client ]
    (projected_strings lane "dropped_slots");
  Alcotest.(check string)
    "a lane with a usable slot stays ready"
    "ready"
    Yojson.Safe.Util.(lane |> member "configuration_state" |> to_string)
;;

let test_readiness_names_the_cli_slot_that_cannot_judge () =
  with_mixed_verifier_clients
  @@ fun _path ->
  publish_verifier_lane
    ~slot_ids:[ judging_catalog_slot ]
    ~official_clients:[ native_only_client; judging_client ];
  Alcotest.(check bool) "retained CLI kind cannot admit an HTTP runtime" true
    (Result.is_error (Runtime.verifier_exact_slot_admission
      ~candidate_kind:Types_core.Cli_slot ~runtime_id:judging_catalog_slot));
  match Runtime.verifier_exact_lane_readiness () with
  | Error detail ->
    Alcotest.failf "readiness refused a lane that still has a judge: %s" detail
  | Ok [] -> Alcotest.fail "readiness hid the cli slot the lane cannot judge through"
  | Ok [ rejection ] ->
    Alcotest.(check string)
      "readiness names the slot"
      native_only_client
      rejection.Runtime.slot_id;
    Alcotest.(check int)
      "the position counts across the whole lane declaration"
      2
      rejection.Runtime.position;
    Alcotest.(check bool)
      "the reason names native-tool suppression"
      true
      (String_util.contains_substring
         rejection.Runtime.detail
         "native-tool suppression")
  | Ok rejections ->
    Alcotest.failf "expected one rejection, got %d" (List.length rejections)
;;

let test_lane_with_no_judge_refuses_before_dispatch () =
  with_mixed_verifier_clients
  @@ fun _path ->
  publish_verifier_lane ~slot_ids:[] ~official_clients:[ native_only_client ];
  (match Result.map (List.map fst) (Runtime.verifier_exact_lane_slots ()) with
   | Ok slots ->
     Alcotest.failf
       "a lane with no judge must not hand out slots: %s"
       (String.concat ", " slots)
   | Error detail ->
     Alcotest.(check bool)
       "the refusal names the slot that cannot judge"
       true
       (String_util.contains_substring detail native_only_client));
  (match Runtime.verifier_exact_lane_readiness () with
   | Ok _ -> Alcotest.fail "readiness accepted a lane with no judge"
   | Error _ -> ());
  let lane = verifier_lane_projection () in
  Alcotest.(check (list string))
    "no cli slot survives"
    []
    (admitted_cli_slots lane);
  Alcotest.(check (list string))
    "the declared slot is shown as dropped"
    [ native_only_client ]
    (projected_strings lane "dropped_slots");
  Alcotest.(check string)
    "the lane reads as degraded"
    "degraded"
    Yojson.Safe.Util.(lane |> member "configuration_state" |> to_string);
  Alcotest.(check bool)
    "the projection says why"
    true
    (match Yojson.Safe.Util.(lane |> member "admission_error") with
     | `String detail -> String_util.contains_substring detail native_only_client
     | `Null
     | `Bool _
     | `Int _
     | `Float _
     | `List _
     | `Assoc _
     | `Intlit _ -> false)
;;

(* First-run setup used to write the chosen client into every lane that takes
   a cli tail. For a Codex-only or Antigravity-only install that wrote a
   verifier_exact the operator could not repair from inside MASC. *)
let setup_config =
  mixed_client_config
  ^ Printf.sprintf
      "[runtime.exact_output_lanes.verifier_exact]\nslots = [%S, %S]\n"
      judging_client
      native_only_client
;;

let test_setup_never_writes_a_verifier_slot_that_cannot_judge () =
  with_mixed_verifier_clients ~config:setup_config
  @@ fun path ->
  (match
     Runtime.set_first_run_runtime ~runtime_config_path:path ~runtime_id:native_only_client ()
   with
   | Ok _ -> ()
   | Error detail -> Alcotest.failf "first-run setup failed: %s" detail);
  match Runtime_toml.parse_file path with
  | Error _ -> Alcotest.fail "the config setup wrote must still parse"
  | Ok (config : Runtime_schema.config) ->
    (match
       List.find_opt
         (fun (lane : Runtime_schema.exact_output_lane_decl) ->
            String.equal (Runtime_schema.exact_lane_key lane.owner) (Standalone_lane.to_id Standalone_lane.Verifier))
         config.exact_output_lane_decls
     with
     | None -> Alcotest.fail "setup dropped the verifier_exact lane declaration"
     | Some lane ->
       Alcotest.(check (list string))
         "the declared slots keep only what can judge"
         [ judging_client ]
         lane.slot_ids)
;;

(* [--setup-lanes] also runs against a copy of an operator's existing config
   (Runtime_setup_batch), not only a fresh install. The live shape declares a
   working Claude Code cli slot; selecting a Codex runtime must not delete it. *)
let setup_config_with_declared_cli_slots =
  mixed_client_config
  ^ Printf.sprintf
      "[runtime.exact_output_lanes.verifier_exact]\nslots = [%S, %S]\n"
      native_only_client
      judging_client
;;

let test_setup_keeps_a_declared_cli_slot_that_can_judge () =
  with_mixed_verifier_clients ~config:setup_config_with_declared_cli_slots
  @@ fun path ->
  (match
     Runtime.set_first_run_runtime ~runtime_config_path:path ~runtime_id:native_only_client ()
   with
   | Ok _ -> ()
   | Error detail -> Alcotest.failf "first-run setup failed: %s" detail);
  match Runtime_toml.parse_file path with
  | Error _ -> Alcotest.fail "the config setup wrote must still parse"
  | Ok (config : Runtime_schema.config) ->
    (match
       List.find_opt
         (fun (lane : Runtime_schema.exact_output_lane_decl) ->
            String.equal (Runtime_schema.exact_lane_key lane.owner) (Standalone_lane.to_id Standalone_lane.Verifier))
         config.exact_output_lane_decls
     with
     | None -> Alcotest.fail "setup erased a verifier lane that still had a judge"
     | Some lane ->
       Alcotest.(check (list string))
         "the declared cli slot that can judge survives; the other does not"
         [ judging_client ]
         lane.slot_ids)
;;

(* The registry numbers every slot by its place in the DECLARED list, so a
   catalog slot it rejected still occupies its position. A projection that
   counted only the admitted ones would print a position that names a
   different line of runtime.toml than the boot report does. *)
let test_positions_count_catalog_slots_the_registry_rejected () =
  with_mixed_verifier_clients
  @@ fun _path ->
  publish_verifier_lane
    ~slot_ids:[ judging_catalog_slot; "verifier-missing" ]
    ~official_clients:[ native_only_client; judging_client ];
  (match Runtime.verifier_exact_lane_readiness () with
   | Error detail -> Alcotest.failf "readiness refused a lane that still has a judge: %s" detail
   | Ok [ rejection ] ->
     Alcotest.(check string)
       "readiness names the slot"
       native_only_client
       rejection.Runtime.slot_id;
     Alcotest.(check int)
       "the rejected catalog slot still holds its position"
       3
       rejection.Runtime.position
   | Ok rejections ->
     Alcotest.failf "expected one rejection, got %d" (List.length rejections));
  let lane = verifier_lane_projection () in
  Alcotest.(check (list string))
    "both the catalog slot the registry dropped and the cli slot that cannot judge"
    [ "verifier-missing"; native_only_client ]
    (projected_strings lane "dropped_slots")
;;

(* 2026-09-02: an operator wrote an id the frozen catalog knew but the runtime
   table did not. Judgement dispatches a catalog slot by runtime id, so every
   review walked that slot, was refused at dispatch, and posted to the Board —
   113 times. Readiness and dispatch both knew; the lane walker did not, so it
   kept handing the id out (#37382). *)
let test_catalog_slot_without_a_runtime_is_dropped () =
  with_mixed_verifier_clients
  @@ fun _path ->
  publish_verifier_lane
    ~slot_ids:[ target_only_catalog_slot; judging_catalog_slot ]
    ~official_clients:[];
  (match Result.map (List.map fst) (Runtime.verifier_exact_lane_slots ()) with
   | Error detail -> Alcotest.failf "the lane still has a judge: %s" detail
   | Ok slots ->
     Alcotest.(check (list string))
       "the slot that names no runtime is not handed out"
       [ judging_catalog_slot ]
       slots);
  match Runtime.verifier_exact_lane_readiness () with
  | Error detail -> Alcotest.failf "readiness refused a lane that still has a judge: %s" detail
  | Ok [ rejection ] ->
    Alcotest.(check string)
      "readiness names the slot"
      target_only_catalog_slot
      rejection.Runtime.slot_id;
    Alcotest.(check int) "it holds its declared position" 1 rejection.Runtime.position
  | Ok rejections ->
    Alcotest.failf "expected one rejection, got %d" (List.length rejections)
;;

(* The split this issue is about: the lane walker and readiness used to apply
   different predicates to a catalog slot, so the authority started on a lane
   that refused every review. Both must now refuse the same lane. *)
let test_lane_walker_and_readiness_refuse_the_same_lane () =
  with_mixed_verifier_clients
  @@ fun _path ->
  publish_verifier_lane ~slot_ids:[ target_only_catalog_slot ] ~official_clients:[];
  (match Result.map (List.map fst) (Runtime.verifier_exact_lane_slots ()) with
   | Ok slots ->
     Alcotest.failf
       "the lane walker handed out a slot that cannot judge: %s"
       (String.concat ", " slots)
   | Error detail ->
     Alcotest.(check bool)
       "the refusal names the slot"
       true
       (String_util.contains_substring detail target_only_catalog_slot));
  match Runtime.verifier_exact_lane_readiness () with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "readiness accepted a lane the walker refused"
;;

let () =
  configure_prompt_registry ();
  Alcotest.run
    "verifier_exact_lane"
    [ ( "frozen-order failover"
      , [ Alcotest.test_case
            "failover follows declared slot order"
            `Quick
            test_failover_follows_declared_slot_order
        ; Alcotest.test_case
            "first slot success never fails over"
            `Quick
            test_first_slot_success_never_fails_over
        ; Alcotest.test_case
            "invalid verdict fails over"
            `Quick
            test_invalid_verdict_fails_over
        ; Alcotest.test_case
            "exhaustion preserves any retryable attempt"
            `Quick
            test_exhaustion_preserves_any_retryable_attempt
        ; Alcotest.test_case
            "nested retry does not invent a serving outer slot"
            `Quick
            test_nested_retry_does_not_invent_a_serving_outer_slot
        ; Alcotest.test_case
            "exhaustion reports all non-retryable attempts"
            `Quick
            test_exhaustion_reports_all_nonretryable_attempts
        ; Alcotest.test_case
            "a provider rest retries the review when the rest ends"
            `Quick
            test_a_provider_rest_retries_the_review_when_the_rest_ends
        ; Alcotest.test_case
            "a rest expiring inside one slot still retries"
            `Quick
            test_a_rest_expiring_inside_one_slot_still_retries
        ; Alcotest.test_case
            "failures time does not change still stop the review"
            `Quick
            test_failures_time_does_not_change_still_stop_the_review
        ; Alcotest.test_case
            "a slot that answers without a report reviews again on the pulse"
            `Quick
            test_a_slot_that_answers_without_a_report_reviews_again_on_the_pulse
        ; Alcotest.test_case
            "a lone slot that answers without a report arms a retry"
            `Quick
            test_a_lone_slot_that_answers_without_a_report_arms_a_retry
        ; Alcotest.test_case
            "recorded images ride to the reviewer as blocks"
            `Quick
            test_recorded_images_ride_to_the_reviewer_as_blocks
        ; Alcotest.test_case
            "nested runtime retryable attempt survives terminal error"
            `Quick
            test_nested_runtime_retryable_attempt_survives_terminal_error
        ; Alcotest.test_case
            "unconfigured lane is unavailable, not rerouted"
            `Quick
            test_unconfigured_lane_is_unavailable_not_rerouted
        ; Alcotest.test_case "acquired kinds survive failover" `Quick test_acquired_candidate_kinds_survive_failover
        ; Alcotest.test_case
            "explicit override never consults the lane"
            `Quick
            test_explicit_override_never_consults_the_lane
        ] )
    ; ( "lane resolution"
      , [ Alcotest.test_case
            "unpublished registry is an explicit error"
            `Quick
            test_unpublished_registry_is_an_explicit_error
        ; Alcotest.test_case
            "resolution preserves frozen order and drops rejected slots"
            `Quick
            test_lane_resolution_preserves_frozen_order_and_drops_rejected_slots
        ; Alcotest.test_case
            "rejected slot diagnosis names a runtime id"
            `Quick
            test_rejected_slot_diagnosis_names_a_runtime_id
        ] )
    ; ( "cli slots that cannot judge"
      , [ Alcotest.test_case
            "one unusable cli slot leaves the rest of the lane usable"
            `Quick
            test_rejected_cli_slot_leaves_the_lane_usable
        ; Alcotest.test_case
            "readiness names the cli slot that cannot judge"
            `Quick
            test_readiness_names_the_cli_slot_that_cannot_judge
        ; Alcotest.test_case
            "a lane with no judge refuses before dispatch"
            `Quick
            test_lane_with_no_judge_refuses_before_dispatch
        ; Alcotest.test_case
            "a catalog slot that names no runtime is dropped"
            `Quick
            test_catalog_slot_without_a_runtime_is_dropped
        ; Alcotest.test_case
            "the lane walker and readiness refuse the same lane"
            `Quick
            test_lane_walker_and_readiness_refuse_the_same_lane
        ; Alcotest.test_case
            "positions count catalog slots the registry rejected"
            `Quick
            test_positions_count_catalog_slots_the_registry_rejected
        ; Alcotest.test_case
            "first-run setup never writes a verifier slot that cannot judge"
            `Quick
            test_setup_never_writes_a_verifier_slot_that_cannot_judge
        ; Alcotest.test_case
            "setup keeps a declared cli slot that can judge"
            `Quick
            test_setup_keeps_a_declared_cli_slot_that_can_judge
        ] )
    ]
;;

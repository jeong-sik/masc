open Test_keeper_turn_driver_failover_fixture

module Keeper_walk_owner = Masc.Keeper_walk_owner
module Keeper_walk_order = Masc.Keeper_walk_order
module Keeper_walk_rest = Masc.Keeper_walk_rest
module Keeper_lane_walk = Masc.Keeper_lane_walk
module Keeper_turn_driver = Masc.Keeper_turn_driver

module Progress = Masc.Keeper_checkpoint_progress

module Keeper_turn_driver_try_provider = Masc.Keeper_turn_driver_try_provider

let runtime_toml_official_provider_named_like_registry =
  {|
[runtime]
default = "main"

[providers.openai]
protocol = "codex-app-server"
command = "/definitely/missing/masc-codex-app-server"

[runtime.orders.main]
steps = [{ service = "codex", model = "official_model" }]

[runtime.services.codex.models.official_model]
max-context = 400000
|}

(* A tool that failed by itself says nothing against the runtime that called
   it, so the next cycle stays with that runtime. *)
let test_a_tools_own_failure_hands_nothing_to_the_next_cycle () =
  let deferred = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates
      ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~retry_deferral:(collecting_deferral Keeper_lane_walk.Restart_cycle deferred)
      ~runtime_id:"primary.test_model"
      ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id:_ _ ->
        ( Error
            (Keeper_internal_error.core_error_of_masc_internal_error
               (Keeper_internal_error.Terminal_effect_failed
                  { failure_class = Tool_result.Runtime_failure
                  ; effect_disposition = Tool_result.Effect_outcome_unknown
                  ; detail =
                      Keeper_terminal_effect_detail.Agent_core_terminal_effect
                        { detail = "the tool failed" }
                  }))
        , None
        , Masc.Keeper_provider_attempt_effect.Effect_attempted
        , Masc.Keeper_attempt_dispatch.Dispatched ))
      [ "primary.test_model"; "fallback.test_model" ]
  in
  Alcotest.(check bool) "the turn fails" true (Result.is_error result);
  Alcotest.(check int) "no suffix is handed on" 0 (List.length !deferred)

(* A fence keeps an operation from every other candidate, now and later. A chat
   operation with saved tool results still resumes on the candidate it failed
   on when the failure passes with time, as it does without a fence. An
   attempted effect stays terminal: the handler's result may not be saved. *)
let check_fence_resumes_on_the_failed_path label effect_disposition ~resumed =
  let deferred = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates
      ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~allow_retry:(fun ~runtime_id:_ ~attempt:_ _ -> true)
      ~tool_results_saved:(fun () -> true)
      ~retry_deferral:(collecting_deferral resume_chat_operation deferred)
      ~runtime_id:"primary.test_model"
      ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id:_ _ ->
        ( Error (retryable_network_error "stream stalled after text was shown")
        , None
        , effect_disposition
        , Masc.Keeper_attempt_dispatch.Dispatched ))
      [ "primary.test_model"; "fallback.test_model" ]
  in
  (match result with
   | Error error ->
     (match Keeper_internal_error.classify_masc_internal_error error with
      | Some (Keeper_internal_error.Provider_attempt_effect_fenced _) -> ()
      | Some _ | None ->
        Alcotest.failf "%s lost the typed effect fence" label)
   | Ok _ -> Alcotest.failf "%s unexpectedly succeeded" label);
  match resumed, !deferred with
  | true, [ hint ] ->
    Alcotest.(check string)
      (label ^ " resumes on the candidate it failed on")
      "primary.test_model"
      hint.Keeper_walk_order.next_runtime_id
  | false, [] -> ()
  | true, hints ->
    Alcotest.failf "%s deferred %d times, expected once" label (List.length hints)
  | false, hints ->
    Alcotest.failf "%s deferred %d times, expected none" label (List.length hints)

let test_fence_on_unobserved_effect_resumes_the_chat_operation () =
  check_fence_resumes_on_the_failed_path
    "observation unavailable"
    Masc.Keeper_provider_attempt_effect.Observation_unavailable
    ~resumed:true

let test_fence_on_attempted_effect_does_not_resume () =
  check_fence_resumes_on_the_failed_path
    "effect attempted"
    Masc.Keeper_provider_attempt_effect.Effect_attempted
    ~resumed:false

(* A stalled chat turn takes one of two ways on, by whether tool results were
   saved: it resumes from its checkpoint, or, with nothing to resume from, it
   runs again from its admitted input. A failure the clock does not heal, and
   an attempted effect, take neither. *)
type stalled_turn_start =
  | Ran_admitted_input
  | Resumed_runtime_retry
  | Resumed_other_continuation

let check_stalled_turn_takes_one_way ~start ~label ~tool_results_saved ~error
    ~effect_disposition ~expected_resumes ~expected_restarts =
  let deferred = ref [] in
  let restarts = ref 0 in
  let start =
    match start with
    | Ran_admitted_input ->
      Keeper_lane_walk.From_admitted_input { on_input_restart = (fun () -> incr restarts; true) }
    | Resumed_runtime_retry -> Keeper_lane_walk.From_runtime_retry
    | Resumed_other_continuation -> Keeper_lane_walk.From_other_continuation
  in
  let continuation =
    Keeper_lane_walk.Resume_operation_checkpoint
      { operation_id =
          (match Keeper_operation_id.of_string "kmsg-walk-under-test" with
           | Ok operation_id -> operation_id
           | Error detail -> failwith detail)
      ; start
      }
  in
  let _ =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates
      ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~allow_retry:(fun ~runtime_id:_ ~attempt:_ _ -> true)
      ~tool_results_saved:(fun () -> tool_results_saved)
      ~retry_deferral:(collecting_deferral continuation deferred)
      ~runtime_id:"primary.test_model"
      ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id:_ _ ->
        ( Error error
        , None
        , effect_disposition
        , Masc.Keeper_attempt_dispatch.Dispatched ))
      [ "primary.test_model" ]
  in
  Alcotest.(check int) (label ^ ": resumes") expected_resumes (List.length !deferred);
  Alcotest.(check int) (label ^ ": restarts from the input") expected_restarts !restarts

let test_a_stall_with_nothing_saved_restarts_from_the_input () =
  check_stalled_turn_takes_one_way
    ~start:Ran_admitted_input
    ~label:"stall, nothing saved"
    ~tool_results_saved:false
    ~error:(retryable_network_error "stream went silent")
    ~effect_disposition:Masc.Keeper_provider_attempt_effect.No_effect_observed
    ~expected_resumes:0
    ~expected_restarts:1

let test_a_fenced_stall_with_nothing_saved_restarts_from_the_input () =
  check_stalled_turn_takes_one_way
    ~start:Ran_admitted_input
    ~label:"fenced stall, nothing saved"
    ~tool_results_saved:false
    ~error:(retryable_network_error "stream stalled after text was shown")
    ~effect_disposition:Masc.Keeper_provider_attempt_effect.Observation_unavailable
    ~expected_resumes:0
    ~expected_restarts:1

let test_a_stall_with_tool_results_saved_resumes_and_does_not_restart () =
  check_stalled_turn_takes_one_way
    ~start:Ran_admitted_input
    ~label:"stall, tool results saved"
    ~tool_results_saved:true
    ~error:(retryable_network_error "stream went silent")
    ~effect_disposition:Masc.Keeper_provider_attempt_effect.No_effect_observed
    ~expected_resumes:1
    ~expected_restarts:0

(* A turn that resumed a runtime retry and saved nothing goes back to the
   checkpoint it resumed when its request was not sent: the provider received
   nothing, so the operation is where the turn found it. *)
let test_a_resumed_retry_whose_request_was_not_sent_waits_on_its_checkpoint () =
  check_stalled_turn_takes_one_way
    ~start:Resumed_runtime_retry
    ~label:"resumed retry, connection did not open"
    ~tool_results_saved:false
    ~error:
      (Agent_core.Error.Api
         (Agent_core.Retry.Connect_failed
            { message = "failed to resolve hostname"
            ; kind = Llm_provider.Http_error.Dns_failure
            }))
    ~effect_disposition:Masc.Keeper_provider_attempt_effect.No_effect_observed
    ~expected_resumes:1
    ~expected_restarts:0

(* A request that went out and then stalled may have reached the provider, so
   a resumed retry that saved nothing does not wait on its checkpoint again. *)
let test_a_resumed_retry_whose_sent_request_stalled_does_not_wait_again () =
  check_stalled_turn_takes_one_way
    ~start:Resumed_runtime_retry
    ~label:"resumed retry, sent request stalled"
    ~tool_results_saved:false
    ~error:(retryable_network_error "stream went silent")
    ~effect_disposition:Masc.Keeper_provider_attempt_effect.No_effect_observed
    ~expected_resumes:0
    ~expected_restarts:0

(* A native, Gate or official checkpoint continuation has no way back, so a
   request that was not sent still ends its turn. *)
let test_another_continuation_whose_request_was_not_sent_does_not_wait () =
  check_stalled_turn_takes_one_way
    ~start:Resumed_other_continuation
    ~label:"other continuation, connection did not open"
    ~tool_results_saved:false
    ~error:
      (Agent_core.Error.Api
         (Agent_core.Retry.Connect_failed
            { message = "failed to resolve hostname"
            ; kind = Llm_provider.Http_error.Dns_failure
            }))
    ~effect_disposition:Masc.Keeper_provider_attempt_effect.No_effect_observed
    ~expected_resumes:0
    ~expected_restarts:0

let test_an_attempted_effect_neither_resumes_nor_restarts () =
  check_stalled_turn_takes_one_way
    ~start:Ran_admitted_input
    ~label:"attempted effect"
    ~tool_results_saved:false
    ~error:(retryable_network_error "stream stalled inside a tool call")
    ~effect_disposition:Masc.Keeper_provider_attempt_effect.Effect_attempted
    ~expected_resumes:0
    ~expected_restarts:0

let test_a_failure_the_clock_does_not_heal_does_not_restart () =
  check_stalled_turn_takes_one_way
    ~start:Ran_admitted_input
    ~label:"server error"
    ~tool_results_saved:false
    ~error:
      (Agent_core.Error.Api
         (Agent_core.Retry.ServerError { status = 503; message = "unavailable" }))
    ~effect_disposition:Masc.Keeper_provider_attempt_effect.No_effect_observed
    ~expected_resumes:0
    ~expected_restarts:0

(* RFC-provider-path-rest 6.1, K1: a reset the provider stated after the
   suffix was frozen is read when the walk calls. Both candidates of the
   resting account stay uncalled and the first call goes to the candidate
   that can be called, as it would after the head's refusal. *)
let test_deferred_dispatch_leaves_a_stated_reset_uncalled () =
  Alcotest.(check (list string))
    "the first call goes past the candidates inside the stated reset"
    [ "http://127.0.0.1:3" ]
    (dispatches_of_a_frozen_suffix ~note_after_freeze:(fun ~scope ->
       Runtime_quota_window.note_exhausted
         ~source:Runtime_quota_window.Provider_quota_refused ~scope
         ~resets_at:(Unix.gettimeofday () +. 300.0)))

(* Three accounts, each its own quota scope, declared [A; C; B]. *)
let runtime_toml_three_account_lane =
  {|
[runtime]
default = "main"

[providers.acct_a]
display-name = "Account A"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"

[providers.acct_b]
display-name = "Account B"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:2"

[providers.acct_c]
display-name = "Account C"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:3"

[runtime.orders.main]
steps = [{ service = "acct_a", model = "test_model" }]

[runtime.orders.three_accounts]
steps = [
  { service = "acct_a", model = "test_model" },
  { service = "acct_c", model = "test_model" },
  { service = "acct_b", model = "test_model" },
]

[runtime.services.acct_a.models.test_model]
max-context = 200000
tools-support = true
streaming = true

[runtime.services.acct_b.models.test_model]
max-context = 200000
tools-support = true
streaming = true

[runtime.services.acct_c.models.test_model]
max-context = 200000
tools-support = true
streaming = true
|}

(* A failed after its walk could no longer retry, and the walk left B alone:
   the 2026-11-03 code-reviewer-mother hint, which a restart restored while
   the quota window that demoted B lived only in memory. *)
let three_account_hint () =
  Keeper_turn_driver.For_testing.make_deferred_runtime_lane
    ~assignment_id:"three_accounts"
    ~failed_runtime_id:"acct_a.test_model"
    ~next_runtime_id:"acct_b.test_model"
    ~later_runtime_ids:[]
    ~failure:(retryable_network_error "A failed after a checkpoint")
;;

let three_account_of_url = function
  | "http://127.0.0.1:1" -> "A"
  | "http://127.0.0.1:2" -> "B"
  | "http://127.0.0.1:3" -> "C"
  | other -> other
;;

(* Runs the turn [run_named] dispatches for a resumed lane. [answer] gives each
   account's transform result; the returned list is the accounts in the order
   the walk reached them. *)
let walk_three_accounts ~trace_id ~answer lane =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  let reached = ref [] in
  let result =
    Keeper_turn_driver.run_named ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id }) ~raw_trace:None ~walk_owner:Masc.Keeper_walk_owner.One_shot_walk
      ~system_prompt:"You are the runtime failover test Keeper."
      ~runtime_id:"three_accounts"
      ~keeper_name:trace_id
      ~base_path:(Filename.get_temp_dir_name ()) ~media_store:(Tool_blob_media_store.of_base_path ~base_path:(Filename.get_temp_dir_name ()))
      ~agent_core_tools:[]
      ~goal:"walk the resumed lane"
      ~deferred_runtime_lane:lane
      ~provider_config_transform:(fun provider_config ->
        let account = three_account_of_url provider_config.base_url in
        reached := account :: !reached;
        Error (answer account))
      ~sw
      ~net:env#net
      ()
  in
  (match result with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "every account answers with an error in this walk");
  List.rev !reached
;;

let stop_the_walk =
  Agent_core.Error.Config
    (Agent_core.Error.InvalidConfig
       { field = "provider-config-transform"; detail = "stop the walk here" })
;;

(* The restored hint named B alone, so the resumed walk was [B]: B's 429 came
   at index 0, which was also the last index, and the turn ended with C
   serving and untried. The resumed walk is the hint, then the rest of the
   lane, the runtime that failed last; a quota error on B rotates on. *)
let test_a_resumed_walk_goes_on_past_the_hint_and_reaches_the_failed_runtime_last () =
  with_runtime_config runtime_toml_three_account_lane (fun () ->
    Runtime_quota_window.reset_for_testing ();
    Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
      let lane = Keeper_walk_order.resumed_runtime_lane ~spill:Runtime.Own_assignment_only ~now:(Unix.gettimeofday ()) (three_account_hint ()) in
      Alcotest.(check (list string)) "the hint, the rest of the lane, then the failed runtime"
        [ "acct_b.test_model"; "acct_c.test_model"; "acct_a.test_model" ]
        (Keeper_walk_order.resumed_walk_ids lane);
      let reached =
        walk_three_accounts ~trace_id:"resumed-walk-past-the-hint" lane
          ~answer:(function
            | "B" ->
              Agent_core.Error.Provider
                (Llm_provider.Error.HardQuota
                   { provider = "acct_b"
                   ; refusal = Llm_provider.Retry.Limit_spent
                   ; retry_after = Some 88441.0
                   ; detail = "weekly limit reached"
                   })
            | "C" -> retryable_network_error "C dropped the connection"
            | _ -> stop_the_walk)
      in
      Alcotest.(check (list string)) "B's quota error does not end the turn: C next, A last"
        [ "B"; "C"; "A" ] reached))
;;

(* At 10:25:59Z the failed cycle waited 88441 s for B, the hint's only path,
   while C kept serving. The wait reads the same resumed walk the dispatch
   does, so a resting hint path does not hold a lane candidate that serves. *)
let test_a_resting_hint_path_does_not_hold_a_serving_lane_candidate () =
  with_runtime_config runtime_toml_three_account_lane (fun () ->
    Runtime_quota_window.reset_for_testing ();
    Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
      let now = Unix.gettimeofday () in
      Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
        ~scope:(Option.get (Runtime.quota_scope_of_runtime_id "acct_b.test_model"))
        ~resets_at:(now +. 88441.0);
      let hint = three_account_hint () in
      let hard_quota =
        Keeper_runtime_failure_route.Retry_after_observed
          { retry_class = (Keeper_runtime_failure_route.Hard_quota Keeper_runtime_failure_route.Provider_quota_refused); retry_after = Some 88441.0 }
      in
      Alcotest.(check string) "the failed cycle does not wait for the resting hint path"
        "dispatch acct_c.test_model"
        (describe_dispatch ~now
           (Keeper_walk_rest.next_dispatch_after_failure ~spill:Runtime.Own_assignment_only ~now ~route:hard_quota
              ~assignment_id:"three_accounts" (Some hint)));
      let lane = Keeper_walk_order.resumed_runtime_lane ~spill:Runtime.Own_assignment_only ~now hint in
      Alcotest.(check (list string)) "the resting hint path moves behind the serving ones"
        [ "acct_c.test_model"; "acct_a.test_model"; "acct_b.test_model" ]
        (Keeper_walk_order.resumed_walk_ids lane);
      Alcotest.(check (list string)) "the next turn dispatches C first"
        [ "C" ]
        (walk_three_accounts ~trace_id:"resting-hint-path" lane ~answer:(fun _ -> stop_the_walk))))
;;

(* A resumed walk covers the whole lane. If each walk that stopped after a
   checkpoint deferred everything after it, a lane whose every candidate
   fails that way (DNS down) would defer forever and the heartbeat would run
   cycle after cycle without sleeping. Each walk defers only the candidates
   its hint left untried that it did not reach, so the chain ends after at
   most one cycle per candidate the first hint named, plus one. *)
let test_a_chain_of_resumed_walks_ends_when_its_untried_candidates_run_out () =
  with_runtime_config runtime_toml_three_account_lane (fun () ->
    Runtime_quota_window.reset_for_testing ();
    Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
      (* One immediate cycle: the walk that resumes [hint]. Every candidate
         fails after its checkpoint, so the walk stops on the first candidate
         it dispatches. *)
      let cycle hint =
        let lane = Keeper_walk_order.resumed_runtime_lane ~spill:Runtime.Own_assignment_only ~now:(Unix.gettimeofday ()) hint in
        let attempted = ref [] and deferred = ref [] in
        let (_ : (unit, Agent_core.Error.t) result) =
          Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:Keeper_walk_owner.One_shot_walk
            ~allow_retry:(fun ~runtime_id:_ ~attempt:_ _ -> false)
            ~retry_deferral:(collecting_deferral Keeper_lane_walk.Restart_cycle deferred)
            ~member_of:(Keeper_turn_driver.For_testing.resumed_member hint)
            ~runtime_id:"three_accounts"
            ~runtime_id_of:Fun.id
            ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
            ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
              attempted := !attempted @ [ runtime_id ];
              attempt_without_effect (Error (retryable_network_error "DNS lookup failed")) None)
            (Keeper_walk_order.resumed_walk_ids lane)
        in
        !attempted, !deferred
      in
      let first =
        Keeper_turn_driver.For_testing.make_deferred_runtime_lane
          ~assignment_id:"three_accounts"
          ~failed_runtime_id:"acct_a.test_model"
          ~next_runtime_id:"acct_b.test_model"
          ~later_runtime_ids:[ "acct_c.test_model" ]
          ~failure:(retryable_network_error "A failed after a checkpoint")
      in
      let bound = List.length (Keeper_walk_order.deferred_runtime_ids first) + 1 in
      let rec chain trace hint =
        if List.length trace >= bound
        then Alcotest.failf "the chain still deferred after %d cycles" (List.length trace)
        else
          match cycle hint with
          | attempted, [] -> List.rev ((attempted, []) :: trace)
          | attempted, [ next ] ->
            chain ((attempted, Keeper_walk_order.deferred_runtime_ids next) :: trace) next
          | _, hints -> Alcotest.failf "one walk deferred %d suffixes" (List.length hints)
      in
      Alcotest.(check (list (pair (list string) (list string))))
        "each cycle defers fewer untried candidates, and the last one defers none"
        [ [ "acct_b.test_model" ], [ "acct_c.test_model" ]; [ "acct_c.test_model" ], [] ]
        (chain [] first)))
;;

(* The hint left b and d untried; c is a lane candidate an earlier turn tried,
   and a failed. d rests, so demotion put it behind c and a. b fails before a
   checkpoint and the walk rotates; c fails after one and the walk stops. It
   defers d alone, not the a and d that follow c. A walk that stops on c
   without reaching b or d defers nothing. *)
let test_a_resumed_walk_that_stops_on_a_tried_candidate_defers_only_its_untried_rest () =
  let hint =
    Keeper_turn_driver.For_testing.make_deferred_runtime_lane
      ~assignment_id:"lane.resumed"
      ~failed_runtime_id:"runtime.a"
      ~next_runtime_id:"runtime.b"
      ~later_runtime_ids:[ "runtime.d" ]
      ~failure:(retryable_network_error "a failed after a checkpoint")
  in
  let walk ~retries candidates =
    let attempted = ref [] and deferred = ref [] in
    let (_ : (unit, Agent_core.Error.t) result) =
      Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:Keeper_walk_owner.One_shot_walk
        ~allow_retry:(fun ~runtime_id ~attempt:_ _ -> List.mem runtime_id retries)
        ~retry_deferral:(collecting_deferral Keeper_lane_walk.Restart_cycle deferred)
        ~member_of:(Keeper_turn_driver.For_testing.resumed_member hint)
        ~runtime_id:"lane.resumed"
        ~runtime_id_of:Fun.id
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
          attempted := !attempted @ [ runtime_id ];
          attempt_without_effect (Error (retryable_network_error "DNS lookup failed")) None)
        candidates
    in
    !attempted, List.map (fun (h : Keeper_walk_order.deferred_runtime_lane) ->
      h.Keeper_walk_order.failed_runtime_id, Keeper_walk_order.deferred_runtime_ids h) !deferred
  in
  Alcotest.(check (pair (list string) (list (pair string (list string)))))
    "the walk stopped on c defers only the untried d"
    ([ "runtime.b"; "runtime.c" ], [ "runtime.c", [ "runtime.d" ] ])
    (walk ~retries:[ "runtime.b" ] [ "runtime.b"; "runtime.c"; "runtime.a"; "runtime.d" ]);
  Alcotest.(check (pair (list string) (list (pair string (list string)))))
    "a walk that reached no untried candidate defers nothing"
    ([ "runtime.c" ], [])
    (walk ~retries:[] [ "runtime.c"; "runtime.a"; "runtime.b"; "runtime.d" ])
;;

let test_official_client_does_not_inherit_registry_api_key_scope () =
  with_runtime_config runtime_toml_official_provider_named_like_registry (fun () ->
    Runtime_quota_window.reset_for_testing ();
    Fun.protect
      ~finally:Runtime_quota_window.reset_for_testing
      (fun () ->
         let official_scope =
           Option.get (Runtime.quota_scope_of_runtime_id "openai.official_model")
         in
         let registry_api_key_scope =
           Runtime_quota_window.scope_of_credential
             ~provider_id:"openai"
             (Some (Runtime_schema.Env "OPENAI_API_KEY"))
         in
         Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
           ~scope:official_scope
           ~resets_at:500.0;
         Alcotest.(check (option (float 0.0)))
           "subscription quota does not demote an API-key account"
           None
           (Runtime_quota_window.active_until
              ~scope:registry_api_key_scope
              ~now:100.0)))

(* A success leaves no trace on the walk: the next assignment_walk_order is
   the declared order whichever candidate served the previous turn. *)
let test_a_success_leaves_the_next_walk_declared () =
  with_runtime_config runtime_toml_with_lane (fun () ->
    let events = ref [] in
    let result =
      Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
        ~runtime_id:"resilient"
        ~runtime_id_of:(fun runtime_id -> runtime_id)
        ~emit_runtime_manifest:(emit_manifest_collector events)
        ~run_attempt:(fun ~idx:_ ~runtime_id _candidate ->
          attempt_without_effect (Ok runtime_id) None)
        [ "fallback.test_model" ]
    in
    (match result with
     | Ok runtime_id ->
       Alcotest.(check string) "the fallback served the turn"
         "fallback.test_model" runtime_id
     | Error e ->
       Alcotest.failf "expected candidate success, got %s"
         (Agent_core.Error.to_string e));
    match Keeper_walk_order.assignment_walk_order ~spill:Runtime.Own_assignment_only ~walk:(Keeper_walk_owner.Fresh_walk_by test_recorder) ~now:(Unix.gettimeofday ()) "resilient" with
    | Error _ -> Alcotest.fail "the lane resolves"
    | Ok walk ->
      Alcotest.(check (list string)) "the next walk starts from the declared head"
        [ "primary.test_model"; "fallback.test_model" ] walk.Keeper_walk_order.order)

let keeper_b = Runtime_candidate_backpressure.keeper_recorder ~keeper_name:"keeper-b"

let lane_head = "primary.test_model"

let lane_fallback = "fallback.test_model"

let fresh_order_for recorder =
  match
    Keeper_walk_order.assignment_walk_order ~spill:Runtime.Own_assignment_only ~now:(Unix.gettimeofday ())
      ~walk:(Keeper_walk_owner.Fresh_walk_by recorder) "resilient"
  with
  | Ok walk -> walk.Keeper_walk_order.order
  | Error _ -> Alcotest.fail "the lane resolves"
;;

let head_timeout () =
  Error
    (Agent_core.Error.Api
       (Agent_core.Retry.Timeout { message = "no first token"; phase = None }))
;;

(* One turn of [recorder] over [order]; answers the ids it dispatched, in order. *)
let walk_resilient ~turn ~head_answers order =
  let attempts = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn turn)
      ~runtime_id:"resilient" ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
        attempts := !attempts @ [ runtime_id ];
        attempt_without_effect
          (if String.equal runtime_id lane_head && not head_answers
           then head_timeout ()
           else Ok runtime_id)
          None)
      order
  in
  (match result with
   | Ok _ -> ()
   | Error e -> Alcotest.failf "the lane failed: %s" (Agent_core.Error.to_string e));
  !attempts
;;

let head_recorder () =
  match observed_candidate lane_head with
  | Some
      { Runtime_candidate_backpressure.failed_attempt =
          Some (Runtime_candidate_backpressure.Failed_attempt { recorded_by; _ })
      ; rate_limit = _
      } -> Some recorded_by
  | Some { Runtime_candidate_backpressure.failed_attempt = None; rate_limit = _ } | None -> None
;;

let head_recorded_by recorder =
  match head_recorder () with
  | Some recorded_by -> Runtime_candidate_backpressure.same_recorder recorded_by recorder
  | None -> false
;;

let test_the_recorder_walks_the_head_again_on_its_next_cycle () =
  with_runtime_config runtime_toml_with_lane (fun () ->
    let (_ : string list) =
      walk_resilient ~turn:turn_a ~head_answers:false [ lane_head; lane_fallback ]
    in
    Alcotest.(check bool) "keeper-a recorded the head's failure" true
      (head_recorded_by keeper_a);
    Alcotest.(check (list string)) "keeper-a's next cycle starts from the declared head"
      [ lane_head; lane_fallback ] (fresh_order_for keeper_a);
    let retry =
      Keeper_turn_driver.For_testing.make_deferred_runtime_lane
        ~assignment_id:"resilient" ~failed_runtime_id:"previous.test_model"
        ~next_runtime_id:lane_head ~later_runtime_ids:[ lane_fallback ]
        ~failure:(head_timeout () |> Result.get_error)
      |> Keeper_walk_order.resumed_runtime_lane ~spill:Runtime.Own_assignment_only ~now:(Unix.gettimeofday ())
      |> Keeper_walk_order.resumed_walk_ids
    in
    Alcotest.(check (list string)) "the retry of a failed turn still keeps the head behind"
      [ lane_fallback; lane_head ] retry)
;;

let test_another_keeper_still_walks_behind_the_failed_head () =
  with_runtime_config runtime_toml_with_lane (fun () ->
    let (_ : string list) =
      walk_resilient ~turn:turn_a ~head_answers:false [ lane_head; lane_fallback ]
    in
    let order_b = fresh_order_for keeper_b in
    Alcotest.(check (list string)) "keeper-b walks the fallback first"
      [ lane_fallback; lane_head ] order_b;
    Alcotest.(check (list string)) "and the fallback serves keeper-b alone"
      [ lane_fallback ] (walk_resilient ~turn:turn_b ~head_answers:false order_b);
    Alcotest.(check bool) "keeper-b's success leaves keeper-a's mark" true
      (head_recorded_by keeper_a);
    Alcotest.(check (list string)) "so keeper-a still retries the head"
      [ lane_head; lane_fallback ] (fresh_order_for keeper_a))
;;

let test_the_recorders_retry_renews_then_clears_the_mark () =
  with_runtime_config runtime_toml_with_lane (fun () ->
    (* Tick 1: the head times out, the fallback answers. *)
    Alcotest.(check (list string)) "tick 1 rotates to the fallback"
      [ lane_head; lane_fallback ]
      (walk_resilient ~turn:turn_a ~head_answers:false (fresh_order_for keeper_a));
    (* Tick 2: keeper-a tries the head once more; it fails again. *)
    Alcotest.(check (list string)) "tick 2 tries the head again, then the fallback"
      [ lane_head; lane_fallback ]
      (walk_resilient ~turn:turn_a ~head_answers:false (fresh_order_for keeper_a));
    Alcotest.(check bool) "the second failure renews keeper-a's mark" true
      (head_recorded_by keeper_a);
    Alcotest.(check (list string)) "keeper-b still walks behind the renewed mark"
      [ lane_fallback; lane_head ] (fresh_order_for keeper_b);
    (* Tick 3: the head answers keeper-a; the mark is gone for everyone. *)
    Alcotest.(check (list string)) "tick 3 is served by the head"
      [ lane_head ]
      (walk_resilient ~turn:turn_a ~head_answers:true (fresh_order_for keeper_a));
    Alcotest.(check bool) "the answer clears the mark" true
      (Option.is_none (head_recorder ()));
    Alcotest.(check (list string)) "keeper-b walks the declared order again"
      [ lane_head; lane_fallback ] (fresh_order_for keeper_b))
;;

let test_run_named_dispatches_the_recorders_marked_head_first () =
  with_runtime_config runtime_toml_with_lane (fun () ->
    let head = Option.get (Runtime.get_runtime_by_id lane_head) in
    Runtime_candidate_backpressure.note_failed_attempt
      ~candidate:head.Runtime_instance.candidate_backpressure
      ~failure:Runtime_candidate_backpressure.Provider_timeout
      ~recorded_by:keeper_a;
    Alcotest.(check string) "keeper-a's turn dispatches the head it saw fail"
      lane_head
      (first_dispatch ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn turn_a) "resilient");
    Alcotest.(check string) "keeper-b's turn dispatches the fallback"
      lane_fallback
      (first_dispatch ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn turn_b) "resilient");
    Alcotest.(check string) "a one-shot walk dispatches the fallback"
      lane_fallback
      (first_dispatch ~walk_owner:Keeper_walk_owner.One_shot_walk "resilient"))
;;

(* A completion review runs once under a disposable name. A failure it saw
   must not become a mark only that name could retry: it leaves the head's
   evidence as it was. *)
let test_a_one_shot_walk_records_no_failure () =
  with_runtime_config runtime_toml_with_lane (fun () ->
    let one_shot_walk ids =
      Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:Keeper_walk_owner.One_shot_walk
        ~runtime_id:"resilient" ~runtime_id_of:Fun.id
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
          attempt_without_effect
            (if String.equal runtime_id lane_head then head_timeout () else Ok runtime_id)
            None)
        ids
    in
    let (_ : (string, Agent_core.Error.t) result) = one_shot_walk [ lane_head; lane_fallback ] in
    Alcotest.(check bool) "the head holds no mark" true (Option.is_none (head_recorder ()));
    let (_ : string list) =
      walk_resilient ~turn:turn_a ~head_answers:false [ lane_head; lane_fallback ]
    in
    let (_ : (string, Agent_core.Error.t) result) = one_shot_walk [ lane_head; lane_fallback ] in
    Alcotest.(check bool) "keeper-a's mark keeps keeper-a as its recorder" true
      (head_recorded_by keeper_a))
;;

(* A one-shot walk records no failed attempt, but an answer it receives is
   still evidence about the candidate: it clears a mark another Keeper
   recorded, so every Keeper walks the declared order again. *)
let test_a_one_shot_walks_answer_clears_another_keepers_mark () =
  with_runtime_config runtime_toml_with_lane (fun () ->
    let (_ : string list) =
      walk_resilient ~turn:turn_a ~head_answers:false [ lane_head; lane_fallback ]
    in
    Alcotest.(check bool) "keeper-a recorded the head's failure" true
      (head_recorded_by keeper_a);
    let one_shot_attempts = ref [] in
    let result =
      Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:Keeper_walk_owner.One_shot_walk
        ~runtime_id:"resilient" ~runtime_id_of:Fun.id
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
          one_shot_attempts := !one_shot_attempts @ [ runtime_id ];
          attempt_without_effect (Ok runtime_id) None)
        [ lane_head; lane_fallback ]
    in
    Alcotest.(check (result string reject)) "the head answers the one-shot walk"
      (Ok lane_head) (Result.map_error (fun _ -> ()) result);
    Alcotest.(check (list string)) "the one-shot walk dispatched only the head"
      [ lane_head ] !one_shot_attempts;
    Alcotest.(check bool) "the answer clears keeper-a's mark" true
      (Option.is_none (head_recorder ()));
    Alcotest.(check (list string)) "keeper-b walks the declared order again"
      [ lane_head; lane_fallback ] (fresh_order_for keeper_b))
;;

let test_checkpoint_saves_drive_retry_and_completion () =
  let progress = Progress.create () in
  let write (snapshot : Agent_core.Agent.checkpoint_snapshot) =
    Alcotest.(check bool) "same-run retry closed before writing" false
      (Progress.same_run_retry_allowed progress);
    Progress.record_saved progress snapshot.stage;
    Ok ()
  in
  let open Agent_core.Agent in
  let failed = Error "disk full" in
  let steps =
    [ After_input_wait_changed, Some write, Ok (), false, 0, 0
    ; After_assistant_collected, None, Ok (), false, 0, 0
    ; After_tool_results_appended, Some (fun _ -> Ok ()), Ok (), false, 0, 0
    ; After_tool_results_appended, Some (fun _ -> failed), failed, false, 0, 0
    ; After_rejected_response_dropped, Some write, Ok (), false, 0, 0
    ; After_assistant_collected, Some write, Ok (), false, 0, 1
    ; After_context_injection, Some write, Ok (), true, 0, 1
    ; After_tool_results_appended, Some write, Ok (), true, 1, 1
    ; After_assistant_collected, Some write, Ok (), true, 1, 2
    ; After_context_injection, Some write, Ok (), true, 1, 2
    ; After_tool_results_appended, Some write, Ok (), true, 2, 2
    ]
  in
  List.iter (fun (stage, sink, answer, resumable, tools, assistants) ->
    let label = checkpoint_stage_to_string stage in
    Alcotest.(check (result unit string)) label answer
      (Progress.observe_sink progress sink (progress_snapshot stage));
    Alcotest.(check bool) label false (Progress.same_run_retry_allowed progress);
    Alcotest.(check (triple bool int int)) label (resumable, tools, assistants)
      (Progress.can_resume_after_tools progress, Progress.tool_result_saves progress,
       Progress.assistant_saves progress))
    steps
;;

let attributed_empty_completion stop_reason =
  Agent_core.Error.Provider
    (Llm_provider.Error.EmptyCompletion
       { provider = "openrouter"
       ; stop_reason
       ; detail = "empty assistant turn"
       })
;;

let describe_hint (hint : Keeper_walk_order.deferred_runtime_lane) =
  Printf.sprintf "%s: %s -> [%s]" hint.Keeper_walk_order.assignment_id hint.Keeper_walk_order.failed_runtime_id
    (String.concat "; " (Keeper_walk_order.deferred_runtime_ids hint))
;;

(* The last candidate of a chat
   operation saved tool results and then failed on a server error, so the
   operation continues on that candidate. The hint keeps the assignment and
   names nothing but the failed candidate, alone or at the end of a lane. *)
let test_a_chat_operation_resumes_its_last_candidate_after_saved_tool_results () =
  let tools_then_bad_gateway ~save _candidate =
    save Agent_core.Agent.After_tool_results_appended Wrote;
    bad_gateway
  in
  let result, hints, rows =
    same_path_walk ~continuation:resume_chat_operation [ "only" ]
      tools_then_bad_gateway
  in
  Alcotest.(check (list string)) "a lone candidate defers to itself"
    [ "lane.chat: only -> [only]" ] (List.map describe_hint hints);
  Alcotest.(check (list string)) "and the walk records that decision"
    [ "only" ] rows;
  Alcotest.(check (result string string)) "the turn still fails with its own error"
    (Error (Agent_core.Error.to_string bad_gateway))
    (Result.map_error Agent_core.Error.to_string result);
  let _result, hints, _rows =
    same_path_walk ~continuation:resume_chat_operation [ "first"; "last" ]
      (fun ~save candidate ->
         match candidate with
         | "first" -> retryable_network_error "first dropped before any stage"
         | _ -> tools_then_bad_gateway ~save candidate)
  in
  Alcotest.(check (list string)) "the end of a lane defers to that candidate only"
    [ "lane.chat: last -> [last]" ] (List.map describe_hint hints)
;;

(* An attributed empty answer still proves that the provider saw the request,
   but a direct operation must not discard tool results it already saved. The
   next attempt can resume once; without another saved tool result the progress
   guard withholds a second hint. *)
let test_a_chat_operation_resumes_after_attributed_empty_completion () =
  List.iter
    (fun stop_reason ->
       let result, hints, rows =
         same_path_walk ~continuation:resume_chat_operation [ "only" ]
           (fun ~save _candidate ->
              save Agent_core.Agent.After_tool_results_appended Wrote;
              attributed_empty_completion stop_reason)
       in
       Alcotest.(check (list string))
         (Llm_provider.Types.stop_reason_to_metric_label stop_reason)
         [ "lane.chat: only -> [only]" ]
         (List.map describe_hint hints);
       Alcotest.(check (list string)) "the decision is recorded" [ "only" ] rows;
       match result with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail "an empty completion unexpectedly succeeded")
    [ Llm_provider.Types.EndTurn
    ; Llm_provider.Types.MaxTokens
    ; Llm_provider.Types.StopSequence
    ]
;;

let test_cooperative_yield_retains_checkpoint () =
  List.iter (fun stop_reason ->
    let stopped = { (completed_run_result ()) with Runtime_agent.stop_reason } in
    match Keeper_turn_driver_try_provider.apply_accept ~runtime_id:"only" ~accept:(fun _ -> false) stopped with
    | Ok observed -> Alcotest.(check bool) "cooperative yield retains its checkpoint"
        true (observed = stopped)
    | Error _ -> Alcotest.fail "cooperative yield became a failure")
    [Runtime_agent.Yielded_to_durable_stimulus {turns_used=2; provider_turn_ordinal = 17 }]
;;

let guarded_accept_rejection ?(content = []) stop_reason =
  let result = completed_run_result () in
  let response = { result.response with content; stop_reason } in
  match Llm_provider.Complete_common.ensure_nonempty_completion (Ok response) with
  | Error _ -> Alcotest.fail "SDK guard erased the typed terminal"
  | Ok response ->
    (match Keeper_turn_driver_try_provider.apply_accept ~runtime_id:"only"
        ~accept:Keeper_tooling.Response.accepts_response
        { result with response } with
     | Error error -> error
     | Ok _ -> Alcotest.fail "the rejected terminal became a successful answer")
;;

let test_guarded_empty_max_tokens_resumes_saved_operation () =
  let error = guarded_accept_rejection Llm_provider.Types.MaxTokens in
  (match Keeper_internal_error.classify_masc_internal_error error with
   | Some internal ->
     let json = Keeper_internal_error.masc_internal_error_to_json internal in
     Alcotest.(check string) "original no-progress reason"
       "no_usable_progress" (string_member "reason_kind" json);
     Alcotest.(check string) "original empty response shape"
       "empty" (string_member "response_shape" json);
     Alcotest.(check string) "original authoritative terminal"
       "max_tokens" (string_member "stop_reason" json)
   | None -> Alcotest.fail "accept rejection lost its typed evidence");
  List.iter
    (fun boundary ->
       let route = Keeper_runtime_failure_route.route_of_error ~boundary error in
       Alcotest.(check bool) "empty truncation retains its attributed retry policy"
         true
         (route = Keeper_runtime_failure_route.Retry_after_observed
            { retry_class = Keeper_runtime_failure_route.Empty_completion
                { stop_reason = Llm_provider.Types.MaxTokens }
            ; retry_after = None
            }))
    [ Keeper_runtime_failure_route.Masc_execution
    ; Keeper_runtime_failure_route.Agent_core_execution
    ];
  let attempts = ref 0 in
  let result, hints, rows =
    same_path_walk ~continuation:resume_chat_operation [ "only" ]
      (fun ~save _candidate ->
         incr attempts;
         save Agent_core.Agent.After_tool_results_appended Wrote;
         error)
  in
  Alcotest.(check int) "saved tools are not replayed in the current walk" 1 !attempts;
  Alcotest.(check (list string)) "the operation retains only its original path"
    [ "lane.chat: only -> [only]" ] (List.map describe_hint hints);
  Alcotest.(check (list string)) "the resume decision is recorded" [ "only" ] rows;
  Alcotest.(check (result string string)) "truncation is not promoted to success"
    (Error (Agent_core.Error.to_string error))
    (Result.map_error Agent_core.Error.to_string result)
;;

let test_guarded_empty_max_tokens_still_requires_saved_operation_progress () =
  let error = guarded_accept_rejection Llm_provider.Types.MaxTokens in
  List.iter
    (fun (label, continuation, stage, outcome) ->
       let attempts = ref 0 in
       let _result, hints, rows =
         same_path_walk ~continuation [ "only" ]
           (fun ~save _candidate ->
              incr attempts;
              save stage outcome;
              error)
       in
       Alcotest.(check int) (label ^ ": no immediate replay") 1 !attempts;
       Alcotest.(check (list string)) (label ^ ": no continuation") []
         (List.map describe_hint hints);
       Alcotest.(check (list string)) (label ^ ": no decision") [] rows)
    [ "only an answer was saved", resume_chat_operation,
        Agent_core.Agent.After_assistant_collected, Wrote
    ; "tool-results write was stale", resume_chat_operation,
        Agent_core.Agent.After_tool_results_appended, Wrote_nothing
    ; "tool-results write failed", resume_chat_operation,
        Agent_core.Agent.After_tool_results_appended, Write_failed
    ; "a heartbeat cycle restarts", Keeper_lane_walk.Restart_cycle,
        Agent_core.Agent.After_tool_results_appended, Wrote
    ]
;;

let test_guarded_terminal_and_nonempty_truncation_controls_do_not_resume () =
  List.iter
    (fun (label, content, stop_reason) ->
       let error = guarded_accept_rejection ~content stop_reason in
       let route = Keeper_runtime_failure_route.route_of_error
           ~boundary:Keeper_runtime_failure_route.Masc_execution error in
       Alcotest.(check bool) (label ^ ": no same-path retry") false
         (Keeper_runtime_failure_route.route_resumes_on_same_path route);
       let core_route = Keeper_runtime_failure_route.route_of_error
           ~boundary:Keeper_runtime_failure_route.Agent_core_execution error in
       Alcotest.(check bool) (label ^ ": other accept errors keep their core boundary")
         true
         (core_route = Keeper_runtime_failure_route.Exhausted_visible_alive
            { terminal = Keeper_runtime_failure_route.Internal_opaque });
       let result, hints, rows =
         same_path_walk ~continuation:resume_chat_operation [ "only" ]
           (fun ~save _candidate ->
              save Agent_core.Agent.After_tool_results_appended Wrote;
              error)
       in
       Alcotest.(check (list string)) (label ^ ": no continuation") []
         (List.map describe_hint hints);
       Alcotest.(check (list string)) (label ^ ": no decision") [] rows;
       Alcotest.(check (result string string)) (label ^ ": error retained")
         (Error (Agent_core.Error.to_string error))
         (Result.map_error Agent_core.Error.to_string result))
    [ "refusal", [], Llm_provider.Types.Refusal
    ; "content filter", [], Llm_provider.Types.ContentFilter
    ; "repetition truncation", [], Llm_provider.Types.RepetitionTruncation
    ; "blank-only truncation", [ Llm_provider.Types.Text " \n" ], Llm_provider.Types.MaxTokens
    ; "thinking-only truncation",
        [ Llm_provider.Types.Thinking { signature = None; content = "private" } ],
        Llm_provider.Types.MaxTokens
    ; "partial-content truncation", [ Llm_provider.Types.Text "partial" ],
        Llm_provider.Types.MaxTokens
    ]
;;

let test_guarded_empty_truncation_requires_owner_carrier_at_core_boundary () =
  let module Foreign = struct
    type Agent_core.Error.carrier += Value
  end in
  let typed = guarded_accept_rejection Llm_provider.Types.MaxTokens in
  let message = Agent_core.Error.to_string typed in
  let plain = Agent_core.Error.Internal message in
  let foreign = Agent_core.Error.Internal_carried { message; carrier = Foreign.Value } in
  let altered_message =
    match typed with
    | Agent_core.Error.Internal_carried value ->
      Agent_core.Error.Internal_carried { value with message = "not an encoded envelope" }
    | Agent_core.Error.Api _ | Agent_core.Error.Provider _
    | Agent_core.Error.Agent _ | Agent_core.Error.Mcp _
    | Agent_core.Error.Config _ | Agent_core.Error.Serialization _
    | Agent_core.Error.Io _ | Agent_core.Error.Orchestration _
    | Agent_core.Error.Internal _ | Agent_core.Error.Media _ ->
      Alcotest.fail "producer lost its own typed carrier"
  in
  List.iter
    (fun (label, error, expected) ->
       let route = Keeper_runtime_failure_route.route_of_error
           ~boundary:Keeper_runtime_failure_route.Agent_core_execution error in
       Alcotest.(check bool) label expected
         (Keeper_runtime_failure_route.route_resumes_on_same_path route))
    [ "actual owner carrier", typed, true
    ; "plain serialized text", plain, false
    ; "foreign carrier message", foreign, false
    ; "owner value ignores altered message", altered_message, true
    ];
  let persisted_route = Keeper_runtime_failure_route.route_of_error
      ~boundary:Keeper_runtime_failure_route.Masc_execution plain in
  Alcotest.(check bool) "existing explicit MASC persisted boundary is retained"
    true (Keeper_runtime_failure_route.route_resumes_on_same_path persisted_route)
;;

let test_deterministic_empty_stops_do_not_resume_after_saved_tool_results () =
  List.iter
    (fun stop_reason ->
       let error = attributed_empty_completion stop_reason in
       let result, hints, rows =
         same_path_walk ~continuation:resume_chat_operation [ "only" ]
           (fun ~save _candidate ->
              save Agent_core.Agent.After_tool_results_appended Wrote;
              error)
       in
       Alcotest.(check (list string))
         (Llm_provider.Types.stop_reason_to_metric_label stop_reason)
         [] (List.map describe_hint hints);
       Alcotest.(check (list string)) "no resume decision is recorded" [] rows;
       Alcotest.(check (result string string)) "the terminal error is preserved"
         (Error (Agent_core.Error.to_string error))
         (Result.map_error Agent_core.Error.to_string result))
    [ Llm_provider.Types.Refusal
    ; Llm_provider.Types.ContentFilter
    ; Llm_provider.Types.RepetitionTruncation
    ]
;;

(* §3.1–§3.5: each condition alone withholds the same-path hint. *)
let test_no_same_path_hint_unless_every_condition_holds () =
  let overflow =
    Agent_core.Error.Api
      (Agent_core.Retry.ContextOverflow { message = "too long"; limit = Some 32768 })
  in
  let cases =
    [ ( "no stage saved"
      , resume_chat_operation
      , [ "only" ]
      , fun ~save:_ _ -> bad_gateway )
    ; ( "only the answer saved"
      , resume_chat_operation
      , [ "only" ]
      , fun ~save _ ->
          save Agent_core.Agent.After_assistant_collected Wrote;
          bad_gateway )
    ; ( "the tool-results save failed"
      , resume_chat_operation
      , [ "only" ]
      , fun ~save _ ->
          save Agent_core.Agent.After_tool_results_appended Write_failed;
          bad_gateway )
    (* The store's stale no-op: the sink answered [Ok ()] and the canonical
       checkpoint the operation would resume from was left as it was. *)
    ; ( "the tool-results write was skipped as stale"
      , resume_chat_operation
      , [ "only" ]
      , fun ~save _ ->
          save Agent_core.Agent.After_tool_results_appended Wrote_nothing;
          bad_gateway )
    ; ( "a heartbeat cycle restarts"
      , Keeper_lane_walk.Restart_cycle
      , [ "only" ]
      , fun ~save _ ->
          save Agent_core.Agent.After_tool_results_appended Wrote;
          bad_gateway )
    ; ( "a failure that waiting does not change"
      , resume_chat_operation
      , [ "only" ]
      , fun ~save _ ->
          save Agent_core.Agent.After_context_injection Wrote;
          Agent_core.Error.Api (Agent_core.Retry.NotFound { message = "no such model" }) )
    ; ( "an earlier candidate overflowed"
      , resume_chat_operation
      , [ "wide"; "narrow" ]
      , fun ~save candidate ->
          match candidate with
          | "wide" -> overflow
          | _ ->
            save Agent_core.Agent.After_tool_results_appended Wrote;
            bad_gateway )
    ]
  in
  List.iter
    (fun (label, continuation, candidates, attempt) ->
       let _result, hints, rows = same_path_walk ~continuation candidates attempt in
       Alcotest.(check (list string)) label [] (List.map describe_hint hints);
       Alcotest.(check (list string)) (label ^ ": and no decision is recorded") [] rows)
    cases
;;

(* The heartbeat lane must never ask to resume an operation: its hint replaces
   the next cycle's candidates, so a hint naming the path this cycle failed on
   would leave that cycle one candidate and no failover. Its only caller is
   production, so the value it passes is read here instead. *)
let test_the_heartbeat_lane_restarts_its_cycle () =
  Alcotest.(check bool) "the autonomous lane restarts instead of resuming" true
    (match Masc.Keeper_unified_turn_execution.lane_retry_continuation with
     | Keeper_lane_walk.Restart_cycle -> true
     | Keeper_lane_walk.Resume_operation_checkpoint _ -> false)
;;

let suites =
  [ ( "resumed walks and restarts"
    , [ Alcotest.test_case
            "a tool's own failure hands nothing to the next cycle"
            `Quick
            test_a_tools_own_failure_hands_nothing_to_the_next_cycle
      ; Alcotest.test_case
            "fence on an unobserved effect resumes the chat operation"
            `Quick
            test_fence_on_unobserved_effect_resumes_the_chat_operation
      ; Alcotest.test_case
            "fence on an attempted effect does not resume"
            `Quick
            test_fence_on_attempted_effect_does_not_resume
      ; Alcotest.test_case
            "a stall with nothing saved restarts from the input"
            `Quick
            test_a_stall_with_nothing_saved_restarts_from_the_input
      ; Alcotest.test_case
            "a fenced stall with nothing saved restarts from the input"
            `Quick
            test_a_fenced_stall_with_nothing_saved_restarts_from_the_input
      ; Alcotest.test_case
            "a stall with tool results saved resumes and does not restart"
            `Quick
            test_a_stall_with_tool_results_saved_resumes_and_does_not_restart
      ; Alcotest.test_case
            "a resumed retry whose request was not sent waits on its checkpoint"
            `Quick
            test_a_resumed_retry_whose_request_was_not_sent_waits_on_its_checkpoint
      ; Alcotest.test_case
            "a resumed retry whose sent request stalled does not wait again"
            `Quick
            test_a_resumed_retry_whose_sent_request_stalled_does_not_wait_again
      ; Alcotest.test_case
            "another continuation whose request was not sent does not wait"
            `Quick
            test_another_continuation_whose_request_was_not_sent_does_not_wait
      ; Alcotest.test_case
            "an attempted effect neither resumes nor restarts"
            `Quick
            test_an_attempted_effect_neither_resumes_nor_restarts
      ; Alcotest.test_case
            "a failure the clock does not heal does not restart"
            `Quick
            test_a_failure_the_clock_does_not_heal_does_not_restart
      ; Alcotest.test_case
            "deferred dispatch leaves a stated reset uncalled"
            `Quick
            test_deferred_dispatch_leaves_a_stated_reset_uncalled
      ; Alcotest.test_case
            "a resumed walk goes on past the hint to the failed runtime last"
            `Quick
            test_a_resumed_walk_goes_on_past_the_hint_and_reaches_the_failed_runtime_last
      ; Alcotest.test_case
            "a resting hint path does not hold a serving lane candidate"
            `Quick
            test_a_resting_hint_path_does_not_hold_a_serving_lane_candidate
      ; Alcotest.test_case
            "a chain of resumed walks ends when its untried candidates run out"
            `Quick
            test_a_chain_of_resumed_walks_ends_when_its_untried_candidates_run_out
      ; Alcotest.test_case
            "a resumed walk stopping on a tried candidate defers only its untried rest"
            `Quick
            test_a_resumed_walk_that_stops_on_a_tried_candidate_defers_only_its_untried_rest
      ; Alcotest.test_case
            "official client quota excludes registry API-key scope"
            `Quick
            test_official_client_does_not_inherit_registry_api_key_scope
      ; Alcotest.test_case
            "a success leaves the next walk declared"
            `Quick
            test_a_success_leaves_the_next_walk_declared
      ; Alcotest.test_case
            "the recorder walks the head again on its next cycle"
            `Quick
            test_the_recorder_walks_the_head_again_on_its_next_cycle
      ; Alcotest.test_case
            "another keeper still walks behind the failed head"
            `Quick
            test_another_keeper_still_walks_behind_the_failed_head
      ; Alcotest.test_case
            "the recorder's retry renews then clears the mark"
            `Quick
            test_the_recorders_retry_renews_then_clears_the_mark
      ; Alcotest.test_case
            "run_named dispatches the recorder's marked head first"
            `Quick
            test_run_named_dispatches_the_recorders_marked_head_first
      ; Alcotest.test_case
            "a one-shot walk records no failure"
            `Quick
            test_a_one_shot_walk_records_no_failure
      ; Alcotest.test_case
            "a one-shot walk's answer clears another keeper's mark"
            `Quick
            test_a_one_shot_walks_answer_clears_another_keepers_mark
      ; Alcotest.test_case
            "only classified checkpoint writes authorize resume and completion"
            `Quick test_checkpoint_saves_drive_retry_and_completion
      ; Alcotest.test_case
            "a chat operation resumes its last candidate after saved tool results"
            `Quick
            test_a_chat_operation_resumes_its_last_candidate_after_saved_tool_results
      ; Alcotest.test_case
            "a chat operation resumes after an attributed empty completion"
            `Quick
            test_a_chat_operation_resumes_after_attributed_empty_completion
      ; Alcotest.test_case
            "a cooperative yield keeps its checkpoint"
            `Quick test_cooperative_yield_retains_checkpoint
      ; Alcotest.test_case
            "guarded empty MaxTokens resumes the saved operation"
            `Quick
            test_guarded_empty_max_tokens_resumes_saved_operation
      ; Alcotest.test_case
            "guarded empty MaxTokens still requires saved operation progress"
            `Quick
            test_guarded_empty_max_tokens_still_requires_saved_operation_progress
      ; Alcotest.test_case
            "guarded terminal and nonempty truncation controls do not resume"
            `Quick
            test_guarded_terminal_and_nonempty_truncation_controls_do_not_resume
      ; Alcotest.test_case
            "guarded empty truncation requires its owner carrier at the core boundary"
            `Quick
            test_guarded_empty_truncation_requires_owner_carrier_at_core_boundary
      ; Alcotest.test_case
            "deterministic empty stops do not resume after saved tool results"
            `Quick
            test_deterministic_empty_stops_do_not_resume_after_saved_tool_results
      ; Alcotest.test_case
            "no same-path hint unless every condition holds"
            `Quick
            test_no_same_path_hint_unless_every_condition_holds
      ; Alcotest.test_case
            "the heartbeat lane restarts its cycle"
            `Quick
            test_the_heartbeat_lane_restarts_its_cycle
      ] )
  ]

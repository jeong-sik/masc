(* Census of runtime-candidate rotation eligibility, per agent-core error class.

   [Keeper_lane_walk.attempt_runtime_candidates] owns the decision "does this
   lane move to its next declared candidate". The decision is reached through a
   chain — [lane_should_retry] -> [core_error_to_http_error] ->
   [Runtime_attempt_fsm.should_try_next] — where two of the three links can
   answer [false] for reasons that are invisible at the call site. Reading the
   chain predicts the outcome; this test measures it.

   Each case drives the real loop with two candidates: the first fails with the
   error under test, the second would succeed. Reaching the second candidate is
   rotation; stopping at the first is not. The recorded attempt list is the
   observation, so a change anywhere in the chain shows up here as a changed
   census row rather than as silently lost failover.

   Error classes are the ones observed on the live fleet, so each row carries
   the class's share of one day of keeper cycle failures (system_log
   2026-08-11, 284 [keeper cycle FAILED] lines). That count is context for
   which rows matter, not an assertion. *)

module Keeper_walk_owner = Masc.Keeper_walk_owner
module Keeper_turn_driver = Masc.Keeper_turn_driver

let first_candidate = "first.model"
let second_candidate = "second.model"

let emit_manifest_ignored ?status:_ ?decision:_ _event = ()

let test_fleet_turn = { Keeper_walk_owner.keeper_name = "census-test" }


(* Attempted candidate ids, in order, for a lane whose first candidate fails
   with [error]. *)
let attempted_candidates ?(dispatch = Masc.Keeper_attempt_dispatch.Dispatched) error =
  let attempts = ref [] in
  let _result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"census"
      ~runtime_id_of:(fun candidate -> candidate)
      ~emit_runtime_manifest:emit_manifest_ignored
      ~run_attempt:(fun ~idx:_ ~runtime_id candidate ->
        attempts := !attempts @ [ runtime_id ];
        if String.equal candidate first_candidate
        then
          ( Error error
          , None
          , Masc.Keeper_provider_attempt_effect.No_effect_observed
          , dispatch )
        else if String.equal candidate second_candidate
        then
          ( Ok runtime_id
          , None
          , Masc.Keeper_provider_attempt_effect.No_effect_observed
          , Masc.Keeper_attempt_dispatch.Dispatched )
        else Alcotest.failf "unexpected candidate %s" candidate)
      [ first_candidate; second_candidate ]
  in
  !attempts

let rotates ?dispatch error =
  match attempted_candidates ?dispatch error with
  | [ _first ] -> false
  | [ _first; _second ] -> true
  | other ->
    Alcotest.failf
      "census expects one or two attempts, got %d"
      (List.length other)

(* --- error class constructors, one per observed production failure --- *)

let provider_hard_quota =
  Agent_core.Error.Provider
    (Llm_provider.Error.HardQuota
       { provider = "claude_code"
       ; refusal = Llm_provider.Retry.Limit_spent
       ; retry_after = None
       ; detail = "Claude Code subscription quota blocked"
       })

let provider_rate_limit =
  Agent_core.Error.Provider
    (Llm_provider.Error.RateLimit
       { provider = "claude_code"; retry_after = None; detail = "throttled" })

let provider_unavailable =
  Agent_core.Error.Provider
    (Llm_provider.Error.ProviderUnavailable
       { provider = "ollama_cloud"; detail = "provider unavailable" })

let provider_network_error =
  Agent_core.Error.Provider
    (Llm_provider.Error.NetworkError
       { provider = "ollama_cloud"
       ; kind = Llm_provider.Http_error.Unknown
       ; timeout_phase = None
       ; detail = "failed to resolve hostname: ollama.com"
       })

let provider_server_error_transient =
  Agent_core.Error.Provider
    (Llm_provider.Error.ServerError
       { provider = "ollama_cloud"
       ; code = 503
       ; transient = true
       ; detail = "upstream unavailable"
       })

let provider_reported_error =
  Agent_core.Error.Provider
    (Llm_provider.Error.ProviderReportedError
       { provider = "claude_code"
       ; error_type = Some "turn_failed"
       ; detail = "terminal subtype"
       })

let api_network_error =
  Agent_core.Error.Api
    (Agent_core.Retry.NetworkError
       { message = "failed to resolve hostname: ollama.com"
       ; kind = Llm_provider.Http_error.Unknown
       })

let api_payment_required =
  Agent_core.Error.Api
    (Agent_core.Retry.PaymentRequired
        { status = 402; retry_after = None; message = "quota exhausted" })

let api_rate_limited =
  Agent_core.Error.Api
    (Agent_core.Retry.RateLimited { message = "429"; retry_after = None })

let api_server_error =
  Agent_core.Error.Api
    (Agent_core.Retry.ServerError { status = 503; message = "unavailable" })

let api_context_overflow =
  Agent_core.Error.Api
    (Agent_core.Retry.ContextOverflow
       { message = "context window exceeded"; limit = Some 128_000 })

(* What a model-input projection returns when this candidate's declared
   ceiling cannot carry the turn. Built through the production constructor so
   the census measures the real path, not a hand-written copy of it. On
   2026-08-23 this refusal was reported as [Config (InvalidConfig _)] and the
   lane stopped at its first candidate for eight hours (#29676). *)
let projection_capacity_refusal =
  Runtime_model_input_tail_window.budget_error_to_core_error
    (Runtime_model_input_tail_window.Reservation_exceeds_capacity
       { capacity_bytes = 131_072
       ; reserved_bytes = 3_116
       ; undroppable_bytes = 141_937
       })

let api_invalid_request_unknown_model =
  Agent_core.Error.Api
    (Agent_core.Retry.InvalidRequest
       { message = "model not found"
       ; reason = Agent_core.Retry.Unknown_invalid_request
       })

(* A 404 the provider answers for a model it does not serve. [Retry.classify_error]
   reads the status as [NotFound] and [Keeper_runtime_failure_route] routes it to
   [Model_unavailable]; the walk must rotate on it rather than stop on the
   candidate whose model does not exist. Both constructors carry the same fact:
   the HTTP classifier produces [Api (NotFound _)], the official clients produce
   [Provider (NotFound _)]. *)
let api_not_found =
  Agent_core.Error.Api
    (Agent_core.Retry.NotFound { message = "model not found" })

let provider_not_found =
  Agent_core.Error.Provider
    (Llm_provider.Error.NotFound
       { provider = "ollama_cloud"; detail = "model not found" })

(* A credential the binding was given and its provider refuses. The failure
   route names a same-turn rotation ([Auth_failed] for a 401,
   [Authorization_refused] for a 403), like the 404 above. *)
let api_auth_error =
  Agent_core.Error.Api (Agent_core.Retry.AuthError { message = "invalid api key" })

let provider_authorization_error =
  Agent_core.Error.Provider
    (Llm_provider.Error.AuthorizationError
       { provider = "claude_code"; detail = "not authorized for this model" })

let api_attempt_rejected =
  Agent_core.Provider_failure_attribution.core_error_of_http_error
    (Llm_provider.Http_error.AcceptRejected
       { reason = "selected runtime cannot encode the request" })

(* A provider's own 400, as the HTTP classifier reads it. On 2026-09-04
   02:36Z-04:28Z a model that accepts one temperature answered 123 requests
   with this body; unlike the pre-wire [AcceptRejected] above it carries no
   typed reason, so the lane stops on it (#33057). *)
let api_invalid_request_vendor_400 =
  Agent_core.Error.Api
    (Agent_core.Retry.classify_error
       ~retry_after_header:None
       ~status:400
       ~body:
         {|{"error":{"message":"Invalid request (unknown): invalid temperature: only 0.6 is allowed for this model","type":"invalid_request_error"}}|})

(* Three verbatim Codex app-server live-log classes as [Internal] strings,
   which pin that [Internal] itself stays non-rotating for genuine MASC
   defects. The typed rows below them are what [codex_error_to_core_error]
   gives the same failures, mirroring the claude_code and antigravity
   conversions. *)
let internal_app_server_timeout =
  Agent_core.Error.Internal
    "Codex app-server turn timed out after 300.000s"

let internal_stream_disconnected =
  Agent_core.Error.Internal
    "Codex app-server turn failed: stream disconnected before completion"

let internal_remote_command_failed =
  Agent_core.Error.Internal
    "Codex app-server turn failed: Error running remote command"

(* Typed forms of the same boundary failures. *)
let api_turn_budget_timeout =
  Agent_core.Error.Api
    (Agent_core.Retry.Timeout
       { message = "Codex app-server turn timed out after 300.000s"
       ; phase = None
       })

let provider_parse_error =
  Agent_core.Error.Provider
    (Llm_provider.Error.ParseError
       { detail = "turn: unsupported stream message type" })

let provider_unknown_variant =
  Agent_core.Error.Provider
    (Llm_provider.Error.UnknownVariant
       { type_name = "codex_app_server.server_request"; value = "applyPatch" })

let serialization_parse_error =
  Agent_core.Error.Serialization
    (Agent_core.Error.JsonParseError { detail = "result event: field missing" })

(* Three provider failures the walk and the route must read the same way:
   a terminal the provider ended its stream with, a stream whose bytes broke
   the wire format, and a 5xx the provider marked as permanent. *)
let provider_terminal =
  Agent_core.Error.Provider
    (Llm_provider.Error.ProviderTerminal
       { provider = "claude_code"
       ; kind = Llm_provider.Http_error.Session_conflict
       ; detail = "session already in use"
       })

let provider_wire_malformed_payload =
  Agent_core.Error.Provider
    (Llm_provider.Error.ProviderWireError
       { provider = "glm"
       ; format = Llm_provider.Http_error.Sse
       ; kind = Llm_provider.Http_error.Malformed_payload
       ; detail = "malformed SSE payload"
       })

let provider_server_error_not_transient =
  Agent_core.Error.Provider
    (Llm_provider.Error.ServerError
       { provider = "ollama_cloud"
       ; code = 500
       ; transient = false
       ; detail = "internal error"
       })

let config_invalid =
  Agent_core.Error.Config
    (Agent_core.Error.InvalidConfig
       { field = "model"; detail = "unknown model id" })

(* What [Runtime_instance.validate_dispatch_credential] answers before a call:
   the environment does not have the key the account declares, or the account
   needs a key and declares none. *)
let config_missing_key =
  Agent_core.Error.Config (Agent_core.Error.MissingEnvVar { var_name = "PROVIDER_KEY" })

let config_undeclared_key =
  Agent_core.Error.Config
    (Agent_core.Error.CredentialUnavailable
       { provider_id = "keyed"; carrier = Agent_core.Error.UndeclaredCredential })

(* What the Claude Code and Antigravity runtimes type when an exception
   reaches their boundary that nothing expected -- here the refused
   process-group signal of #39768. It used to be filed as a provider parse
   error; it is a masc internal error now, and the walk stops on it as it did
   on the parse error. Only the label changed, not the rotation. *)
let runtime_boundary_exception =
  Keeper_internal_error.core_error_of_masc_internal_error
    (Keeper_internal_error.Internal_unhandled_exception
       { site = "claude_code.runtime_boundary"
       ; exn_repr = "Unix.Unix_error(Unix.EPERM, \"kill\", \"\")"
       ; transport_error_kind = None
       })

(* label, error, observed count of [keeper cycle FAILED] on 2026-08-11 *)
let census_rows =
  [ "provider:hard_quota", provider_hard_quota, 103
  ; "provider:network_error", provider_network_error, 62
  ; "internal:stream_disconnected", internal_stream_disconnected, 28
  ; "serialization:parse_error", serialization_parse_error, 29
  ; "internal:app_server_timeout", internal_app_server_timeout, 22
  ; "provider:reported_error", provider_reported_error, 14
  ; "api:context_overflow", api_context_overflow, 9
  ; "internal:remote_command_failed", internal_remote_command_failed, 4
  ; "internal:runtime_boundary_exception", runtime_boundary_exception, 0
  ; "api:invalid_request", api_invalid_request_unknown_model, 2
  ; "api:not_found", api_not_found, 0
  ; "provider:not_found", provider_not_found, 0
  ; "api:auth_error", api_auth_error, 0
  ; "provider:authorization_error", provider_authorization_error, 0
  ; "api:attempt_rejected", api_attempt_rejected, 0
  ; "api:invalid_request_vendor_400", api_invalid_request_vendor_400, 0
  ; "api:turn_budget_timeout", api_turn_budget_timeout, 0
  ; "provider:parse_error", provider_parse_error, 0
  ; "provider:unknown_variant", provider_unknown_variant, 0
  ; "provider:rate_limit", provider_rate_limit, 0
  ; "provider:unavailable", provider_unavailable, 0
  ; "provider:server_error_transient", provider_server_error_transient, 0
  ; "provider:server_error_not_transient", provider_server_error_not_transient, 0
  ; "provider:terminal", provider_terminal, 0
  ; "provider:wire_malformed_payload", provider_wire_malformed_payload, 0
  ; "api:network_error", api_network_error, 0
  ; "api:payment_required", api_payment_required, 0
  ; "api:rate_limited", api_rate_limited, 0
  ; "api:server_error", api_server_error, 0
  ; "config:invalid", config_invalid, 0
  ; "config:missing_key", config_missing_key, 0
  ; "config:undeclared_key", config_undeclared_key, 0
  ; "projection:capacity_refusal", projection_capacity_refusal, 0
  ]

let test_census_report () =
  Printf.printf
    "\n%-34s %-9s %s\n"
    "error class"
    "rotates"
    "cycle FAILED 2026-08-11";
  Printf.printf "%s\n" (String.make 72 '-');
  let rotating, blocked =
    List.fold_left
      (fun (rotating, blocked) (label, error, count) ->
        let rotated = rotates error in
        Printf.printf
          "%-34s %-9s %d\n"
          label
          (if rotated then "yes" else "NO")
          count;
        if rotated
        then rotating + count, blocked
        else rotating, blocked + count)
      (0, 0)
      census_rows
  in
  Printf.printf "%s\n" (String.make 72 '-');
  Printf.printf
    "failures in a class that can fail over: %d\n\
     failures in a class that cannot:        %d\n\n"
    rotating
    blocked

(* Measured baseline. A row flipping here means the rotation chain changed:
   confirm the new value is intended before updating the expectation.

   Two properties of this baseline are worth naming, because neither is
   predictable from reading [lane_should_retry] alone:

   - Every [Internal] row is [false]. [core_error_to_runtime_outcome] returns
     [None] for [Internal _], so [lane_should_retry] short-circuits before any
     status is consulted. The official-client runtimes (Codex app-server,
     Claude Code, Antigravity) type provider- and transport-side failures at
     their boundary, so those failures do not reach this decision.

   - Quota rotates under either constructor that carries it: [Provider
     (HardQuota _)] and [Api (PaymentRequired _)] both move the lane to its
     next declared candidate. The 402 is read as a fact about the binding's
     account rather than as an HTTP retry code. *)
let expected_rotation =
  [ "provider:hard_quota", true
  ; "provider:network_error", true
  ; "internal:stream_disconnected", false
  ; "serialization:parse_error", false
  ; "internal:app_server_timeout", false
  ; "provider:reported_error", true
  ; "api:context_overflow", true
  ; "internal:remote_command_failed", false
  ; "internal:runtime_boundary_exception", false
  ; "api:invalid_request", true
  ; "api:not_found", true
  ; "provider:not_found", true
  ; "api:auth_error", true
  ; "provider:authorization_error", true
  ; "api:attempt_rejected", true
  ; "api:invalid_request_vendor_400", true
  ; "api:turn_budget_timeout", true
  ; "provider:parse_error", false
  ; "provider:unknown_variant", false
  ; "provider:rate_limit", true
  ; "provider:unavailable", true
  ; "provider:server_error_transient", true
  ; "provider:server_error_not_transient", true
  ; "provider:terminal", false
  ; "provider:wire_malformed_payload", true
  ; "api:network_error", true
  ; "api:payment_required", true
  ; "api:rate_limited", true
  ; "api:server_error", true
  ; "config:invalid", false
  ; "config:missing_key", true
  ; "config:undeclared_key", true
  ; "projection:capacity_refusal", true
  ]

let test_rotation_matches_baseline () =
  List.iter
    (fun (label, error, _count) ->
      let expected =
        match List.assoc_opt label expected_rotation with
        | Some expected -> expected
        | None -> Alcotest.failf "census row %S has no baseline entry" label
      in
      Alcotest.(check bool)
        (Printf.sprintf "%s rotates" label)
        expected
        (rotates error))
    census_rows

(* Every census row must carry a baseline entry and vice versa, so adding a row
   without a baseline (or leaving a stale baseline behind) fails instead of
   silently shrinking the census. *)
let test_census_and_baseline_agree_on_rows () =
  let census_labels =
    List.map (fun (label, _, _) -> label) census_rows |> List.sort compare
  in
  let baseline_labels =
    List.map fst expected_rotation |> List.sort compare
  in
  Alcotest.(check (list string))
    "census rows and baseline rows match"
    census_labels
    baseline_labels

(* The failure route and the walk read the same error, in two places. What
   the route says about the walk is one of three things. A retry class is
   observed on a candidate the walk moves past, and a rotate class below says
   a different runtime is tried in this turn: both claim the walk reaches the
   second candidate. A terminal route claims it stops. The other rotate
   classes make no claim this two-candidate walk can check: a resumable CLI
   session moves to a recovery lane rather than to the next declared
   candidate, filtered candidates and an exhausted runtime describe a whole
   walk rather than one failure, and the no-progress classes pass through the
   caller's accept-no-progress admission. The match is exhaustive so a new
   class does not compile until it takes a side. *)
type route_claim =
  | Walk_rotates
  | Walk_stops
  | No_claim_this_walk_checks

let route_claim = function
  | Keeper_runtime_failure_route.Retry_after_observed _ -> Walk_rotates
  | Keeper_runtime_failure_route.Rotate_now
      { rotate =
          ( Keeper_runtime_failure_route.Auth_failed
          | Keeper_runtime_failure_route.Authorization_refused
          | Keeper_runtime_failure_route.Model_unavailable
          | Keeper_runtime_failure_route.Refusal_body_not_received
          | Keeper_runtime_failure_route.Admission
          | Keeper_runtime_failure_route.Provider_reported_failure
          | Keeper_runtime_failure_route.Request_refused
          | Keeper_runtime_failure_route.Provider_wire_defect
          | Keeper_runtime_failure_route.Server_error_not_transient
          | Keeper_runtime_failure_route.Context_window_exceeded )
      } -> Walk_rotates
  | Keeper_runtime_failure_route.Rotate_now
      { rotate =
          ( Keeper_runtime_failure_route.Resumable_cli_session
          | Keeper_runtime_failure_route.Candidates_filtered
          | Keeper_runtime_failure_route.Runtime_exhausted
          | Keeper_runtime_failure_route.No_progress_empty
          | Keeper_runtime_failure_route.No_progress_thinking_only
          | Keeper_runtime_failure_route.No_progress_truncated )
      } -> No_claim_this_walk_checks
  | Keeper_runtime_failure_route.Wait_for_stated_release _ -> No_claim_this_walk_checks
  | Keeper_runtime_failure_route.Exhausted_visible_alive _ -> Walk_stops

(* The first of the two candidates fails, so the walk has another one. *)
let route_of error =
  Keeper_runtime_failure_route.route_of_error
    ~has_backup_candidates:true
    ~boundary:Keeper_runtime_failure_route.Agent_core_execution
    error

(* Rows where the walk and the route answer differently on purpose, with the
   reason. Empty since #38984: a context overflow used to be routed as a
   terminal fact about the turn's size while the walk still asked a later
   candidate whose window may be larger ([lane_should_retry]). The route now
   rotates on it too ([Context_window_exceeded]), so both overflow rows
   (api:context_overflow, projection:capacity_refusal) agree with the walk.
   A new entry needs a reason the two sides must disagree. *)
let walk_and_route_differ_on_purpose : (string * string) list = []

let test_walk_rotates_where_the_route_says_it_does () =
  (* Rows the check must cover on each side. Without them the loop below
     could pass by checking nothing. *)
  let claims_of label =
    match List.find_opt (fun (l, _, _) -> String.equal l label) census_rows with
    | Some (_, error, _) -> route_claim (route_of error)
    | None -> Alcotest.failf "census has no row %S" label
  in
  List.iter
    (fun label ->
      Alcotest.(check bool)
        (Printf.sprintf "%s is routed as a same-turn rotation" label)
        true
        (claims_of label = Walk_rotates))
    [ "api:auth_error"
    ; "provider:authorization_error"
    ; "api:not_found"
    ; "provider:not_found"
    ; "provider:reported_error"
    ; "api:invalid_request"
    ; "api:invalid_request_vendor_400"
    ; "provider:wire_malformed_payload"
    ; "provider:server_error_not_transient"
    ];
  List.iter
    (fun label ->
      Alcotest.(check bool)
        (Printf.sprintf "%s is routed as a stop" label)
        true
        (claims_of label = Walk_stops))
    [ "provider:terminal"
    ; "provider:parse_error"
    ; "config:invalid"
    ; "internal:runtime_boundary_exception"
    ];
  (* Every named difference names a census row, and that row's route makes a
     claim the walk can be compared with; otherwise the entry excuses
     nothing and stays in the list unnoticed. *)
  List.iter
    (fun (label, _reason) ->
      Alcotest.(check bool)
        (Printf.sprintf "%s names a census row" label)
        true
        (List.exists (fun (l, _, _) -> String.equal l label) census_rows);
      Alcotest.(check bool)
        (Printf.sprintf "%s routes to a class the walk can be compared with" label)
        true
        (claims_of label <> No_claim_this_walk_checks))
    walk_and_route_differ_on_purpose;
  List.iter
    (fun (label, error, _count) ->
      let walked = rotates error in
      let claim = route_claim (route_of error) in
      match List.assoc_opt label walk_and_route_differ_on_purpose with
      | Some reason ->
        (* A named difference that no longer differs is removed from the
           list rather than left to excuse a future one. *)
        let agrees =
          match claim with
          | Walk_rotates -> walked
          | Walk_stops -> not walked
          | No_claim_this_walk_checks ->
            Alcotest.failf "%s has no claim to differ from" label
        in
        Alcotest.(check bool)
          (Printf.sprintf "%s still differs on purpose (%s)" label reason)
          false
          agrees
      | None ->
        (match claim with
         | Walk_rotates ->
           Alcotest.(check bool)
             (Printf.sprintf "%s: the route rotates, so the walk reaches the second candidate" label)
             true
             walked
         | Walk_stops ->
           Alcotest.(check bool)
             (Printf.sprintf "%s: the route stops, so the walk stays on the first candidate" label)
             false
             walked
         | No_claim_this_walk_checks ->
           Alcotest.failf
             "%s routes to a class this walk cannot check; name it in \
              walk_and_route_differ_on_purpose with its reason"
             label))
    census_rows

let test_a_missing_key_is_passed_over_before_the_call () =
  Alcotest.(check bool)
    "a key the environment does not have leaves the turn to the next candidate"
    true
    (rotates ~dispatch:Masc.Keeper_attempt_dispatch.Rejected_before_dispatch config_missing_key)

let test_request_refusal_preserves_retry_authority () =
  let refusal = Agent_core.Error.Api
      (Agent_core.Retry.classify_error ~retry_after_header:None ~status:400
        ~body:{|{"error":"The prompt is too long: 1054907, model maximum context length: 1048576 (ref: measured-refusal)"}|}) in
  (match refusal with
   | Agent_core.Error.Api (Agent_core.Retry.InvalidRequest
       {reason=Agent_core.Retry.Unknown_invalid_request; _}) -> ()
   | _ -> Alcotest.fail "provider prose was reclassified as capacity");
  List.iter (fun (label, allow_retry, effect_disposition, expected) ->
    let attempts = ref [] in
    let result = Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"request-refusal" ~runtime_id_of:Fun.id
      ~allow_retry:(fun ~runtime_id:_ ~attempt:_ _ -> allow_retry)
      ~emit_runtime_manifest:emit_manifest_ignored
      ~run_attempt:(fun ~idx:_ ~runtime_id candidate ->
        attempts := !attempts @ [runtime_id];
        ( (if candidate = first_candidate then Error refusal else Ok runtime_id)
        , None, effect_disposition, Masc.Keeper_attempt_dispatch.Dispatched ))
      [first_candidate; second_candidate] in
    Alcotest.(check int) (label ^ " candidate attempts") expected (List.length !attempts);
    Alcotest.(check bool) (label ^ " served by next candidate") (expected = 2)
      (result = Ok second_candidate))
    [ "safe refusal", true, Masc.Keeper_provider_attempt_effect.No_effect_observed, 2
    ; "caller forbids retry", false, Masc.Keeper_provider_attempt_effect.No_effect_observed, 1
    ; "effect already attempted", true, Masc.Keeper_provider_attempt_effect.Effect_attempted, 1
    ; "effect unknown", true, Masc.Keeper_provider_attempt_effect.Observation_unavailable, 1 ];
  let attempts = ref 0 in
  let result = Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
    ~runtime_id:"all-refused" ~runtime_id_of:Fun.id
    ~emit_runtime_manifest:emit_manifest_ignored
    ~run_attempt:(fun ~idx:_ ~runtime_id:_ _ ->
      incr attempts;
      (Error refusal, None, Masc.Keeper_provider_attempt_effect.No_effect_observed,
       Masc.Keeper_attempt_dispatch.Dispatched))
    [first_candidate; second_candidate] in
  Alcotest.(check int) "each declared candidate is tried once" 2 !attempts;
  Alcotest.(check bool) "last refusal keeps its original typed cause" true
    (result = Error refusal)

let () =
  Alcotest.run
    "keeper_rotation_eligibility_census"
    [ ( "census"
      , [ Alcotest.test_case "request refusal respects effect and caller authority" `Quick
            test_request_refusal_preserves_retry_authority
        ; Alcotest.test_case "a missing key is passed over before the call" `Quick
            test_a_missing_key_is_passed_over_before_the_call
        ; Alcotest.test_case "report" `Quick test_census_report
        ; Alcotest.test_case
            "rows match baseline"
            `Quick
            test_census_and_baseline_agree_on_rows
        ; Alcotest.test_case
            "rotation matches measured baseline"
            `Quick
            test_rotation_matches_baseline
        ; Alcotest.test_case
            "the walk rotates exactly where the failure route says it does"
            `Quick
            test_walk_rotates_where_the_route_says_it_does
        ] )
    ]

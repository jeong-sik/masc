open Alcotest
open Llm_provider
open Test_exact_output_flow_fixture

module EO = Agent_core.Exact_output

let tool_response =
  {|{"id":"resp-tool","model":"flow","choices":[{"index":0,"message":{"role":"assistant","content":null,"tool_calls":[{"id":"call-1","type":"function","function":{"name":"forbidden","arguments":"{}"}}]},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":1,"completion_tokens":1,"total_tokens":2}}|}
;;

let assert_typed_capacity_refusal_advances_once
      ?first_response_headers
      ~refused_kind
      ~label
      ~first_response
      ~assert_cause
      ()
  =
  let refused_id = label ^ "-refused" in
  let successor_id = label ^ "-successor" in
  let ( (result, replay, advances, evidence, observed_advance, initial_snapshot, dispatches_before_replay)
      , posts )
    =
    with_server
      ?first_response_headers
      ~first_response
      ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~kind:refused_kind ~id:refused_id ~base_url ~native:true ~json:true ()
      ; catalog_entry ~id:successor_id ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    let flow = start_flow (frozen_flow snapshot [ refused_id; successor_id ]) in
    let advances = ref 0 in
    let observed_advance = ref None in
    let initial_snapshot = ref None in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun candidate ->
          if String.equal (candidate_id candidate) refused_id then
            initial_snapshot := Some ((attempt_for (EO.flow_attempt_evidence flow) refused_id).receipt);
          Ok ())
        ~before_advance:(fun ~failed ~next ->
          let failed_candidate, failure = flow_execution_failure failed in
          observed_advance
          := Some
               ( candidate_id failed_candidate
               , next.identity.candidate_id
               , failure.EO.cause
               , EO.receipt_phase failure.receipt
               , EO.receipt_dispatch_count failure.receipt );
          incr advances;
          Ok ())
        flow
    in
    let evidence = EO.flow_attempt_evidence flow in
    let dispatches_before_replay =
      List.fold_left
        (fun total (attempt : EO.flow_attempt_snapshot) ->
           total + EO.generation_receipt_snapshot_dispatch_count attempt.receipt)
        0
        evidence.attempts
    in
    ( result
    , execute_ok ~net ~clock flow
    , !advances
    , evidence
    , !observed_advance
    , !initial_snapshot
    , dispatches_before_replay )
  in
  (match observed_advance with
   | Some (failed, next, cause, phase, dispatch_count) ->
     check string (label ^ " typed capacity failure candidate") refused_id failed;
     check string (label ^ " typed capacity predetermined successor") successor_id next;
     assert_cause cause;
     check
       bool
       (label ^ " typed capacity refusal records response receipt")
       true
       (phase = EO.Response_received);
     check int (label ^ " typed capacity refusal records one dispatch") 1 dispatch_count
   | None -> fail (label ^ " capacity refusal did not request advance"));
  check int (label ^ " flow performs two total POSTs") 2 posts;
  check int (label ^ " typed capacity requests one successor advance") 1 advances;
  check
    int
    (label ^ " typed capacity retains one advance receipt")
    1
    (List.length evidence.advances);
  check
    int
    (label ^ " typed capacity retains two attempts")
    2
    (List.length evidence.attempts);
  let refused_attempt = attempt_for evidence refused_id in
  check
    int
    (refused_id ^ " dispatch count")
    1
    (EO.generation_receipt_snapshot_dispatch_count refused_attempt.receipt);
  check
    (option int)
    (refused_id ^ " actual HTTP status")
    (Some (Cohttp.Code.code_of_status (fst first_response)))
    (EO.generation_receipt_snapshot_http_status refused_attempt.receipt);
  (match initial_snapshot with
   | Some snapshot ->
     check (option int) (refused_id ^ " earlier snapshot remains without headers") None
       (EO.generation_receipt_snapshot_http_status snapshot)
   | None -> fail (label ^ " did not publish its initial snapshot"));
  let successor_attempt = attempt_for evidence successor_id in
  check
    int
    (successor_id ^ " dispatch count")
    1
    (EO.generation_receipt_snapshot_dispatch_count successor_attempt.receipt);
  check
    (option int)
    (successor_id ^ " actual HTTP status")
    (Some 200)
    (EO.generation_receipt_snapshot_http_status successor_attempt.receipt);
  check int (label ^ " replay adds zero POSTs") 0 (posts - dispatches_before_replay);
  (match replay with
   | Error (EO.Flow_attempt_already_started _) -> ()
   | Ok _ | Error _ -> fail (label ^ " capacity flow replay dispatched again"));
  match result with
  | Ok success ->
    check
      string
      (label ^ " typed capacity successor succeeds")
      successor_id
      (candidate_id (EO.flow_success_candidate success))
  | Error _ -> fail (label ^ " typed capacity refusal did not advance")
;;

(* A 409 is not a 400 or 422 refusal of the request: the flow names it
   [Unclassified_status] and treats it as it treats [Invalid_request]. *)
let test_unclassified_status_advances_under_its_own_name () =
  let (result, advances), posts =
    with_server ~status:`Conflict ~response:{|{"error":"conflict"}|}
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"status-409-a" ~base_url ~native:true ~json:true ()
      ; catalog_entry ~id:"status-409-b" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    let advances = ref 0 in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun _ -> Ok ())
        ~before_advance:(fun ~failed:_ ~next:_ ->
          incr advances;
          Ok ())
        (start_flow (frozen_flow snapshot [ "status-409-a"; "status-409-b" ]))
    in
    result, !advances
  in
  check int "HTTP 409 dispatches twice" 2 posts;
  check int "HTTP 409 advances once" 1 advances;
  match result with
  | Ok _ -> fail "HTTP 409 was answered"
  | Error (EO.Flow_exact_execution_failed failure) ->
    check
      bool
      "HTTP 409 is an unclassified status, not an invalid request"
      true
      (failure.cause.cause
       = EO.Provider_response_refused
           { http_status = 409; refusal = EO.Unclassified_status; retry_after_s = None });
    check
      bool
      "HTTP 409 is not a binding at rest"
      true
      (EO.flow_execution_binding_standing (EO.Flow_exact_execution_failed failure)
       = EO.Not_every_binding_resting)
  | Error _ -> fail "HTTP 409 did not end as an execution failure"
;;

let test_context_window_400_prose_advances_to_successor () =
  let response =
    {|{"error":"The prompt is too long: 1400014, model maximum context length: 1048576 (ref: 8519ccf3-5d45-4686-9ac1-64d159f75ec1)"}|}
  in
  let (result, advances), posts =
    with_server ~status:`Bad_request ~response
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"context-prose-a" ~base_url ~native:true ~json:true ()
      ; catalog_entry ~id:"context-prose-b" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    let advances = ref 0 in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun _ -> Ok ())
        ~before_advance:(fun ~failed:_ ~next:_ ->
          incr advances;
          Ok ())
        (start_flow (frozen_flow snapshot [ "context-prose-a"; "context-prose-b" ]))
    in
    result, !advances
  in
  check int "HTTP 400 prose dispatches twice" 2 posts;
  check int "HTTP 400 prose requests advance" 1 advances;
  match result with
  | Ok _ -> ()
  | Error (EO.Flow_exact_execution_failed failure) ->
    check
      bool
      "HTTP 400 prose advances as an un-attributed refusal"
      true
      (failure.cause.cause
       = EO.Provider_response_refused
           { http_status = 400; refusal = EO.Invalid_request; retry_after_s = None });
    check
      bool
      "HTTP 400 prose is an advanceable terminal"
      true
      (EO.flow_execution_terminal_kind (EO.Flow_exact_execution_failed failure)
       = EO.Advanceable_candidates_exhausted);
    (* A successor may take it, but the refusal may be about this input, so
       it is not a binding at rest. *)
    check
      bool
      "HTTP 400 prose is not a binding at rest"
      true
      (EO.flow_execution_binding_standing (EO.Flow_exact_execution_failed failure)
       = EO.Not_every_binding_resting)
  | Error _ -> fail "HTTP 400 prose did not advance"
;;

(* Every candidate refused with 429: each binding's quota is spent and none
   refused the input, so the same input can be served once one frees. *)
let test_every_candidate_rate_limited_is_every_binding_resting () =
  let response = {|{"error":{"code":"1302","message":"Rate limit reached for requests"}}|} in
  let result, posts =
    with_server ~status:(Cohttp.Code.status_of_code 429) ~response
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"resting-a" ~base_url ~native:true ~json:true ()
      ; catalog_entry ~id:"resting-b" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    execute_with_accepting_test_validator
      ~clock
      ~net
      ~on_measurement_terminal:(fun _ -> Ok ())
      ~before_measurement_dispatch:(fun _ -> Ok ())
      ~before_dispatch:(fun _ -> Ok ())
      ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
      (start_flow (frozen_flow snapshot [ "resting-a"; "resting-b" ]))
  in
  check int "both rate-limited candidates were dispatched" 2 posts;
  match result with
  | Error (EO.Flow_exact_execution_failed failure) ->
    check
      bool
      "every visited binding is at rest"
      true
      (EO.flow_execution_binding_standing (EO.Flow_exact_execution_failed failure)
       = EO.Every_binding_resting)
  | Ok _ -> fail "a rate-limited lane produced an answer"
  | Error _ -> fail "a rate-limited lane did not end on its last candidate's refusal"
;;

let test_every_candidate_server_error_is_every_binding_resting () =
  let response = {|{"error":{"message":"Provider returned error","code":503}}|} in
  let result, posts =
    with_server ~status:(Cohttp.Code.status_of_code 503) ~response
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"outage-a" ~base_url ~native:true ~json:true ()
      ; catalog_entry ~id:"outage-b" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    execute_with_accepting_test_validator
      ~clock
      ~net
      ~on_measurement_terminal:(fun _ -> Ok ())
      ~before_measurement_dispatch:(fun _ -> Ok ())
      ~before_dispatch:(fun _ -> Ok ())
      ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
      (start_flow (frozen_flow snapshot [ "outage-a"; "outage-b" ]))
  in
  check int "both 503 candidates were dispatched" 2 posts;
  match result with
  | Error (EO.Flow_exact_execution_failed failure) ->
    check
      bool
      "upstream 503 across every visited binding is at rest"
      true
      (EO.flow_execution_binding_standing (EO.Flow_exact_execution_failed failure)
       = EO.Every_binding_resting)
  | Ok _ -> fail "a 503 lane produced an answer"
  | Error _ -> fail "a 503 lane did not end on its last candidate's refusal"
;;

(* A connection to a port nothing listens on is refused before any byte of the
   request is written, so it is [Connect_failed] (RFC #52028 §2.3). No provider
   read the input, so the input cannot be the reason, and the lane waits for
   the network instead of quarantining. Live, a
   DNS outage quarantined 1,154 Board attention candidates this way. *)
let test_network_failure_before_dispatch_is_every_binding_resting () =
  let result, posts =
    with_server ~response:"unused"
    @@ fun ~sw:_ ~net ~clock ~base_url:_ ->
    with_catalog
      [ catalog_entry ~id:"unreachable-a" ~base_url:"http://127.0.0.1:1" ~native:true ~json:true ()
      ; catalog_entry ~id:"unreachable-b" ~base_url:"http://127.0.0.1:1" ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    execute_with_accepting_test_validator
      ~clock
      ~net
      ~on_measurement_terminal:(fun _ -> Ok ())
      ~before_measurement_dispatch:(fun _ -> Ok ())
      ~before_dispatch:(fun _ -> Ok ())
      ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
      (start_flow (frozen_flow snapshot [ "unreachable-a"; "unreachable-b" ]))
  in
  check int "nothing reached the fixture server" 0 posts;
  match result with
  | Error (EO.Flow_exact_execution_failed failure) ->
    (match failure.cause.cause with
     | EO.Completion_failed
         { error = Http_error.Connect_failed _ | Http_error.TimeoutError _
         ; dispatch = EO.No_generation_dispatch
         } -> ()
     | other ->
       failf
         "a refused connection was not a connect failure before dispatch: %s"
         (EO.execution_error_cause_to_string other));
    let refused_attempt = attempt_for failure.evidence "unreachable-b" in
    check
      (option int)
      "a connection failure has no captured HTTP status"
      None
      (EO.generation_receipt_snapshot_http_status refused_attempt.receipt);
    check
      bool
      "every visited binding is at rest"
      true
      (EO.flow_execution_binding_standing (EO.Flow_exact_execution_failed failure)
       = EO.Every_binding_resting)
  | Ok _ -> fail "an unreachable lane produced an answer"
  | Error _ -> fail "an unreachable lane did not end on its last candidate's failure"
;;

(* The server reads the whole request and drops the connection. The request was
   dispatched, so the provider may have acted on it: the failure is not a
   binding at rest. *)
let test_dropped_connection_after_dispatch_is_not_a_binding_at_rest () =
  let result, posts =
    with_server ~abort_completion:true ~response:"unused"
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"dropped-a" ~base_url ~native:true ~json:true ()
      ; catalog_entry ~id:"dropped-b" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    execute_with_accepting_test_validator
      ~clock
      ~net
      ~on_measurement_terminal:(fun _ -> Ok ())
      ~before_measurement_dispatch:(fun _ -> Ok ())
      ~before_dispatch:(fun _ -> Ok ())
      ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
      (start_flow (frozen_flow snapshot [ "dropped-a"; "dropped-b" ]))
  in
  check int "both candidates were dispatched" 2 posts;
  match result with
  | Error (EO.Flow_exact_execution_failed failure) ->
    (match failure.cause.cause with
     | EO.Completion_failed { error = _; dispatch = EO.Generation_dispatch_started } -> ()
     | other ->
       failf
         "a dropped connection was not a completion failure after dispatch: %s"
         (EO.execution_error_cause_to_string other));
    let dropped_attempt = attempt_for failure.evidence "dropped-b" in
    check bool "the dropped attempt was dispatched" true
      (EO.generation_receipt_snapshot_generation_dispatched dropped_attempt.receipt);
    check (option int) "a dispatch can lack response headers" None
      (EO.generation_receipt_snapshot_http_status dropped_attempt.receipt);
    check
      bool
      "a dropped connection after dispatch is not rest"
      true
      (EO.flow_execution_binding_standing (EO.Flow_exact_execution_failed failure)
       = EO.Not_every_binding_resting)
  | Ok _ -> fail "a dropped connection produced an answer"
  | Error _ -> fail "a dropped connection did not end on its last candidate's failure"
;;

(* The first slot is refused before dispatch because this input cannot be
   shown to fit it, and the next has spent its account's quota. The size
   refusal is about the input, so the flow does not rest even though the
   last refusal does. Of the rejections before dispatch only a pass-over for
   full seats rests. *)
let test_an_input_size_refusal_then_a_spent_quota_is_not_every_binding_resting () =
  let (result, advance_failures), posts =
    with_server ~status:(Cohttp.Code.status_of_code 429) ~response:spent_quota_429_body
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~id:"size-refused"
          ~base_url
          ~native:true
          ~json:true
          ~serving_constraint:true
          ()
      ; catalog_entry ~id:"quota-spent" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    let advance_failures = ref [] in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun _ -> Ok ())
        ~before_advance:(fun ~failed ~next:_ ->
          advance_failures := failed :: !advance_failures;
          Ok ())
        (start_flow (frozen_flow snapshot [ "size-refused"; "quota-spent" ]))
    in
    result, List.rev !advance_failures
  in
  check int "only the quota-spent candidate was dispatched" 1 posts;
  (match advance_failures with
   | [ EO.Flow_candidate_rejected rejection ] ->
     (match EO.candidate_rejection_disposition rejection with
      | EO.Input_capacity _ -> ()
      | _ -> fail "the first candidate was not refused for the input's size")
   | _ -> fail "the size refusal must be passed as one rejection before dispatch");
  match result with
  | Error (EO.Flow_exact_execution_failed failure) ->
    check_hard_quota_cause "the spent quota" failure.cause.cause;
    check
      bool
      "an input size refusal keeps the flow from resting"
      true
      (EO.flow_execution_binding_standing (EO.Flow_exact_execution_failed failure)
       = EO.Not_every_binding_resting)
  | Ok _ -> fail "a spent quota produced an answer"
  | Error _ -> fail "a size-then-quota walk did not end on its last candidate's refusal"
;;

let test_serialized_request_413_refusal_advances_once_to_successor () =
  assert_typed_capacity_refusal_advances_once
    ~refused_kind:"openai_compat"
    ~label:"serialized-request"
    ~first_response:
      (Cohttp.Code.status_of_code 413, {|{"error":"request body too large"}|})
    ~assert_cause:(function
      | EO.Provider_response_refused
          { http_status = 413; refusal = EO.Request_body_refused; _ } -> ()
      | _ -> fail "HTTP 413 lost its typed serialized-request cause")
    ()
;;

(* A 429 says the binding's quota is spent, not that the request is bad. Before
   the refusal kind survived classification it arrived as [Completion_failed],
   which the advance table reads as terminal: the lane stopped on its first
   candidate and the keeper reported "completion failed" with no status. *)
let test_rate_limited_429_refusal_advances_once_to_successor () =
  assert_typed_capacity_refusal_advances_once
    ~refused_kind:"openai_compat"
    ~label:"rate-limited"
    ~first_response:
      ( Cohttp.Code.status_of_code 429
      , {|{"error":{"code":"1302","message":"Rate limit reached for requests"}}|} )
    ~assert_cause:(function
      | EO.Provider_response_refused { http_status = 429; refusal = EO.Rate_limited; _ } ->
        ()
      | _ -> fail "HTTP 429 lost its typed rate-limit cause")
    ()
;;

(* The provider's own wait survives the collapsed refusal, so a caller that
   keeps per-binding rate-limit evidence rests the binding for as long as the
   provider asked instead of inventing a time. *)
let test_rate_limited_429_keeps_retry_after () =
  assert_typed_capacity_refusal_advances_once
    ~first_response_headers:[ "retry-after", "30" ]
    ~refused_kind:"openai_compat"
    ~label:"rate-limited-retry-after"
    ~first_response:
      ( Cohttp.Code.status_of_code 429
      , {|{"error":{"code":"1302","message":"Rate limit reached for requests"}}|} )
    ~assert_cause:(function
      | EO.Provider_response_refused
          { http_status = 429; refusal = EO.Rate_limited; retry_after_s = Some 30.0 } -> ()
      | _ -> fail "HTTP 429 lost the provider's Retry-After")
    ()
;;

(* A 402 says the binding's account cannot pay, not that the request is bad.
   Like a 429 it refused before any generation, and the successor carries its
   own account, so the lane walks it instead of ending on the first candidate —
   this is the promotion that lets a lane whose last HTTP slot is out of paid
   quota reach its CLI tail. *)
let test_payment_required_402_refusal_advances_once_to_successor () =
  assert_typed_capacity_refusal_advances_once
    ~refused_kind:"openai_compat"
    ~label:"payment-required"
    ~first_response:
      ( Cohttp.Code.status_of_code 402
      , {|{"error":{"message":"Insufficient Balance"}}|} )
    ~assert_cause:(function
      | EO.Provider_response_refused
          { http_status = 402; refusal = EO.Payment_required; retry_after_s = None } -> ()
      | _ -> fail "HTTP 402 lost its typed payment-required cause")
    ()
;;

(* The account reset accompanies the actual 402 response. It must reach the
   advance callback without being discarded by the collapsed PaymentRequired
   classification; a JSON-body hint has the existing priority over a header. *)
let test_payment_required_402_keeps_retry_after_body_header_priority () =
  List.iter
    (fun (label, headers, body, expected) ->
       assert_typed_capacity_refusal_advances_once
         ~first_response_headers:headers
         ~refused_kind:"openai_compat"
         ~label
         ~first_response:(Cohttp.Code.status_of_code 402, body)
         ~assert_cause:(function
           | EO.Provider_response_refused
               { http_status; refusal; retry_after_s } ->
             check int (label ^ " keeps the HTTP status") 402 http_status;
             check bool (label ^ " keeps the typed payment refusal") true
               (refusal = EO.Payment_required);
             check (option (float 0.0)) (label ^ " preserves the actual account reset")
               expected retry_after_s
           | EO.Completion_failed _ | EO.Response_body_deadline_exceeded | EO.Provider_context_overflow _
           | EO.Output_limit_reached | EO.Window_reached _ | EO.Incomplete_output _
           | EO.Missing_output | EO.Ambiguous_output _ | EO.Unexpected_output_content
           | EO.Invalid_json_output ->
             fail "HTTP 402 lost its typed payment-required cause")
         ())
    [ ( "payment-body-hint", [], {|{"error":{"retry_after":90}}|}, Some 90.0 )
    ; ( "payment-header-hint", ["retry-after", "30"],
        {|{"error":{"message":"Insufficient Balance"}}|}, Some 30.0 )
    ; ( "payment-body-over-header", ["retry-after", "30"],
        {|{"error":{"retry_after":90}}|}, Some 90.0 )
    ]
;;

let test_server_refusal_advances_once_to_successor status =
  assert_typed_capacity_refusal_advances_once
    ~refused_kind:"openai_compat"
    ~label:(Printf.sprintf "server-refusal-%d" status)
    ~first_response:(Cohttp.Code.status_of_code status, {|{"error":"unavailable"}|})
    ~assert_cause:(function
      | EO.Provider_response_refused { http_status; refusal; _ }
        when http_status = status
             && refusal = (if status = 529 then EO.Overloaded else EO.Server_error) -> ()
      | _ -> fail "HTTP server refusal lost its typed cause")
    ()
;;

(* A provider that refuses the input as larger than its window refused it
   before generating, and the successor carries its own window. GLM names the
   refusal in its body (code 1261); the glm response codec turns it into the
   typed [Context_overflow] this advance reads. *)
let test_context_overflow_refusal_advances_once_to_successor () =
  assert_typed_capacity_refusal_advances_once
    ~refused_kind:"glm"
    ~label:"context-overflow"
    ~first_response:
      ( Cohttp.Code.status_of_code 400
      , {|{"error":{"code":"1261","message":"Prompt exceeds max length"}}|} )
    ~assert_cause:(function
      | EO.Provider_context_overflow
          { http_status = Some 400; dispatch = EO.Generation_dispatch_started; _ } -> ()
      | _ -> fail "a GLM window refusal lost its typed context-overflow cause")
    ()
;;

(* GLM sends a spent quota as a 429 whose body names the quota code (1308:
   the 5-hour usage limit). The sync and stream seams read it as [Hard_quota]
   (#38742); this path read only the window code, so the same body was a rate
   limit here. On main the cause is [Provider_response_refused {429;
   Rate_limited}] and the assertion below fails. *)
let test_glm_quota_code_is_a_hard_quota_that_advances_once () =
  assert_typed_capacity_refusal_advances_once
    ~refused_kind:"glm"
    ~label:"glm-quota"
    ~first_response:
      ( Cohttp.Code.status_of_code 429
      , {|{"error":{"code":"1308","message":"Usage limit reached for 5 hour. Your limit will reset at 2026-09-26 18:00:00"}}|}
      )
    ~assert_cause:(function
      | EO.Completion_failed
          { error =
              Http_error.ProviderFailure
                { kind = Http_error.Hard_quota { retry_after = None }; _ }
          ; _
          } -> ()
      | _ -> fail "a GLM quota code lost its typed hard-quota cause")
    ()
;;

(* A GLM rate-limit code at the same status stays a rate limit: only the
   quota and window codes are promoted. *)
let test_glm_rate_limit_code_stays_a_rate_limit () =
  assert_typed_capacity_refusal_advances_once
    ~refused_kind:"glm"
    ~label:"glm-rate-limit"
    ~first_response:
      ( Cohttp.Code.status_of_code 429
      , {|{"error":{"code":"1302","message":"Rate limit reached for requests"}}|} )
    ~assert_cause:(function
      | EO.Provider_response_refused { http_status = 429; refusal = EO.Rate_limited; _ } ->
        ()
      | _ -> fail "a GLM rate-limit code lost its typed rate-limit cause")
    ()
;;

(* An answer the provider stopped at its window spent a generation on an
   input that fit. It is its own cause, not a refusal of the input, whether it
   is empty or carries text. *)
let test_window_stopped_answer_advances_once_to_successor ~content () =
  assert_typed_capacity_refusal_advances_once
    ~refused_kind:"openai_compat"
    ~label:("window-stopped-" ^ if String.equal content "" then "empty" else "text")
    ~first_response:
      ( Cohttp.Code.status_of_code 200
      , Printf.sprintf
          {|{"id":"resp-window","model":"flow","choices":[{"index":0,"message":{"role":"assistant","content":"%s"},"finish_reason":"model_context_window_exceeded"}],"usage":{"prompt_tokens":1,"completion_tokens":1,"total_tokens":2}}|}
          content )
    ~assert_cause:(fun cause ->
      match String.equal content "", cause with
      | true, EO.Window_reached { output = EO.No_output }
      | false, EO.Window_reached { output = EO.Partial_output } -> ()
      | _, _ ->
        fail
          (Printf.sprintf
             "an answer stopped at the window read as %s"
             (EO.execution_error_cause_to_string cause)))
    ()
;;

(* The Anthropic codec keeps an empty answer and lets normalization read it.
   An answer stopped at the window with no content block is the empty answer
   there too, so it is [No_output] as on the OpenAI-compatible path. *)
let test_anthropic_window_stopped_answer_reads_its_content ~content () =
  assert_typed_capacity_refusal_advances_once
    ~refused_kind:"anthropic"
    ~label:("anthropic-window-stopped-" ^ if String.equal content "[]" then "empty" else "text")
    ~first_response:
      ( Cohttp.Code.status_of_code 200
      , Printf.sprintf
          {|{"id":"msg-window","type":"message","role":"assistant","model":"flow","content":%s,"stop_reason":"model_context_window_exceeded","usage":{"input_tokens":1,"output_tokens":1}}|}
          content )
    ~assert_cause:(fun cause ->
      match String.equal content "[]", cause with
      | true, EO.Window_reached { output = EO.No_output }
      | false, EO.Window_reached { output = EO.Partial_output } -> ()
      | _, _ ->
        fail
          (Printf.sprintf
             "an Anthropic answer stopped at the window read as %s"
             (EO.execution_error_cause_to_string cause)))
    ()
;;

(* An answer the provider cut at its output limit (finish_reason "length")
   advances once to the declared successor with its own typed cause, whether
   the cut answer carries JSON text or is empty. *)
let test_output_limit_advances_once_to_successor ~content () =
  assert_typed_capacity_refusal_advances_once
    ~refused_kind:"openai_compat"
    ~label:("output-limit-" ^ if String.equal content "" then "empty" else "text")
    ~first_response:
      ( Cohttp.Code.status_of_code 200
      , Printf.sprintf
          {|{"id":"resp-limit","model":"flow","choices":[{"index":0,"message":{"role":"assistant","content":"%s"},"finish_reason":"length"}],"usage":{"prompt_tokens":1,"completion_tokens":1,"total_tokens":2}}|}
          content )
    ~assert_cause:(function
      | EO.Output_limit_reached -> ()
      | _ -> fail "an output-limited answer lost its output-limit cause")
    ()
;;

(* Which of its own deadlines the first candidate misses: the header deadline
   ([connect_timeout_s]) or the total deadline ([body_timeout_s]), which ends
   a request with no headers when it is the earlier one. *)
type sent_deadline =
  | Header_deadline
  | Total_deadline

(* A sent request that gets no answer within its binding's deadline advances to
   the declared successor, which carries its own deadline. The server answers
   every POST after a delay; only the first candidate's deadline is shorter
   than that delay, and loopback connects well inside it, so the deadline
   falls after dispatch. *)
let test_sent_timeout_advances_once_to_successor deadline () =
  let timed_out_id = "sent-timeout-first" in
  let successor_id = "sent-timeout-successor" in
  let (result, advances, observed_advance), posts =
    with_server
      ~response_delay_s:1.5
      ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ (match deadline with
         | Header_deadline ->
           catalog_entry
             ~connect_timeout_s:(Some 0.5)
             ~id:timed_out_id
             ~base_url
             ~native:true
             ~json:true
             ()
         | Total_deadline ->
           catalog_entry
             ~body_timeout_s:(Some 0.5)
             ~id:timed_out_id
             ~base_url
             ~native:true
             ~json:true
             ())
      ; catalog_entry ~id:successor_id ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    let flow = start_flow (frozen_flow snapshot [ timed_out_id; successor_id ]) in
    let advances = ref 0 in
    let observed_advance = ref None in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun _ -> Ok ())
        ~before_advance:(fun ~failed ~next ->
          let failed_candidate, failure = flow_execution_failure failed in
          observed_advance
          := Some
               ( candidate_id failed_candidate
               , next.identity.candidate_id
               , failure.EO.cause
               , EO.receipt_phase failure.receipt
               , EO.receipt_dispatch_count failure.receipt );
          incr advances;
          Ok ())
        flow
    in
    result, !advances, !observed_advance
  in
  (match observed_advance with
   | Some (failed, next, cause, phase, dispatch_count) ->
     check string "the timed-out candidate" timed_out_id failed;
     check string "the declared successor" successor_id next;
     (match deadline, cause with
      | ( Header_deadline
        , EO.Completion_failed
            { error = Http_error.TimeoutError { phase = Http_error.Http_operation; _ }
            ; _
            } )
      | ( Total_deadline
        , EO.Completion_failed
            { error = Http_error.TimeoutError { phase = Http_error.Wall_clock; _ }; _ } )
        -> ()
      | (Header_deadline | Total_deadline), _ ->
        fail "the first candidate did not end on its sent-request deadline");
     check bool "the timed-out request was dispatched" true (phase = EO.Dispatch_started);
     check int "the timed-out candidate records one dispatch" 1 dispatch_count
   | None -> fail "a sent-request timeout did not request an advance");
  check int "one advance to the successor" 1 advances;
  check int "both candidates reach the server" 2 posts;
  match result with
  | Ok success ->
    check
      string
      "the successor answers"
      successor_id
      (candidate_id (EO.flow_success_candidate success))
  | Error _ -> fail "the flow ended on the first candidate's deadline"
;;

let test_body_deadline_advances_after_settlement ~http_status ~settle () =
  let first_id = "body-deadline" in
  let next_id = "body-deadline-successor" in
  let (result, replay, observed_failure, validated_ids, evidence), posts =
    with_server
      ~first_stalled_response:(Cohttp.Code.status_of_code http_status, {|{"choices":[|})
      ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~body_timeout_s:(Some 1.0) ~id:first_id ~base_url ~native:true ~json:true ()
      ; catalog_entry ~id:next_id ~base_url ~native:true ~json:true () ]
    @@ fun snapshot ->
    let flow = start_flow (frozen_flow snapshot [first_id; next_id]) in
    let observed_failure = ref None in
    let validated_ids = ref [] in
    let result = execute_with_validator ~net ~clock
      ~before_advance:(fun ~failed ~next ->
        let failed_candidate, failure = flow_execution_failure failed in
        check string "settlement is for the timed-out candidate" first_id
          (candidate_id failed_candidate);
        check string "settlement names the configured successor" next_id
          next.identity.candidate_id;
        observed_failure := Some failure;
        if settle then Ok () else Error "durable release failed")
      ~validate:(fun success ->
        let id = candidate_id (EO.flow_success_candidate success) in
        validated_ids := id :: !validated_ids;
        EO.Accept id)
      flow in
    result, execute_ok ~net ~clock flow, !observed_failure, !validated_ids,
    EO.flow_attempt_evidence flow
  in
  (match observed_failure with
   | Some failure ->
     check bool "deadline cause is preserved" true
       (failure.EO.cause = EO.Response_body_deadline_exceeded);
     check bool "received headers remain evidence" true
       (EO.receipt_phase failure.receipt = EO.Response_received);
     check (option int) "received successful HTTP status is retained" (Some http_status)
       (EO.receipt_http_status failure.receipt);
     check int "timed-out request keeps its dispatch" 1
       (EO.receipt_dispatch_count failure.receipt);
     check bool "no fabricated complete body" true (Option.is_none failure.raw_response);
     check bool "no fabricated provider trace" true
       (Option.is_none (EO.receipt_provider_trace failure.receipt))
   | None -> fail "body deadline never reached the settlement callback");
  check int "only settled successor dispatches; replay adds none"
    (if settle then 2 else 1) posts;
  check (list string) "validator sees only a complete successor result"
    (if settle then [next_id] else []) validated_ids;
  let timed_out = (attempt_for evidence first_id).receipt in
  check bool "the snapshot retains the response-received phase" true
    (EO.generation_receipt_snapshot_phase timed_out = EO.Response_received);
  check (option int) "a partial body can still have a captured HTTP status" (Some http_status)
    (EO.generation_receipt_snapshot_http_status timed_out);
  check int "only durable settlement records an advance"
    (if settle then 1 else 0) (List.length evidence.advances);
  (match replay with
   | Error (EO.Flow_attempt_already_started _) -> ()
   | Ok _ | Error _ -> fail "body deadline flow was replayable");
  match settle, result with
  | true, Ok success ->
    check string "configured successor supplies the accepted output" next_id success.accepted
  | false, Error (EO.Flow_execution_terminal
      { cause = EO.Flow_before_advance_callback_failed _; _ }) -> ()
  | _, (Ok _ | Error _) -> fail "body deadline did not respect durable settlement"
;;

let test_stalled_server_refusal_body_advances_to_successor () =
  let refused_id = "stalled-refusal" in
  let successor_id = "stalled-refusal-successor" in
  let ((result, advances, evidence), posts) =
    with_server
      ~first_stalled_response:
        (Cohttp.Code.status_of_code 503, {|{"error":"unfinished|})
      ~response:(openai_response {|{"name":"must-not-run"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~body_timeout_s:(Some 0.05)
          ~id:refused_id
          ~base_url
          ~native:true
          ~json:true
          ()
      ; catalog_entry
          ~id:successor_id
          ~base_url
          ~native:true
          ~json:true
          ()
      ]
    @@ fun snapshot ->
    let flow = start_flow (frozen_flow snapshot [ refused_id; successor_id ]) in
    let advances = ref 0 in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun _ -> Ok ())
        ~before_advance:(fun ~failed:_ ~next:_ ->
          incr advances;
          Ok ())
        flow
    in
    result, !advances, EO.flow_attempt_evidence flow
  in
  check int "stalled refusal dispatched both candidates" 2 posts;
  check int "stalled refusal requested advance" 1 advances;
  check int "stalled refusal recorded one advance" 1 (List.length evidence.advances);
  check
    int
    "stalled refusal records one dispatch"
    1
    (EO.generation_receipt_snapshot_dispatch_count
       (attempt_for evidence refused_id).receipt);
  match result with
  | Error (EO.Flow_exact_execution_failed failure as terminal) ->
    check_rendered
      "exact execution failure"
      ~affixes:[ "execution_failed: slot="; "raw_response_sha256=none"; "; flow=[" ]
      terminal;
    check
      bool
      "stalled refusal body remains unread"
      true
      (Option.is_none failure.cause.raw_response);
    check
      bool
      "stalled refusal is not promoted to a server refusal"
      true
      (failure.cause.cause
       = EO.Provider_response_refused
           { http_status = 503; refusal = EO.Refusal_body_not_received; retry_after_s = None })
  | Ok _ -> ()
  | Error _ -> fail "stalled refusal did not advance"
;;

let test_generic_400_advances_to_successor () =
  let (result, advances, evidence), posts =
    with_server ~status:`Bad_request ~response:{|{"error":"generic request rejection"}|}
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"generic-400-a" ~base_url ~native:true ~json:true ()
      ; catalog_entry ~id:"generic-400-b" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    let flow = start_flow (frozen_flow snapshot [ "generic-400-a"; "generic-400-b" ]) in
    let advances = ref 0 in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun _ -> Ok ())
        ~before_advance:(fun ~failed:_ ~next:_ ->
          incr advances;
          Ok ())
        flow
    in
    result, !advances, EO.flow_attempt_evidence flow
  in
  check int "generic 400 dispatches twice" 2 posts;
  check int "generic 400 requests advance" 1 advances;
  check int "generic 400 prepares successor" 2 (List.length evidence.attempts);
  match result with
  | Ok _ -> ()
  | Error
      ((EO.Flow_exact_execution_failed
          { candidate
          ; cause =
              { cause =
                  EO.Provider_response_refused
                    { http_status = 400; refusal = EO.Invalid_request; _ }
              ; _
              }
          ; _
          }) as terminal) ->
    check string "generic 400 terminal candidate" "generic-400-b" (candidate_id candidate);
    check
      bool
      "generic 400 is an advanceable terminal"
      true
      (EO.flow_execution_terminal_kind terminal = EO.Advanceable_candidates_exhausted)
  | Error _ -> fail "generic 400 did not advance"
;;

(* A sent request whose answer is unknown (the connection dropped after the
   request) or unreadable (a body the provider parser rejects, a tool call
   where text was asked for) hands the same input to the successor
   (RFC-exact-lane-walks-one-slot-list.md Q1). Each candidate is dispatched
   once, and the walk ends on the last one as an advanceable exhaustion. *)
let test_postdispatch_outcomes_advance_once_to_successor () =
  let run ?(status = `OK) ?(abort_completion = false) label response =
    let (result, advances), posts =
      with_server ~status ~abort_completion ~response
      @@ fun ~sw:_ ~net ~clock ~base_url ->
      with_catalog
        [ catalog_entry ~id:(label ^ "-a") ~base_url ~native:true ~json:true ()
        ; catalog_entry ~id:(label ^ "-b") ~base_url ~native:true ~json:true ()
        ]
      @@ fun snapshot ->
      let advances = ref [] in
      let result =
        execute_with_accepting_test_validator
          ~clock
          ~net
          ~on_measurement_terminal:(fun _ -> Ok ())
          ~before_measurement_dispatch:(fun _ -> Ok ())
          ~before_dispatch:(fun _ -> Ok ())
          ~before_advance:(fun ~failed ~next ->
            (match failed with
             | EO.Flow_candidate_execution_failed { candidate; _ } ->
               advances := (candidate_id candidate, next.identity.candidate_id) :: !advances
             | EO.Flow_candidate_rejected _ ->
               fail (label ^ " advanced on a rejection it never met"));
            Ok ())
          (start_flow (frozen_flow snapshot [ label ^ "-a"; label ^ "-b" ]))
      in
      result, List.rev !advances
    in
    check int (label ^ " dispatches once per candidate") 2 posts;
    check
      (list (pair string string))
      (label ^ " advances once to the declared successor")
      [ label ^ "-a", label ^ "-b" ]
      advances;
    match result with
    | Error (EO.Flow_exact_execution_failed { candidate; cause; evidence } as terminal) ->
      check
        bool
        (label ^ " walk evidence counts the attempt that ended it")
        true
        (EO.flow_evidence_generation_dispatch evidence = EO.Generation_dispatch_started);
      check string (label ^ " terminal candidate") (label ^ "-b") (candidate_id candidate);
      check
        int
        (label ^ " terminal dispatch count")
        1
        (EO.receipt_dispatch_count cause.receipt);
      check int (label ^ " both candidates own an attempt") 2 (List.length evidence.attempts);
      (* The attempts are listed in the order the walk met them. *)
      check
        (list string)
        (label ^ " attempts are listed in walk order")
        [ label ^ "-a"; label ^ "-b" ]
        (List.map
           (fun (attempt : EO.flow_attempt_snapshot) ->
              attempt.visit.identity.candidate_id)
           evidence.attempts);
      check
        bool
        (label ^ " ends as an advanceable exhaustion")
        true
        (EO.flow_execution_terminal_kind terminal = EO.Advanceable_candidates_exhausted)
    | Ok _ | Error _ -> fail (label ^ " did not end on the successor's execution failure")
  in
  run ~abort_completion:true "partial" "unused";
  run "provider-parser" "not-provider-json";
  run "tool" tool_response
;;

let suites =
  [ ( "refusals"
    , [ test_case
            "context-window 400 prose advances to successor"
            `Quick
            test_context_window_400_prose_advances_to_successor
      ; test_case
            "a status no arm names advances under its own name"
            `Quick
            test_unclassified_status_advances_under_its_own_name
      ; test_case
            "HTTP 413 serialized request advances with one dispatch per candidate"
            `Quick
            test_serialized_request_413_refusal_advances_once_to_successor
      ; test_case
            "every candidate rate limited is every binding resting"
            `Quick
            test_every_candidate_rate_limited_is_every_binding_resting
      ; test_case
            "network failure before dispatch is every binding resting"
            `Quick
            test_network_failure_before_dispatch_is_every_binding_resting
      ; test_case
            "a connection dropped after dispatch is not a binding at rest"
            `Quick
            test_dropped_connection_after_dispatch_is_not_a_binding_at_rest
      ; test_case
            "an input size refusal then a spent quota is not every binding resting"
            `Quick
            test_an_input_size_refusal_then_a_spent_quota_is_not_every_binding_resting
      ; test_case
            "HTTP 429 rate limit advances with one dispatch per candidate"
            `Quick
            test_rate_limited_429_refusal_advances_once_to_successor
      ; test_case
            "HTTP 429 keeps the provider's Retry-After"
            `Quick
            test_rate_limited_429_keeps_retry_after
      ; test_case
            "HTTP 402 payment required advances with one dispatch per candidate"
            `Quick
            test_payment_required_402_refusal_advances_once_to_successor
      ; test_case
            "HTTP 402 preserves body and header reset priority"
            `Quick
            test_payment_required_402_keeps_retry_after_body_header_priority
      ; test_case "a window refusal advances once to the declared successor" `Quick
            test_context_overflow_refusal_advances_once_to_successor
      ; test_case "a GLM quota code is a hard quota that advances once" `Quick
            test_glm_quota_code_is_a_hard_quota_that_advances_once
      ; test_case "a GLM rate-limit code stays a rate limit" `Quick
            test_glm_rate_limit_code_stays_a_rate_limit
      ; test_case "an empty answer stopped at the window advances once" `Quick
            (test_window_stopped_answer_advances_once_to_successor ~content:"")
      ; test_case "a text answer stopped at the window advances once" `Quick
            (test_window_stopped_answer_advances_once_to_successor ~content:"{")
      ; test_case
            "an empty Anthropic answer stopped at the window has no output"
            `Quick
            (test_anthropic_window_stopped_answer_reads_its_content ~content:"[]")
      ; test_case
            "an Anthropic answer with text stopped at the window has partial output"
            `Quick
            (test_anthropic_window_stopped_answer_reads_its_content
               ~content:{|[{"type":"text","text":"{"}]|})
      ; test_case "an output-limited text answer advances once" `Quick
            (test_output_limit_advances_once_to_successor ~content:"{}")
      ; test_case "an output-limited empty answer advances once" `Quick
            (test_output_limit_advances_once_to_successor ~content:"")
      ; test_case "HTTP 500 advances once to the declared successor" `Quick
            (fun () -> test_server_refusal_advances_once_to_successor 500)
      ; test_case "HTTP 503 advances once to the declared successor" `Quick
            (fun () -> test_server_refusal_advances_once_to_successor 503)
      ; test_case "HTTP 520 advances once to the declared successor" `Quick
            (fun () -> test_server_refusal_advances_once_to_successor 520)
      ; test_case "HTTP 529 advances once to the declared successor" `Quick
            (fun () -> test_server_refusal_advances_once_to_successor 529)
      ; test_case
            "a sent request past its header deadline advances once to the declared successor"
            `Quick
            (test_sent_timeout_advances_once_to_successor Header_deadline)
      ; test_case
            "a sent request past its total deadline advances once to the declared successor"
            `Quick
            (test_sent_timeout_advances_once_to_successor Total_deadline)
      ; test_case "HTTP 200 body deadline advances with truthful evidence" `Quick
            (test_body_deadline_advances_after_settlement ~http_status:200 ~settle:true)
      ; test_case "HTTP 201 body deadline uses the same successor contract" `Quick
            (test_body_deadline_advances_after_settlement ~http_status:201 ~settle:true)
      ; test_case "body deadline cannot bypass a failed settlement callback" `Quick
            (test_body_deadline_advances_after_settlement ~http_status:200 ~settle:false)
      ; test_case
            "HTTP 503 with a stalled body advances to successor"
            `Quick
            test_stalled_server_refusal_body_advances_to_successor
      ; test_case
            "generic 400 advances to successor"
            `Quick
            test_generic_400_advances_to_successor
      ; test_case
            "postdispatch unknown and unreadable outcomes advance once"
            `Quick
            test_postdispatch_outcomes_advance_once_to_successor
      ; test_case
            "upstream 503 across every candidate reports every binding resting"
            `Quick
            test_every_candidate_server_error_is_every_binding_resting
      ] )
  ]

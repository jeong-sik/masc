open Alcotest
module Evidence = Keeper_runtime_walk_evidence
module Fault = Llm_provider.Candidate_fault

let refused = Agent_core.Error.Api (Agent_core.Retry.InvalidRequest
  {message="Prompt exceeds max length";reason=Agent_core.Retry.Unknown_invalid_request})
let limited = Agent_core.Error.Api (Agent_core.Retry.RateLimited
  {message="Rate limit reached";retry_after=None})
let overflow = Agent_core.Error.Api (Agent_core.Retry.ContextOverflow
  {message="typed window observation";limit=Some 1048576})

let observe ?(dispatch=Runtime_attempt_dispatch.Dispatched) attempt runtime_id error =
  Evidence.observe_failure ~runtime_id ~attempt ~dispatch error

let decode evidence =
  match Evidence.of_yojson (Evidence.to_yojson evidence) with
  | Ok value -> value
  | Error error -> fail error

let test_mixed_candidate_failures () =
  let preflight=observe ~dispatch:Runtime_attempt_dispatch.Rejected_before_dispatch
    0 "missing.binding" (Agent_core.Error.Internal "candidate unavailable") in
  let first=observe 1 "glm.first" refused and last=observe 2 "glm.last" limited in
  let evidence=decode {Evidence.failures=[preflight;first;last];
    terminal=Evidence.observe_terminal ~runtime_id:"glm.last" ~attempt:2 ~left_waiting:[] limited} in
  check (list (pair int string)) "walk order and original candidate ordinals survive"
    [0,"missing.binding";1,"glm.first";2,"glm.last"]
    (List.map (fun (failure:Evidence.failure) -> failure.attempt,failure.runtime_id) evidence.failures);
  match evidence.failures with
  | [preflight;first;last] ->
    check bool "local refusal is not attributed to an invoked provider" true
      (preflight.dispatch=Runtime_attempt_dispatch.Rejected_before_dispatch);
    check bool "non-API preflight has no invented API fault" true
      (preflight.api_candidate_fault=None);
    check bool "HTTP prose remains an unattributed API refusal" true
      (first.api_candidate_fault=Some Fault.Unattributed);
    check bool "prose does not become a typed context overflow" false
      (match first.failure.cause with Keeper_request_failure.Context_overflow _ -> true | _ -> false);
    check bool "last candidate still has its distinct rate-limit fact" true
      (last.api_candidate_fault=Some (Fault.Binding Fault.Rate_limit))
  | _ -> fail "candidate failures disappeared"

let test_earlier_terminal_and_repeated_runtime () =
  let first=observe 0 "same.runtime" overflow and last=observe 1 "same.runtime" limited in
  let evidence=decode {Evidence.failures=[first;last];
    terminal=Evidence.observe_terminal ~runtime_id:"same.runtime" ~attempt:0 ~left_waiting:[] overflow} in
  check int "repeated runtime ids retain both independent attempts" 2 (List.length evidence.failures);
  match evidence.terminal with
  | Evidence.Candidate_terminal {runtime_id;attempt;failure;left_waiting} ->
    check string "terminal origin is the original candidate" "same.runtime" runtime_id;
    check int "a walk that ended on an overflow left no candidate waiting" 0
      (List.length left_waiting);
    check int "terminal points at the earlier attempt, not the list tail" 0 attempt;
    check bool "terminal's own typed error is preserved" true
      (failure.cause=Keeper_request_failure.Context_overflow {limit=Some 1048576})
  | Evidence.Terminal_not_observed -> fail "actual terminal origin disappeared"

let test_successful_fallback_and_unobserved_terminal () =
  let evidence=decode {Evidence.failures=[observe 0 "first.runtime" limited];
    terminal=Evidence.Terminal_not_observed} in
  check int "a successful successor does not discard previous failures" 1
    (List.length evidence.failures);
  check bool "no terminal callback does not invent a failure origin" true
    (evidence.terminal=Evidence.Terminal_not_observed);
  let transformed=decode {evidence with terminal=Evidence.observe_terminal
    ~runtime_id:"first.runtime" ~attempt:0 ~left_waiting:[] (Agent_core.Error.Internal "effect settlement unknown")} in
  match transformed.terminal with
  | Evidence.Candidate_terminal {failure;_} ->
    check string "terminal observation need not equal the earlier provider answer"
      "effect settlement unknown" (Keeper_request_failure.summary failure)
  | Evidence.Terminal_not_observed -> fail "transformed terminal disappeared"

let test_corrupt_evidence_is_not_an_empty_walk () =
  let expect_error json = match Evidence.of_yojson json with
    | Error _ -> () | Ok _ -> fail "malformed evidence was accepted" in
  expect_error (`Assoc []);
  expect_error (`Assoc ["failures",`Null;"terminal",`Assoc ["kind",`String "not_observed"]]);
  expect_error (`Assoc ["failures",`List [];"failures",`List [];
    "terminal",`Assoc ["kind",`String "not_observed"]]);
  let first=observe 0 "first.runtime" refused in
  let json=Evidence.to_yojson {Evidence.failures=[first];terminal=Evidence.Terminal_not_observed} in
  let rewrite f = match json with
    | `Assoc fields ->
      (match List.assoc "failures" fields with
       | `List [`Assoc failure] -> `Assoc (("failures",`List [`Assoc (f failure)])
           ::List.remove_assoc "failures" fields)
       | _ -> fail "unexpected fixture shape")
    | _ -> fail "unexpected fixture shape" in
  expect_error (rewrite (fun fields -> ("attempt",`Int (-1))::List.remove_assoc "attempt" fields));
  expect_error (rewrite (fun fields -> ("dispatch",`String "maybe_sent")::List.remove_assoc "dispatch" fields));
  expect_error (rewrite (fun fields -> ("api_candidate_fault",`Assoc ["kind",`String "future_fault"])
    ::List.remove_assoc "api_candidate_fault" fields))

let test_rate_limit_hint_survives_persisted_walk () =
  List.iter (fun (error, provider, retry_after, detail) ->
    let evidence = decode
      { Evidence.failures = [observe 0 "limited.runtime" error]
      ; terminal = Evidence.observe_terminal ~runtime_id:"limited.runtime" ~attempt:0 ~left_waiting:[] error
      } in
    let check_cause failure =
      match failure.Keeper_request_failure.cause with
      | Keeper_request_failure.Provider_rate_limited observed ->
        check (option string) "provider identity survives" provider observed.provider;
        check (option (float 0.)) "relative wait is retained, never inferred"
          retry_after observed.retry_after;
        check string "provider diagnostic survives separately" detail observed.detail
      | _ -> fail "rate limit was flattened into a generic error" in
    (match evidence.failures with
     | [failure] -> check_cause failure.failure
     | _ -> fail "rate-limited candidate disappeared");
    match evidence.terminal with
    | Evidence.Candidate_terminal {failure;_} -> check_cause failure
    | Evidence.Terminal_not_observed -> fail "rate-limited terminal disappeared")
    [ Agent_core.Error.Api (Agent_core.Retry.RateLimited
        {message="concurrent requests";retry_after=Some 12.5}),
      None, Some 12.5, "concurrent requests"
    ; Agent_core.Error.Provider (Llm_provider.Error.RateLimit
        {provider="ollama_cloud";retry_after=Some 18.;detail="provider throttle"}),
      Some "ollama_cloud", Some 18., "provider throttle"
    ; Agent_core.Error.Api (Agent_core.Retry.RateLimited
        {message="wait 900 seconds is only prose";retry_after=None}),
      None, None, "wait 900 seconds is only prose"
    ]

let test_admission_wait_survives_persisted_walk () =
  let timeout phase =
    Agent_core.Error.Api (Agent_core.Retry.Timeout {message="timed out";phase=Some phase}) in
  let waited=observe 0 "queued.runtime" (timeout Llm_provider.Http_client.Queue)
  and slow=observe 1 "slow.runtime" (timeout Llm_provider.Http_client.First_token) in
  let evidence=decode {Evidence.failures=[waited;slow];
    terminal=Evidence.observe_terminal ~runtime_id:"slow.runtime" ~attempt:1 ~left_waiting:[]
      (timeout Llm_provider.Http_client.First_token)} in
  match evidence.failures with
  | [waited;slow] ->
    check bool "MASC's own admission wait reads back as itself" true
      (waited.api_candidate_fault=Some Fault.Local_admission);
    check bool "a provider deadline still reads back as the binding's deadline" true
      (slow.api_candidate_fault=Some (Fault.Binding Fault.Deadline))
  | _ -> fail "timed-out candidates disappeared"

(* RFC #52028 §2.3: a connection that did not open reads back as Not_sent,
   apart from a transport failure after the request went out. *)
let test_unopened_connection_survives_persisted_walk () =
  let refused = Agent_core.Error.Api (Agent_core.Retry.Connect_failed
      {message="connection refused";kind=Llm_provider.Http_client.Connection_refused})
  and reset = Agent_core.Error.Api (Agent_core.Retry.NetworkError
      {message="connection reset";kind=Llm_provider.Http_client.Connection_reset}) in
  let unopened=observe 0 "unopened.runtime" refused
  and dropped=observe 1 "dropped.runtime" reset in
  let evidence=decode {Evidence.failures=[unopened;dropped];
    terminal=Evidence.observe_terminal ~runtime_id:"dropped.runtime" ~attempt:1 ~left_waiting:[] reset} in
  match evidence.failures with
  | [unopened;dropped] ->
    check bool "a connection that did not open reads back as not sent" true
      (unopened.api_candidate_fault=Some Fault.Not_sent);
    check bool "a dropped transport still reads back as unknown after dispatch" true
      (dropped.api_candidate_fault=Some Fault.Unknown_after_dispatch)
  | _ -> fail "transport-failed candidates disappeared"

let test_malformed_rate_limit_hint_is_refused () =
  let fields = ["kind",`String "provider_rate_limited";"provider",`Null;
    "retry_after",`Float 12.5;"detail",`String "throttle"] in
  let expect_error fields =
    match Keeper_request_failure.of_yojson (`Assoc ["cause",`Assoc fields]) with
    | Error _ -> ()
    | Ok _ -> fail "malformed wait evidence was accepted" in
  expect_error (List.remove_assoc "retry_after" fields);
  expect_error (("retry_after",`String "12.5")::List.remove_assoc "retry_after" fields);
  expect_error (("retry_after",`Float infinity)::List.remove_assoc "retry_after" fields);
  expect_error (("retry_after",`Null)::fields)

(* #57730: A fails, B is refused with 402, and C and D are inside the time
   their provider stated, so the walk ends on B without calling them (K5).
   The receipt keeps each of them with that time, in walk order, through the
   storage codec and the operator projection alike. *)
let test_candidates_left_waiting_survive_persisted_walk () =
  let payment = Agent_core.Error.Api (Agent_core.Retry.PaymentRequired {message="pay"}) in
  let left_waiting =
    [ ({runtime_id="c.runtime";stated_until=1_765_000_120.25} : Evidence.waiting)
    ; ({runtime_id="d.runtime";stated_until=1_765_259_200.} : Evidence.waiting) ] in
  let walk = {Evidence.failures=[observe 0 "a.runtime" limited;observe 1 "b.runtime" payment];
    terminal=Evidence.observe_terminal ~runtime_id:"b.runtime" ~attempt:1 ~left_waiting payment} in
  let read_back label = function
    | Ok {Evidence.terminal=Evidence.Candidate_terminal {left_waiting=observed;runtime_id;_};_} ->
      check string (label^": the walk still ends on the 402") "b.runtime" runtime_id;
      check (list (pair string (float 0.))) (label^": each waiting candidate keeps its stated time")
        (List.map (fun (w:Evidence.waiting) -> w.runtime_id,w.stated_until) left_waiting)
        (List.map (fun (w:Evidence.waiting) -> w.runtime_id,w.stated_until) observed)
    | Ok {Evidence.terminal=Evidence.Terminal_not_observed;_} -> fail (label^": terminal disappeared")
    | Error error -> fail (label^": "^error) in
  read_back "storage codec"
    (Evidence.of_yojson (Yojson.Safe.from_string (Yojson.Safe.to_string (Evidence.to_yojson walk))));
  read_back "operator projection"
    (Evidence.of_observation_yojson (Evidence.to_observation_yojson walk));
  let terminal_with f = match Evidence.to_yojson walk with
    | `Assoc fields ->
      (match List.assoc "terminal" fields with
       | `Assoc terminal -> `Assoc (("terminal",`Assoc (f terminal))::List.remove_assoc "terminal" fields)
       | _ -> fail "unexpected fixture shape")
    | _ -> fail "unexpected fixture shape" in
  let expect_error label json = match Evidence.of_yojson json with
    | Error _ -> () | Ok _ -> fail ("accepted "^label) in
  expect_error "a candidate terminal without left_waiting"
    (terminal_with (List.remove_assoc "left_waiting"));
  List.iter (fun (label, stated_until) ->
    expect_error label (terminal_with (fun fields ->
      ("left_waiting",`List [`Assoc ["runtime_id",`String "c.runtime";"stated_until",stated_until]])
      ::List.remove_assoc "left_waiting" fields)))
    [ "a stated time written as text", `String "1765000120"
    ; "a stated time that is not finite", `Float Float.nan
    ; "a missing stated time", `Null ]

let () = run "runtime walk receipt evidence" ["candidate facts",[
  test_case "preflight, unclassified request refusal and quota stay distinct" `Quick test_mixed_candidate_failures;
  test_case "earlier terminal origin and repeated runtime identities survive" `Quick test_earlier_terminal_and_repeated_runtime;
  test_case "successful fallback and transformed terminal preserve separate facts" `Quick test_successful_fallback_and_unobserved_terminal;
  test_case "malformed evidence cannot masquerade as an empty walk" `Quick test_corrupt_evidence_is_not_an_empty_walk;
  test_case "rate limit survives candidate and terminal persistence" `Quick test_rate_limit_hint_survives_persisted_walk;
  test_case "an admission wait and a provider deadline survive persistence apart" `Quick test_admission_wait_survives_persisted_walk;
  test_case "an unopened connection and a dropped transport survive persistence apart" `Quick test_unopened_connection_survives_persisted_walk;
  test_case "malformed rate-limit hints are refused" `Quick test_malformed_rate_limit_hint_is_refused;
  test_case "candidates left waiting keep their stated times" `Quick test_candidates_left_waiting_survive_persisted_walk]]

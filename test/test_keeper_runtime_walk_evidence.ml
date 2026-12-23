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
    terminal=Evidence.observe_terminal ~checked_waits:[] ~runtime_id:"glm.last" ~attempt:2 ~held:[] limited} in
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
    terminal=Evidence.observe_terminal ~checked_waits:[] ~runtime_id:"same.runtime" ~attempt:0 ~held:[] overflow} in
  check int "repeated runtime ids retain both independent attempts" 2 (List.length evidence.failures);
  match evidence.terminal with
  | Evidence.Candidate_terminal {runtime_id;attempt;failure;held=_;checked_waits=_} ->
    check string "terminal origin is the original candidate" "same.runtime" runtime_id;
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
  let transformed=decode {evidence with terminal=Evidence.observe_terminal ~checked_waits:[]
    ~runtime_id:"first.runtime" ~attempt:0 ~held:[] (Agent_core.Error.Internal "effect settlement unknown")} in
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
      ; terminal = Evidence.observe_terminal ~checked_waits:[] ~runtime_id:"limited.runtime" ~attempt:0 ~held:[] error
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
    terminal=Evidence.observe_terminal ~checked_waits:[] ~runtime_id:"slow.runtime" ~attempt:1 ~held:[]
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
    terminal=Evidence.observe_terminal ~checked_waits:[] ~runtime_id:"dropped.runtime" ~attempt:1 ~held:[] reset} in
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

(* #57730: the candidates a walk left uncalled inside a stated wait are kept
   in order with their times, through the stored and the presented form. A
   stored candidate terminal without them is refused, not read as none. *)
let test_held_candidates_survive_and_are_required () =
  let held : Evidence.held list =
    [ {Evidence.runtime_id="second.waits";until=1796628184.};
      {Evidence.runtime_id="third.waits";until=1796915820.5} ] in
  let evidence = {Evidence.failures=[observe 0 "first.runtime" refused; observe 1 "last.runtime" limited];
    terminal=Evidence.observe_terminal ~checked_waits:[] ~runtime_id:"last.runtime" ~attempt:1 ~held limited} in
  let held_of (decoded : Evidence.t) = match decoded.terminal with
    | Evidence.Candidate_terminal {held;_} ->
      List.map (fun (h : Evidence.held) -> h.runtime_id, h.until) held
    | Evidence.Terminal_not_observed -> fail "the candidate terminal disappeared" in
  let expected = List.map (fun (h : Evidence.held) -> h.runtime_id, h.until) held in
  check (list (pair string (float 0.))) "stored form keeps walk order and times"
    expected (held_of (decode evidence));
  check (list (pair string (float 0.))) "presented form keeps them too" expected
    Yojson.Safe.Util.(
      Evidence.to_observation_yojson evidence |> member "terminal" |> member "held" |> to_list
      |> List.map (fun held ->
        held |> member "runtime_id" |> to_string, held |> member "until" |> to_float));
  let without_held = match Evidence.to_yojson evidence with
    | `Assoc fields ->
      (match List.assoc "terminal" fields with
       | `Assoc terminal ->
         `Assoc (("terminal",`Assoc (List.remove_assoc "held" terminal))
                 ::List.remove_assoc "terminal" fields)
       | _ -> fail "unexpected fixture shape")
    | _ -> fail "unexpected fixture shape" in
  match Evidence.of_yojson without_held with
  | Error _ -> ()
  | Ok _ -> fail "a candidate terminal without held was read as none held"

let test_checked_waits () =
  let wait = {Evidence.runtime_id = "checked.model"; until = 1_800_000_000.25} in
  let refusal = Keeper_account_refusal.core_error Client_needs_native_tools in
  let evidence checked_waits =
    { Evidence.failures = [observe 0 wait.runtime_id limited;
        observe ~dispatch:Rejected_before_dispatch 1 "last.model" refusal]
    ; terminal = Evidence.observe_terminal ~runtime_id:"last.model" ~attempt:1
        ~held:[{wait with runtime_id = "uncalled.model"}] ~checked_waits refusal }
  in
  let edit f = function
    | `Assoc fields ->
      (match List.assoc "terminal" fields with
       | `Assoc terminal -> `Assoc (("terminal",`Assoc (f terminal)) :: List.remove_assoc "terminal" fields)
       | _ -> fail "candidate terminal missing")
    | _ -> fail "walk missing"
  in
  let original = evidence [wait] in
  let wire = Evidence.to_yojson original in
  let read = Evidence.of_yojson in
  check bool "checked and uncalled remain distinct" true (read wire = Ok original);
  let without = edit (List.remove_assoc "checked_waits") wire in
  check bool "absence supplies no probe evidence" true (read without = Ok (evidence []));
  let reject change =
    check bool "ambiguous or corrupt wait" true (Result.is_error (read (edit change wire)))
  in
  reject (fun fields -> ("checked_waits",`List []) :: fields);
  List.iter
    (fun bad -> reject (fun fields -> ("checked_waits",bad) :: List.remove_assoc "checked_waits" fields))
    [`Null; `List [`Assoc ["runtime_id",`String "checked.model"; "until",`Float nan]]];
  let presented name =
    Yojson.Safe.Util.(
      Evidence.to_observation_yojson original |> member "terminal" |> member name |> to_list
      |> List.map (fun held -> held |> member "runtime_id" |> to_string))
  in
  check (list string) "presented checked waits" ["checked.model"] (presented "checked_waits");
  check (list string) "presented uncalled candidates" ["uncalled.model"] (presented "held")

let () = run "runtime walk receipt evidence" ["candidate facts",[
  test_case "checked waits are distinct from uncalled candidates" `Quick test_checked_waits;
  test_case "preflight, unclassified request refusal and quota stay distinct" `Quick test_mixed_candidate_failures;
  test_case "earlier terminal origin and repeated runtime identities survive" `Quick test_earlier_terminal_and_repeated_runtime;
  test_case "successful fallback and transformed terminal preserve separate facts" `Quick test_successful_fallback_and_unobserved_terminal;
  test_case "malformed evidence cannot masquerade as an empty walk" `Quick test_corrupt_evidence_is_not_an_empty_walk;
  test_case "rate limit survives candidate and terminal persistence" `Quick test_rate_limit_hint_survives_persisted_walk;
  test_case "an admission wait and a provider deadline survive persistence apart" `Quick test_admission_wait_survives_persisted_walk;
  test_case "an unopened connection and a dropped transport survive persistence apart" `Quick test_unopened_connection_survives_persisted_walk;
  test_case "malformed rate-limit hints are refused" `Quick test_malformed_rate_limit_hint_is_refused;
  test_case "held candidates survive in order and are required" `Quick test_held_candidates_survive_and_are_required]]

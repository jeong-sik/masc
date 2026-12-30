(* Pure port of the walk-failure combination boundary: the shared evidence
   algebra that admission reads after a refused Librarian walk. No server,
   no fixture keeper, no files - only values and JSON roundtrips through the
   public API of [Keeper_exact_walk_failure] and
   [Keeper_exact_input_refusal].

   The suite links through [exact_output_fixture] like its Librarian
   siblings and opens [Masc] so the wrapped library's modules resolve.

   Two boundaries had no test of their own:

   - [Input_refusal.union] returns the distinct causes in canonical
     constructor order regardless of slot order, and unknown wire tokens
     never become size evidence ([of_string] None).
   - [combine] folds slot evidence into one verdict where
     [provider_input_refusals] is order-independent while
     [measured_cli_capacity] keeps the larger limit and [invalid_output]
     poisons the size verdict. *)

open Masc

module S = Keeper_exact_walk_failure
module I = Keeper_exact_input_refusal
module EO = Agent_core.Exact_output

let refusals evidence = List.map I.to_string evidence.S.provider_input_refusals

(* Build real typed host causes, never diagnostic text: a provider refusal
   from the API walk, and a Codex app-server input_too_large RPC error whose
   payload is the only structurally witnessed measured-limit source. *)
let provider_refusal (refusal : EO.provider_refusal) =
  EO.Provider_response_refused
    { http_status = 400; refusal; retry_after_s = None }

let named refusal = S.of_cause (provider_refusal refusal)

let cli_failure failure = S.of_cli_observation (S.cli_observation failure)

let measured runtime_id actual max_chars =
  cli_failure
    (Keeper_lane_cli_oneshot.Execution_failed
       { runtime_id
       ; cause = Official_client_oneshot.Codex_failure
           (Runtime_codex_error.Rpc_error
              { method_ = "turn/start"
              ; code = Some (-32602)
              ; message = "input too large"
              ; data = Some
                  (`Assoc [ "input_error_code", `String "input_too_large"
                          ; "actual_chars", `Int actual
                          ; "max_chars", `Int max_chars ] ) } ) } )

let max_of evidence =
  match evidence.S.measured_cli_capacity with
  | Some { Keeper_lane_cli_oneshot.capacity = { max_chars; _ }; _ } -> Some max_chars
  | None -> None

let test_union_canonical_order () =
  let check label left right expected =
    Alcotest.(check (list string)) label
      (List.map I.to_string expected)
      (List.map I.to_string (I.union left right))
  in
  check "left slot order is canonicalized"
    [I.Input_capacity; I.Context_overflow] [I.Context_overflow]
    [I.Context_overflow; I.Input_capacity];
  check "right slot order is canonicalized"
    [I.Input_capacity] [I.Request_body_refused; I.Context_overflow]
    [I.Context_overflow; I.Input_capacity; I.Request_body_refused];
  check "duplicates collapse across slots"
    [I.Input_capacity; I.Request_body_refused] [I.Request_body_refused; I.Input_capacity]
    [I.Input_capacity; I.Request_body_refused]

let test_union_duplicates () =
  Alcotest.(check (list string)) "duplicate causes appear once"
    [ "context_overflow"; "input_capacity" ]
    (List.map I.to_string
       (I.union [ I.Input_capacity; I.Context_overflow; I.Input_capacity ]
          [ I.Context_overflow ]))

let test_of_string_boundary () =
  Alcotest.(check (option string)) "known token decodes" (Some "input_capacity")
    (Option.map I.to_string (I.of_string "input_capacity"));
  Alcotest.(check bool) "unknown token is not size evidence" true
    (match I.of_string "quota" with None -> true | Some _ -> false);
  Alcotest.(check bool) "empty token is not size evidence" true
    (match I.of_string "" with None -> true | Some _ -> false)

let test_combine_refusal_order_independence () =
  let left = named EO.Input_capacity in
  let right = named EO.Context_overflow in
  Alcotest.(check (list string)) "combine is order independent"
    (refusals (S.combine left right))
    (refusals (S.combine right left));
  Alcotest.(check bool) "combined evidence still answers size" true
    (S.refuses_input_capacity (S.combine left right))

let test_combine_keeps_larger_cli_limit () =
  Alcotest.(check (option int)) "larger measured limit survives" (Some 21)
    (max_of (S.combine (measured "cli-primary" 21 17) (measured "cli-secondary" 25 21)));
  Alcotest.(check (option int)) "smaller-first order keeps the same limit" (Some 21)
    (max_of (S.combine (measured "cli-secondary" 25 21) (measured "cli-primary" 21 17)))

let test_invalid_output_poisons_size () =
  let evidence = S.combine (named EO.Context_overflow) S.invalid_output in
  Alcotest.(check bool) "invalid output blocks the size verdict" false
    (S.refuses_input_capacity evidence)

let test_capacity_only_keeps_all_non_capacity_visits () =
  let capacity = S.of_cause (EO.Provider_response_refused
      {http_status=413;refusal=Request_body_refused;retry_after_s=None}) in
  Alcotest.(check bool) "one actual body refusal is capacity-only" true
    (S.input_capacity_only capacity);
  let historical_mix = S.combine capacity (S.of_cause EO.Output_limit_reached) in
  Alcotest.(check bool) "historical output failure does not become a partition-independent failure" false
    historical_mix.S.size_independent_execution_failure;
  List.iter (fun cause ->
    let other = S.of_cause cause in
    List.iter (fun evidence ->
      Alcotest.(check bool) "the named capacity observation survives" true evidence.S.named_input_capacity;
      Alcotest.(check bool) "the other executed cause survives" true evidence.S.non_capacity_execution_failure;
      Alcotest.(check bool) "slot order cannot hide a non-capacity visit" false
        (S.input_capacity_only evidence))
      [S.combine capacity other;S.combine other capacity])
    [EO.Output_limit_reached;Window_reached {output=Partial_output};
     Incomplete_output {stop=Refusal};Missing_output;Ambiguous_output 2;
     Unexpected_output_content;Response_body_deadline_exceeded;Invalid_json_output;
     Provider_response_refused {http_status=408;refusal=Timeout;retry_after_s=None};
     Provider_response_refused {http_status=503;refusal=Network_error;retry_after_s=None};
     Provider_response_refused {http_status=400;refusal=Refusal_body_not_received;retry_after_s=None}];
  List.iter (fun disposition ->
    let local = S.of_local_rejection (S.local_rejection disposition) in
    Alcotest.(check bool) "a local non-execution does not invent an executed failure" false
      local.S.non_capacity_execution_failure;
    Alcotest.(check bool) "neutral admission preserves the capacity-only observation" true
      (S.input_capacity_only (S.combine local capacity)))
    [EO.Runtime_slot_unavailable;Runtime_contract_rejected;Input_contract_rejected;
     Output_requirement_rejected;Request_preparation_failed;Seats_full];
  Alcotest.(check bool) "empty evidence is not capacity-only" false (S.input_capacity_only S.empty);
  Alcotest.(check bool) "measured CLI refusal is capacity-only" true
    (S.input_capacity_only (measured "cli-only" 23 17));
  Alcotest.(check bool) "an executed opaque CLI failure vetoes capacity-only" false
    (S.input_capacity_only (S.combine capacity
      (cli_failure (Keeper_lane_cli_oneshot.Execution_failed
         {runtime_id="opaque-cli";cause=Official_client_oneshot.Missing_reply}))))

(* An answer stopped at the window keeps one stored observation per output
   shape. Without text it is stored as a completion sent and stopped at the
   window, which names the context overflow; with text it is incomplete and
   names nothing. The JSON is what the receipt and slot-observation rows hold. *)
let test_window_stop_observations () =
  let stored cause = Yojson.Safe.to_string (S.api_observation_to_yojson (S.api_observation cause)) in
  let no_output = EO.Window_reached {output=No_output} in
  let partial = EO.Window_reached {output=Partial_output} in
  Alcotest.(check string) "no output is stored as the window stop of a sent completion"
    {|["Completion_failed",{"sent":true,"cause":["Empty_completion",["Context_window_exceeded"]]}]|}
    (stored no_output);
  Alcotest.(check (list string)) "no output names the context overflow" ["context_overflow"]
    (refusals (S.of_cause no_output));
  Alcotest.(check string) "partial output is stored as incomplete" {|["Incomplete"]|}
    (stored partial);
  Alcotest.(check (list string)) "partial output names no input refusal" []
    (refusals (S.of_cause partial))

(* The old algebra gains no stored tag: a status no arm names is stored as the
   invalid request it was stored as before, with its own status. *)
let test_unclassified_status_keeps_the_stored_tag () =
  let stored cause = Yojson.Safe.to_string (S.api_observation_to_yojson (S.api_observation cause)) in
  let refused http_status refusal =
    EO.Provider_response_refused {http_status; refusal; retry_after_s=None} in
  Alcotest.(check string) "stored as an invalid request with its status"
    {|["Provider_refused",{"http_status":409,"refusal":["Invalid_request"]}]|}
    (stored (refused 409 EO.Unclassified_status));
  Alcotest.(check bool) "read as the invalid request was" true
    (S.of_cause (refused 409 EO.Unclassified_status) = S.of_cause (refused 409 EO.Invalid_request))

(* Which endings of a slot refuse the input itself. *)
let test_only_a_refusal_of_the_input_is_one () =
  let api what cause expected = what, S.api_input_answer (S.api_observation cause), expected in
  let refused http_status refusal =
    EO.Provider_response_refused {http_status; refusal; retry_after_s=None} in
  let client what cause expected = what, S.cli_input_answer (S.cli_observation
    (Keeper_lane_cli_oneshot.Execution_failed {runtime_id="client"; cause})), expected in
  let claude_overflow ~response_emitted = Official_client_oneshot.Claude_failure
    (Runtime_claude_error.Context_window_exceeded {message=""; tool_effect_attempted=false; response_emitted}) in
  let local what disposition expected =
    what, S.local_input_answer (S.local_rejection disposition), expected in
  List.iter (fun (what, answer, expected) -> Alcotest.(check bool) what true (answer = expected))
    [ api "HTTP 400" (refused 400 EO.Invalid_request) S.Input_refused
    ; api "HTTP 422" (refused 422 EO.Invalid_request) S.Input_refused
    ; api "HTTP 413" (refused 413 EO.Request_body_refused) S.Input_refused
    ; api "a named context overflow" (refused 400 EO.Context_overflow) S.Input_refused
    ; api "HTTP 409, stored under the tag of a 400" (refused 409 EO.Unclassified_status) S.Not_refused
    ; api "a refusal whose body did not come" (refused 400 EO.Refusal_body_not_received) S.Not_refused
    ; api "an output limit" EO.Output_limit_reached S.Not_refused
    ; api "a stop at the window" (EO.Window_reached {output=No_output}) S.Not_refused
    ; api "an answer that is not JSON" EO.Invalid_json_output S.Not_refused
    ; client "a client's overflow before it answered" (claude_overflow ~response_emitted:false) S.Input_refused
    ; client "a client's overflow after it answered" (claude_overflow ~response_emitted:true) S.Not_refused
    ; client "a turn that a client refused" (Official_client_oneshot.Codex_failure
        (Runtime_codex_error.Turn_failed {detail=""; tool_effect_attempted=false; response_emitted=false;
          codex_error_info=Some Runtime_codex_error.Codex_error_info.Cyber_policy})) S.May_have_refused
    ; client "a client without a reply" Official_client_oneshot.Missing_reply S.Not_refused
    ; "a client's answer outside the schema",
        S.cli_input_answer (S.cli_invalid_domain_answer ~runtime_id:"client"), S.Not_refused
    ; local "an input that the slot cannot be sent" EO.Input_contract_rejected S.Input_refused
    ; local "a full slot" EO.Seats_full S.Not_refused ]

let test_named_causes_survive_the_receipt_codec () =
  List.iter (fun cause ->
      let original = S.of_cause cause in
      let decoded =
        match S.api_observation cause |> S.api_observation_to_yojson
              |> S.api_observation_of_yojson with
        | Ok observed -> S.of_api_observation observed
        | Error detail -> Alcotest.fail detail
      in
      Alcotest.(check bool) "named actual causes survive the strict receipt codec" true
        (original = decoded))
    [ provider_refusal EO.Context_overflow
    ; provider_refusal EO.Input_capacity
    ; provider_refusal EO.Request_body_refused
    ; EO.Window_reached {output=No_output}
    ; EO.Window_reached {output=Partial_output} ]

let test_provider_context_overflow_keeps_the_stored_shape () =
  let error =
    Agent_core.Llm_provider.Http_error.ProviderFailure
      { kind = Agent_core.Llm_provider.Http_error.Context_overflow { limit = Some 8192 }
      ; message = "typed overflow"
      }
  in
  let with_status =
    EO.Provider_context_overflow
      { error; http_status = Some 400; dispatch = EO.Generation_dispatch_started }
  in
  let sent_without_status =
    EO.Provider_context_overflow
      { error; http_status = None; dispatch = EO.Generation_dispatch_started }
  in
  let unsent_without_status =
    EO.Provider_context_overflow
      { error; http_status = None; dispatch = EO.No_generation_dispatch }
  in
  let stored cause = Yojson.Safe.to_string (S.api_observation_to_yojson (S.api_observation cause)) in
  Alcotest.(check string) "an observed status keeps the old provider-refusal row"
    {|["Provider_refused",{"http_status":400,"refusal":["Context_overflow"]}]|}
    (stored with_status);
  Alcotest.(check string) "no status keeps the old sent-completion row without a status"
    {|["Completion_failed",{"sent":true,"cause":["Context_overflow_failure"]}]|}
    (stored sent_without_status);
  Alcotest.(check string) "an unsent overflow without a status keeps sent=false"
    {|["Completion_failed",{"sent":false,"cause":["Context_overflow_failure"]}]|}
    (stored unsent_without_status);
  let check_decoded label expected cause =
    match S.api_observation cause |> S.api_observation_to_yojson
          |> S.api_observation_of_yojson with
    | Ok observed ->
      Alcotest.(check (list string)) label expected (refusals (S.of_api_observation observed))
    | Error detail -> Alcotest.fail detail
  in
  List.iter
    (check_decoded "the stored cause names the context overflow" ["context_overflow"])
    [with_status; sent_without_status];
  check_decoded
    "an unsent context failure is not a provider refusal"
    []
    unsent_without_status

let () =
  Alcotest.run "Librarian walk-failure algebra"
    [ "refusal tokens"
    , [ Alcotest.test_case "union canonicalizes slot order" `Quick
          test_union_canonical_order
      ; Alcotest.test_case "union collapses duplicates" `Quick test_union_duplicates
      ; Alcotest.test_case "of_string unknown boundary" `Quick test_of_string_boundary ]
    ; "combine algebra"
    , [ Alcotest.test_case "refusals are order independent" `Quick
          test_combine_refusal_order_independence
      ; Alcotest.test_case "larger measured CLI limit survives" `Quick
          test_combine_keeps_larger_cli_limit
      ; Alcotest.test_case "invalid output poisons the size verdict" `Quick
          test_invalid_output_poisons_size
      ; Alcotest.test_case "capacity-only retains every non-capacity visit" `Quick
          test_capacity_only_keeps_all_non_capacity_visits
      ; Alcotest.test_case "named causes survive the receipt codec" `Quick
          test_named_causes_survive_the_receipt_codec
      ; Alcotest.test_case "a window stop keeps one stored observation per output" `Quick
          test_window_stop_observations
      ; Alcotest.test_case "an unclassified status keeps the stored tag" `Quick
          test_unclassified_status_keeps_the_stored_tag
      ; Alcotest.test_case "only a refusal of the input counts as one" `Quick
          test_only_a_refusal_of_the_input_is_one
      ; Alcotest.test_case "a typed context overflow keeps its stored shape" `Quick
          test_provider_context_overflow_keeps_the_stored_shape ] ]

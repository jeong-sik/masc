(* The receipt row: what it says about the lanes, the retries and the error of
   a turn, and the compact copy of it the dashboard reads. *)

open Test_keeper_terminal_reason_typed_fixture
module Agent_run_receipt = Masc.Keeper_agent_run_receipt.For_testing

let runtime_of receipt = Yojson.Safe.Util.member "runtime" (R.to_json receipt)

let test_a_completed_turn () =
  let stop = Runtime_agent.Completed { provider_turn_ordinal = 0 } in
  let row =
    R.to_json
      { base_receipt with
        outcome = `Ok
      ; terminal_reason = R.terminal_reason_of_stop_reason stop
      ; stop_reason = Some stop
      }
  in
  Alcotest.(check (option string))
    "the terminal reason"
    (Some "success")
    (Json_util.get_string row "terminal_reason_code");
  Alcotest.(check (option string))
    "the runtime's own stop"
    (Some "completed")
    (Json_util.get_string row "stop_reason")
;;

let test_earlier_candidate_failures () =
  let module Evidence = Keeper_runtime_walk_evidence in
  let errors =
    [Evidence.observe_failure ~runtime_id:"first.runtime" ~attempt:0
       ~dispatch:Runtime_attempt_dispatch.Dispatched
       (Agent_core.Error.Api (Agent_core.Retry.InvalidRequest
         {message="Prompt exceeds max length";reason=Agent_core.Retry.Unknown_invalid_request}));
     Evidence.observe_failure ~runtime_id:"last.runtime" ~attempt:1
       ~dispatch:Runtime_attempt_dispatch.Dispatched
       (Agent_core.Error.Api (Agent_core.Retry.RateLimited {message="quota";retry_after=None}))] in
  let evidence = {Evidence.failures=errors;terminal=Evidence.Terminal_not_observed} in
  let receipt={base_receipt with runtime_lane_evidence=Some evidence;
    runtime_lane_attempt_count=2;runtime_fallback_applied=true} in
  let json=R.to_json receipt in
  let encoded=Yojson.Safe.Util.(json |> member "runtime" |> member "lane_evidence") in
  check "canonical receipt preserves ordered earlier candidate failures"
    (Evidence.of_yojson encoded=Ok evidence);
  let not_observed=Yojson.Safe.Util.(R.to_json base_receipt |> member "runtime" |> member "lane_evidence") in
  check "a receipt without captured walk does not claim an empty walk" (not_observed=`Null)
;;

(* Of the 208 receipts of a turn that moved to a second candidate, read on
   2026-08-29, every one said attempt_count=1 beside fallback_applied=true.
   The candidates the lane routed to and the winner's own calls are two
   counts. *)
let test_lane_attempts () =
  List.iter
    (fun (label, turn_succeeded, last_attempt_index, expected) ->
       Alcotest.(check (pair int bool))
         label
         expected
         (Agent_run_receipt.lane_attempt_facts ~turn_succeeded ~last_attempt_index))
    [ "failed before the first routing", false, None, (0, false)
    ; "the only candidate failed", false, Some 0, (1, false)
    ; "the second candidate failed too", false, Some 1, (2, false)
    ; "the third candidate failed too", false, Some 2, (3, false)
    ; "the second candidate answered", true, Some 1, (2, true)
    ];
  let runtime =
    runtime_of
      { base_receipt with
        runtime_attempt_count = 1
      ; runtime_lane_attempt_count = 2
      ; runtime_fallback_applied = true
      }
  in
  Alcotest.(check (option int))
    "the row has the candidates the lane routed to"
    (Some 2)
    (Json_util.get_int runtime "lane_attempt_count");
  Alcotest.(check (option int))
    "and the winning runtime's own calls"
    (Some 1)
    (Json_util.get_int runtime "attempt_count")
;;

(* A turn can take up one lane and defer another. The two used to share one
   runtime and one reason, so the row read "retry applied" beside a runtime
   nothing had run on yet (#37108). *)
let test_two_retry_lanes () =
  let lane receipt key = Yojson.Safe.Util.member key (runtime_of receipt) in
  let both =
    { base_receipt with
      degraded_retry_applied = Some applied_lane
    ; degraded_retry_deferred = Some deferred_lane
    }
  in
  List.iter
    (fun (key, runtime, reason) ->
       let field = Json_util.get_string (lane both key) in
       Alcotest.(check (option string)) (key ^ ": runtime") (Some runtime) (field "runtime");
       Alcotest.(check (option string)) (key ^ ": reason") (Some reason) (field "reason");
       check (key ^ " is null when there is none") (lane base_receipt key = `Null))
    [ "degraded_retry_applied", "runtime-2", "rate_limit"
    ; "degraded_retry_deferred", "runtime-3", "deferred_runtime_lane"
    ]
;;

let test_compact_retry_lanes () =
  let applied = `Assoc [ "runtime", `String "runtime-2"; "reason", `String "rate_limit" ] in
  let compact =
    Server_dashboard_compact_receipt_json.compact_receipt_runtime_json
      (`Assoc
          [ ( "runtime"
            , `Assoc
                [ "name", `String "runtime-1"
                ; "degraded_retry_applied", applied
                ; "degraded_retry_deferred", `Null
                ] )
          ])
  in
  let lane key = Yojson.Safe.Util.member key compact in
  Alcotest.(check (option string))
    "the lane the turn took up keeps its runtime"
    (Some "runtime-2")
    (Json_util.get_string (lane "degraded_retry_applied") "runtime");
  Alcotest.(check (option string))
    "and its reason"
    (Some "rate_limit")
    (Json_util.get_string (lane "degraded_retry_applied") "reason");
  check "a lane the turn did not defer stays absent" (lane "degraded_retry_deferred" = `Null)
;;

(* The error preview keeps 900 bytes. After one ASCII byte, 900 bytes of
   Hangul end on the second byte of a syllable, and the preview reached the
   dashboard ending in U+FFFD. The cut now ends between characters, and
   [message_truncated] still says that the rest was left out. *)
let test_compact_error_preview () =
  let message =
    "x" ^ String.concat "" (List.init 400 (fun _ -> "\xea\xb0\x80"))
  in
  let compact =
    Server_dashboard_compact_receipt_json.compact_receipt_error_json
      (`Assoc
         [ ( "error"
           , `Assoc [ "kind", `String "runtime"; "message", `String message ] )
         ])
  in
  let preview =
    match Yojson.Safe.Util.member "message_preview" compact with
    | `String preview -> preview
    | _ -> ""
  in
  check
    "a Hangul error preview decodes as UTF-8"
    (String_util.is_valid_utf8 preview);
  check
    "the preview keeps whole characters up to the budget and marks the cut"
    (String.equal preview (String.sub message 0 898 ^ "..."));
  check
    "and says the message was truncated"
    (Yojson.Safe.Util.member "message_truncated" compact = `Bool true)
;;

let suites =
  let case name run = Alcotest.test_case name `Quick run in
  [ ( "the receipt row"
    , [ case "a completed turn" test_a_completed_turn
      ; case "earlier candidate failures" test_earlier_candidate_failures
      ; case "lane attempts" test_lane_attempts
      ; case "two retry lanes" test_two_retry_lanes
      ] )
  ; ( "the compact copy"
    , [ case "retry lanes" test_compact_retry_lanes
      ; case "the error preview" test_compact_error_preview
      ] )
  ]
;;

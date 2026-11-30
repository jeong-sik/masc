open Alcotest
module R = Keeper_latched_reason

let reasons =
  [ ( "directive operator pause"
    , R.Operator_paused { operator_actor = R.operator_actor_directive } )
  ; ( "keeper_down operator pause"
    , R.Operator_paused { operator_actor = R.operator_actor_keeper_down } )
  ]
;;

let expect_ok label = function
  | Ok value -> value
  | Error error -> failf "%s expected Ok, got Error %s" label error
;;

let expect_error label = function
  | Error error -> check bool (label ^ " reports a diagnostic") true (error <> "")
  | Ok value -> failf "%s unexpectedly parsed as %a" label R.pp value
;;

let test_wire_round_trip () =
  List.iter
    (fun (label, reason) ->
      let parsed = expect_ok label (R.of_wire (R.to_wire reason)) in
      check bool label true (R.equal reason parsed))
    reasons
;;

let test_json_round_trip () =
  List.iter
    (fun (label, reason) ->
      let parsed = expect_ok label (R.Stable.of_yojson (R.Stable.to_yojson reason)) in
      check bool label true (R.equal reason parsed))
    reasons
;;

let test_retired_failure_latches_fail_closed () =
  [ "retired_failure_latch:cycles=4"
  ; "runtime_exhausted:all_providers_failed"
  ; "stale_storm"
  ; (* Retired with the transcript-corruption latch: a past structural defect
       is evidence, not a scheduling gate. Boot-time tail recovery closes the
       open tool cycles a process death leaves behind. *)
    "transcript_corruption_reset_required"
  ]
  |> List.iter (fun wire -> expect_error wire (R.of_wire wire));
  [ `Assoc [ "kind", `String "retired_failure_latch" ]
  ; `Assoc [ "kind", `String "runtime_exhausted" ]
  ; `Assoc [ "kind", `String "transcript_corruption_reset_required" ]
  ]
  |> List.iter (fun json ->
    expect_error (Yojson.Safe.to_string json) (R.Stable.of_yojson json))
;;

let test_forms_are_pinned () =
  let directive = R.Operator_paused { operator_actor = R.operator_actor_directive } in
  let keeper_down = R.Operator_paused { operator_actor = R.operator_actor_keeper_down } in
  check string "directive wire" "operator_paused:actor=directive" (R.to_wire directive);
  check string "keeper_down wire" "operator_paused:actor=keeper_down" (R.to_wire keeper_down);
  check
    string
    "directive stable JSON"
    {|{"kind":"operator_paused","actor":"directive"}|}
    (Yojson.Safe.to_string (R.Stable.to_yojson directive));
  check
    string
    "keeper_down stable JSON"
    {|{"kind":"operator_paused","actor":"keeper_down"}|}
    (Yojson.Safe.to_string (R.Stable.to_yojson keeper_down))
;;

let test_unknown_operator_actor_fails_closed () =
  expect_error "unknown actor wire" (R.of_wire "operator_paused:actor=grpc_directive");
  expect_error
    "unknown actor stable JSON"
    (R.Stable.of_yojson
       (`Assoc [ "kind", `String "operator_paused"; "actor", `String "grpc_directive" ]))
;;

let test_hash_is_deterministic () =
  List.iter
    (fun (label, reason) -> check int label (R.hash reason) (R.hash reason))
    reasons
;;

let () =
  run
    "keeper_latched_reason"
    [ ( "lifecycle-only latch"
      , [ test_case "wire round-trip" `Quick test_wire_round_trip
        ; test_case "stable JSON round-trip" `Quick test_json_round_trip
        ; test_case
            "retired failure latches fail closed"
            `Quick
            test_retired_failure_latches_fail_closed
        ; test_case "wire and stable JSON forms are pinned" `Quick test_forms_are_pinned
        ; test_case
            "unknown operator actor fails closed"
            `Quick
            test_unknown_operator_actor_fails_closed
        ; test_case "hash is deterministic" `Quick test_hash_is_deterministic
        ] )
    ]
;;

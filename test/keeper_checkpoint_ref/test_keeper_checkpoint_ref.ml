let result_ok = function
  | Ok value -> value
  | Error _ -> Alcotest.fail "checkpoint identity construction failed"
;;

let trace_id =
  match Keeper_id.Trace_id.of_string "trace-1" with
  | Ok value -> value
  | Error detail -> Alcotest.fail detail
;;

let create bytes =
  Keeper_checkpoint_ref.of_persisted
    ~trace_id
    ~turn_count:7
    ~sha256:(Agent_core_sha256.digest_string bytes)
  |> result_ok
;;

let test_exact_bytes_identity () =
  let first = create {|{"messages":["before"]}|} in
  let same = create {|{"messages":["before"]}|} in
  let changed = create {|{ "messages": ["before"] }|} in
  Alcotest.(check bool) "same exact bytes" true (Keeper_checkpoint_ref.equal first same);
  Alcotest.(check bool) "re-encoded bytes differ" false (Keeper_checkpoint_ref.equal first changed);
  Alcotest.(check string) "typed trace" "trace-1" (Keeper_id.Trace_id.to_string first.trace_id);
  Alcotest.(check int) "turn count" 7 first.turn_count
;;

let test_typed_rejections () =
  let make turn_count =
    Keeper_checkpoint_ref.of_persisted
      ~trace_id
      ~turn_count
      ~sha256:(Agent_core_sha256.digest_string "{}")
  in
  Alcotest.(check bool)
    "negative turn"
    true
    (match make (-2) with
     | Error (Keeper_checkpoint_ref.Negative_turn_count (-2)) -> true
     | Ok _ | Error _ -> false)
;;

let () =
  Alcotest.run
    "keeper checkpoint ref"
    [ ( "identity"
      , [ Alcotest.test_case "exact bytes" `Quick test_exact_bytes_identity
        ; Alcotest.test_case "typed rejections" `Quick test_typed_rejections
        ] )
    ]

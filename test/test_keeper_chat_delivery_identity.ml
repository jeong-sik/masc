open Alcotest

module Identity = Keeper_chat_delivery_identity

let expect_ok = function
  | Ok value -> value
  | Error error -> fail error
;;

let test_operation_roundtrip () =
  let request_id =
    Identity.Request_id.of_string "kmsg-direct-test" |> expect_ok
  in
  let key = Identity.Operation request_id in
  let decoded =
    Identity.delivery_key_to_yojson key
    |> Identity.delivery_key_of_yojson
    |> expect_ok
  in
  check bool "operation identity roundtrips" true
    (Identity.delivery_key_equal key decoded)
;;

let test_native_operation_roundtrip () =
  let operation_id = Identity.Request_id.of_string "original-operation" |> expect_ok in
  let continuation_id = Identity.Request_id.of_string "native-turn-fingerprint" |> expect_ok in
  let key = Identity.Operation_native {operation_id; continuation_id} in
  let decoded = Identity.delivery_key_of_yojson (Identity.delivery_key_to_yojson key) |> expect_ok in
  check bool "native attempt roundtrips" true (Identity.delivery_key_equal key decoded);
  check bool "native attempt differs from original operation" false
    (Identity.delivery_key_equal key (Identity.Operation operation_id));
  let other = Identity.Request_id.of_string "next-native-turn-fingerprint" |> expect_ok in
  check bool "another captured turn has distinct tool ordinals" false
    (Identity.delivery_key_equal key (Identity.Operation_native {operation_id; continuation_id=other}))

let test_fusion_roundtrip () =
  let request_id =
    Identity.Request_id.of_string "fus-async-test" |> expect_ok
  in
  let key = Identity.Fusion_run request_id in
  let decoded =
    Identity.delivery_key_to_yojson key
    |> Identity.delivery_key_of_yojson
    |> expect_ok
  in
  check bool "Fusion identity roundtrips" true
    (Identity.delivery_key_equal key decoded);
  check bool "Fusion namespace differs from operation" false
    (Identity.delivery_key_equal key (Identity.Operation request_id))
;;

let test_connector_original_identity () =
  let event_id = Identity.Request_id.of_string "original-attention-event" |> expect_ok in
  let key = Identity.Connector_message event_id in
  let decoded = Identity.delivery_key_to_yojson key |> Identity.delivery_key_of_yojson |> expect_ok in
  check bool "same original connector event" true (Identity.delivery_key_equal key decoded);
  List.iter (fun other -> check bool "separate producer authority" false (Identity.delivery_key_equal key other))
    [Identity.Operation event_id; Identity.Workspace_message event_id; Identity.Fusion_run event_id];
  match Identity.delivery_key_of_yojson (`Assoc ["kind",`String "connector_message";
    "event_id",`String "original-attention-event"; "event_id",`String "changed"]) with
  | Error _ -> ()
  | Ok _ -> fail "duplicate connector original identity must be refused"
;;

let test_approval_lifecycle_roundtrip () =
  let approval_id =
    Identity.Request_id.of_string "appr_01typed" |> expect_ok
  in
  let key = Identity.Approval_lifecycle approval_id in
  let decoded =
    Identity.delivery_key_to_yojson key
    |> Identity.delivery_key_of_yojson
    |> expect_ok
  in
  check bool "approval lifecycle identity roundtrips" true
    (Identity.delivery_key_equal key decoded)
;;

let test_transcript_slot_roundtrip () =
  let binding = Identity.approval_input_binding ~approval_id:"approval-a"
      ~input_fingerprint:(String.make 64 'a') |> expect_ok in
  let slots =
    [ Identity.Accepted_user
    ; Identity.Tool_call
        { execution_id = Ids.Execution_id.of_string "exec-delivery-test"
        ; ordinal = 2
        }
    ; Identity.Tool_delivery { ordinal = 3 }
    ; Identity.Terminal_result
    ; Identity.Settled_failure
    ; Identity.Approval_resolution
    ; Identity.Approval_replay
    ; Identity.Approval_replay_correction
    ; Identity.Approval_continuation
    ; Identity.Autonomous_input_binding [ binding ]
    ]
  in
  List.iter
    (fun slot ->
       let decoded =
         Identity.transcript_slot_to_yojson slot
         |> Identity.transcript_slot_of_yojson
         |> expect_ok
       in
       check bool "transcript slot roundtrips" true
         (Identity.transcript_slot_equal slot decoded))
    slots;
  match
    Identity.transcript_slot_of_yojson
      (`Assoc
          [ "kind", `String "tool_call"
          ; "execution_id", `String "exec-delivery-test"
          ; "ordinal", `Int (-1)
          ])
  with
  | Error _ -> ()
  | Ok _ -> fail "negative tool ordinal was accepted"
;;

let test_tool_delivery_rejects_execution_identity () =
  match
    Identity.transcript_slot_of_yojson
      (`Assoc
          [ "kind", `String "tool_delivery"
          ; "execution_id", `String "provider-call"
          ; "ordinal", `Int 0
          ])
  with
  | Error _ -> ()
  | Ok _ -> fail "a delivery-only slot accepted an execution identity"
;;

let test_identity_rejects_schema_drift () =
  let reject label json decode =
    match decode json with
    | Error _ -> ()
    | Ok _ -> failf "%s was accepted" label
  in
  reject
    "unknown delivery identity"
    (`Assoc
        [ "kind", `String "unknown"
        ; "operation_id", `String "kmsg-unknown-test"
        ])
    Identity.delivery_key_of_yojson;
  reject
    "duplicate transcript field"
    (`Assoc
        [ "kind", `String "accepted_user"
        ; "kind", `String "accepted_user"
        ])
    Identity.transcript_slot_of_yojson
;;

(* The pair invariant lives in the decoder, so both durable readers inherit
   it. Half a pair answers no question: a key without a slot cannot say
   which row of the delivery it is, a slot without a key belongs to no
   delivery. *)
let test_provenance_pair_is_all_or_nothing () =
  let request_id = Identity.Request_id.of_string "kmsg-pair-test" |> expect_ok in
  let provenance =
    { Identity.delivery_key = Identity.Operation request_id
    ; transcript_slot = Identity.Accepted_user
    }
  in
  let fields = Identity.delivery_provenance_fields provenance in
  check int "the pair writes exactly two fields" 2 (List.length fields);
  (match Identity.delivery_provenance_of_fields fields with
   | Ok (Some decoded) ->
     check bool "the pair roundtrips" true
       (Identity.delivery_provenance_equal provenance decoded)
   | Ok None -> fail "a written pair decoded as absent"
   | Error error -> fail error);
  (match Identity.delivery_provenance_of_fields [ "id", `String "msg-1" ] with
   | Ok None -> ()
   | Ok (Some _) -> fail "a row with neither field decoded as present"
   | Error error -> failf "a row with neither field was rejected: %s" error);
  let reject label fields =
    match Identity.delivery_provenance_of_fields fields with
    | Error _ -> ()
    | Ok _ -> failf "%s was accepted" label
  in
  reject
    "delivery_key without transcript_slot"
    (List.filter (fun (name, _) -> name = "delivery_key") fields);
  reject
    "transcript_slot without delivery_key"
    (List.filter (fun (name, _) -> name = "transcript_slot") fields);
  reject
    "pair carrying an undecodable delivery_key"
    [ "delivery_key", `Assoc [ "kind", `String "direct_request" ]
    ; "transcript_slot", Identity.transcript_slot_to_yojson Identity.Accepted_user
    ]
;;

let test_autonomous_input_wire () =
  let owner = Ids.Turn_ref.make ~trace_id:"trace-fixture" ~absolute_turn:7 in
  let key = Identity.Autonomous_turn owner in
  check bool "actual turn key survives the wire" true
    (Identity.delivery_key_equal key
       (Identity.delivery_key_to_yojson key |> Identity.delivery_key_of_yojson |> expect_ok));
  let input id digest = `Assoc
    [ "approval_id", `String id; "input_fingerprint", `String digest ] in
  let first = input "approval-a" (String.make 64 'a')
  and second = input "approval-b" (String.make 64 'b') in
  let slot inputs = `Assoc [ "kind", `String "autonomous_input_binding"; "inputs", `List inputs ] in
  let decode values = Identity.transcript_slot_of_yojson (slot values) in
  let ordered = decode [ first; second ] |> expect_ok in
  let reversed = decode [ second; first ] |> expect_ok in
  check bool "canonical source order remains part of identity" false
    (Identity.transcript_slot_equal ordered reversed);
  List.iter (fun values -> match decode values with
    | Error _ -> () | Ok _ -> fail "invalid canonical input vector was accepted")
    [ []; [ first; first ]; [ input "approval-a" "bad-digest" ]
    ; [ input "approval-a" (String.make 64 'A') ]; [ input "bad id" (String.make 64 'a') ] ]
;;

(* An operator's reply owns one stored row: an assistant row the Owner
   spoke, outside every turn. *)
let test_operator_reply_row () =
  let module Rules = Masc.Keeper_chat_store_delivery_rules in
  let key = Identity.Operator_reply (Identity.Request_id.of_string "discord-reply-1" |> expect_ok) in
  let decoded = Identity.delivery_key_to_yojson key |> Identity.delivery_key_of_yojson |> expect_ok in
  check bool "operator reply identity roundtrips" true (Identity.delivery_key_equal key decoded);
  check bool "it is an operator reply" true (Identity.is_operator_reply key);
  let provenance = { Identity.delivery_key = key; transcript_slot = Identity.Terminal_result } in
  let row ?(role = "assistant") ?(authority = "owner") extra =
    ("role", `String role) :: ("speaker_authority", `String authority) :: extra
  in
  let valid fields = Result.is_ok (Rules.validate_delivery_fields ~provenance fields) in
  check bool "an Owner assistant row with no turn" true (valid (row []));
  check bool "not inside a turn" false (valid (row [ "turn_ref", `String "trace-a#1" ]));
  check bool "spoken by the Owner" false (valid (row ~authority:"external" []));
  check bool "an assistant row" false (valid (row ~role:"request_failure" []));
  check bool "only its sent row" false
    (Result.is_ok
       (Rules.validate_delivery_slot_owner { provenance with transcript_slot = Identity.Accepted_user }))
;;

let test_delivery_key_order_respects_identity () =
  let request value = Identity.Request_id.of_string value |> expect_ok in
  let checkpoint trace turn digest =
    let trace_id = Keeper_id.Trace_id.of_string trace |> expect_ok in
    Keeper_checkpoint_ref.of_persisted ~trace_id
      ~turn_count:turn ~sha256:(String.make 64 digest) |> Result.get_ok
  in
  let keys =
    List.concat_map (fun id ->
      let operation_id = request id in
      [ Identity.Operation operation_id; Identity.Fusion_run operation_id
      ; Identity.Workspace_message operation_id; Identity.Connector_message operation_id
      ; Identity.Approval_lifecycle operation_id; Identity.Operator_reply operation_id
      ; Identity.Autonomous_turn (Ids.Turn_ref.make ~trace_id:id ~absolute_turn:1)
      ; Identity.Autonomous_turn (Ids.Turn_ref.make ~trace_id:id ~absolute_turn:2)
      ; Identity.Operation_native { operation_id; continuation_id = request "first" }
      ; Identity.Operation_native { operation_id; continuation_id = request "second" }
      ] @ List.map (fun checkpoint -> Identity.Operation_checkpoint { operation_id; checkpoint })
        [ checkpoint "trace-a" 1 'a'; checkpoint "trace-b" 1 'a'
        ; checkpoint "trace-a" 2 'a'; checkpoint "trace-a" 1 'b' ])
      [ "delivery-a"; "delivery-b" ]
  in
  List.iter (fun left -> List.iter (fun right ->
    check bool "set equality matches typed delivery identity"
      (Identity.delivery_key_equal left right) (Identity.delivery_key_compare left right = 0);
    check int "order is antisymmetric" 0
      (Int.compare (Identity.delivery_key_compare left right) 0
       + Int.compare (Identity.delivery_key_compare right left) 0)) keys) keys
;;

let () =
  run
    "keeper chat delivery identity"
    [ ( "identity"
      , [ test_case "operation roundtrip" `Quick test_operation_roundtrip
        ; test_case "delivery ordering respects identity" `Quick test_delivery_key_order_respects_identity
        ; test_case "operator reply row" `Quick test_operator_reply_row
        ; test_case "native operation roundtrip" `Quick test_native_operation_roundtrip
        ; test_case
            "Fusion run roundtrip"
            `Quick
            test_fusion_roundtrip
        ; test_case "connector original identity" `Quick test_connector_original_identity
        ; test_case
            "approval lifecycle roundtrip"
            `Quick
            test_approval_lifecycle_roundtrip
        ; test_case
            "transcript slots roundtrip"
            `Quick
            test_transcript_slot_roundtrip
        ; test_case "autonomous input wire identity" `Quick test_autonomous_input_wire
        ; test_case
            "schema drift fails closed"
            `Quick
            test_identity_rejects_schema_drift
        ; test_case
            "delivery-only slot rejects execution identity"
            `Quick
            test_tool_delivery_rejects_execution_identity
        ; test_case
            "provenance pair is all or nothing"
            `Quick
            test_provenance_pair_is_all_or_nothing
        ] )
    ]
;;

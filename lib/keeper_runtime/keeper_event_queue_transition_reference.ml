let digest fields =
  `Assoc (("schema", `String "keeper.event_queue.transition_ref.v1") :: fields)
  |> Yojson.Safe.to_string
  |> Agent_core_sha256.digest_string
  |> Agent_core_sha256.to_hex
;;

let cancellation (request : (string, int64) Keeper_compact_cancellation_laws.request) =
  digest
    [ "kind", `String "cancel"
    ; "source_ref", `String request.source
    ; "source_incarnation", `Intlit (Int64.to_string request.incarnation)
    ; "operator_operation_id", `String request.operation
    ; "reason", `String request.reason
    ]
;;

let transfer ~source_ref ~source_incarnation ~operator_operation_id
      ~from_keeper ~to_keeper ~target_trace_id =
  digest
    [ "kind", `String "transfer"
    ; "source_ref", `String source_ref
    ; "source_incarnation", `Intlit (Int64.to_string source_incarnation)
    ; "operator_operation_id", `String operator_operation_id
    ; "from_keeper", `String from_keeper
    ; "to_keeper", `String to_keeper
    ; "target_trace_id", `String (Keeper_id.Trace_id.to_string target_trace_id)
    ]
;;

type terminal_kind = Fusion | Hitl | Turn

let terminal ~source_ref ~source_incarnation ~operator_operation_id receipt =
  let kind =
    match receipt with Fusion -> "fusion" | Hitl -> "hitl" | Turn -> "turn_completed"
  in
  digest
    [ "kind", `String "source_terminal"
    ; "source_ref", `String source_ref
    ; "source_incarnation", `Intlit (Int64.to_string source_incarnation)
    ; "operator_operation_id", `String operator_operation_id
    ; "source_receipt_kind", `String kind
    ]
;;

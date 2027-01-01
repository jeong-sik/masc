type t =
  { agent : string
  ; key : Cost_ledger.inference_key
  ; day : string
  ; payload : Yojson.Safe.t
  }

let of_json payload =
  let open Result.Syntax in
  let* row = Cost_ledger.of_json payload
    |> Result.map_error Cost_ledger.decode_error_to_string in
  match row.usage_projection, Cost_ledger.inference_key row with
  | (Resolved_delta | Resolved_attempt_delta _), Some key ->
    Ok { agent = row.agent; key; day = Jsonl_writer.day_key ~ts:row.ts_unix; payload }
  | (Resolved_delta | Resolved_attempt_delta _), None | Raw_observation _, _ ->
    Error "expected an automatic resolved cost row"
;;

let covers receipt (turn : Cost_ledger.inference_identity) =
  let covered = match receipt.key with
    | Turn_inference key | Attempt_inference { turn = key; _ } -> key
  in
  String.equal covered.trace_id turn.trace_id && covered.keeper_turn_id = turn.keeper_turn_id
;;

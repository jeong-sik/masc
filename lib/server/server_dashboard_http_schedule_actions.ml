open Result.Syntax

(* A missing, duplicated or misspelled selector must never become a bulk
   deletion. The two ids together still name a single terminal request. *)
let scope_of_target target =
  match Uri.query (Uri.of_string target) with
  | [ "scope", [ "all_terminal" ] ] -> Ok Schedule_store.All_terminal
  | [ "schedule_id", [ schedule_id ]; "schedule_instance_id", [ instance_id ] ]
  | [ "schedule_instance_id", [ instance_id ]; "schedule_id", [ schedule_id ] ]
    when String.trim schedule_id <> "" && String.trim instance_id <> "" ->
    Ok (Schedule_store.Selected_terminal { schedule_id; instance_id })
  | _ ->
    Error "Specify scope=all_terminal or exactly one schedule_id and schedule_instance_id"
;;

let receipt_json (receipt : Schedule_store.prune_receipt) =
  let selection =
    match receipt.selection with
    | All_terminal -> [ "scope", `String "all_terminal" ]
    | Selected_terminal { schedule_id; instance_id } ->
      [ "scope", `String "selected"
      ; "schedule_id", `String schedule_id
      ; "schedule_instance_id", `String instance_id
      ]
  in
  `Assoc
    ([ "ok", `Bool true
     ; "pruned_count", `Int receipt.pruned_count
     ; "pruned_wake_count", `Int receipt.pruned_wake_count
     ] @ selection)
;;

let prune_request_http_json ~config ~operator_name ~target =
  if String.trim operator_name = "" then Error "authenticated operator is required"
  else
    let* scope = scope_of_target target in
    match Schedule_service.prune ~scope config with
    | Error error -> Error (Schedule_service.service_error_to_string error)
    | Ok (_, receipt) -> Ok (receipt_json receipt)
;;

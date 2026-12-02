let prune ~config ~operator_name selection : (Yojson.Safe.t, string) result =
  let operator_name = String.trim operator_name in
  if String.equal operator_name ""
  then Error "authenticated operator is required"
  else
    match Schedule_service.prune ?selection config with
    | Error error -> Error (Schedule_service.service_error_to_string error)
    | Ok (_, count) ->
      Ok (`Assoc [ "ok", `Bool true; "pruned_count", `Int count ])
;;

let prune_http_json ~config ~operator_name = prune ~config ~operator_name None

let prune_request_http_json ~config ~operator_name ~target =
  let query = Uri.of_string target |> Uri.query in
  let fields name =
    List.filter_map
      (fun (key, values) -> if String.equal key name then Some values else None)
      query
  in
  match fields "schedule_id", fields "schedule_instance_id" with
  | [], [] -> prune_http_json ~config ~operator_name
  | [ [ schedule_id ] ], [ [ instance_id ] ]
    when String.trim schedule_id <> "" && String.trim instance_id <> "" ->
    prune ~config ~operator_name (Some (schedule_id, instance_id))
  | _ -> Error "schedule_id and schedule_instance_id are both required for a selected deletion"
;;

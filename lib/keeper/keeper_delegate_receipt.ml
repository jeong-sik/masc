type admission = New | Existing

type t =
  { target : string
  ; operation_id : string
  ; admission : admission
  }

let object_fields = function
  | `Assoc fields ->
    let keys = List.map fst fields in
    if List.length keys = List.length (List.sort_uniq String.compare keys)
    then Some fields
    else None
  | _ -> None
;;

let of_result ~input ~output =
  let open Option.Syntax in
  let* fields =
    match Yojson.Safe.from_string output with
    | json -> object_fields json
    | exception Yojson.Json_error _ -> None
  in
  let field name = List.assoc_opt name fields in
  let* admission, operation_id =
    match field "existing", field "state", field "queued_count", field "operation_id" with
    | Some (`Bool existing), Some (`String state), Some (`Int n), Some (`String id)
      when n >= 0 && Result.is_ok (Keeper_chat_operation.State_name.of_label state) ->
      let* id = Keeper_chat_operation.Operation_id.of_string id |> Result.to_option in
      Some ((if existing then Existing else New), id)
    | _ -> None
  in
  let* request =
    match input with
    | None -> Some []
    | Some json -> object_fields json
  in
  let* target =
    match List.assoc_opt "target" request, field "target_keeper" with
    | Some (`String name), Some (`String peer) when String.equal name peer -> Some name
    | Some (`String name), None | None, Some (`String name) -> Some name
    | _ -> None
  in
  let* target = Keeper_id.Keeper_name.of_string target |> Result.to_option in
  Some
    { target = Keeper_id.Keeper_name.to_string target
    ; operation_id = Keeper_chat_operation.Operation_id.to_string operation_id
    ; admission
    }
;;

let of_ledger row =
  let open Option.Syntax in
  let* fields = object_fields row in
  let* kind = Option.bind (Safe_ops.json_string_opt "record_kind" row) Keeper_tool_call_row.record_kind_of_string in
  let* tool = Option.bind (Safe_ops.json_string_opt "tool" row) Keeper_tool_name.of_string in
  match kind, tool, Tool_result.recorded_call_outcome row with
  | Keeper_tool_call_row.Tool_call, Keeper_tool_name.Keeper_delegate, Recorded_succeeded
    when not (List.mem_assoc "truncated_to" fields) ->
    let* output = Safe_ops.json_string_opt "output" row in
    (* A bounded string preview is never a request. The receipt must then
       identify its target itself. A retained request must agree with it. *)
    let input = match List.assoc_opt "input" fields with
      | Some (`String _) -> None
      | other -> other
    in
    of_result ~input ~output
  | _ -> None
;;

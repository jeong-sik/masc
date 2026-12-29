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

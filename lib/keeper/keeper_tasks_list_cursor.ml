type page_key =
  { priority : int
  ; created_at : string
  ; id : string
  }

type filter =
  { lifecycle : Keeper_tasks_list_query.lifecycle_filter
  ; projection : string
  ; selection : Keeper_tasks_list_query.t
  }

type t =
  { after : page_key
  ; filter : filter
  }

type error =
  | Cursor_unparseable
  | Cursor_missing_lifecycle_status
  | Cursor_filter_mismatch of
      { cursor : filter
      ; call : filter
      }

let compare_key left right =
  match Int.compare left.priority right.priority with
  | 0 ->
    (match String.compare left.created_at right.created_at with
     | 0 -> String.compare left.id right.id
     | order -> order)
  | order -> order
;;

let filter_to_yojson filter =
  `Assoc
    [ "lifecycle", Keeper_tasks_list_query.lifecycle_filter_to_yojson filter.lifecycle
    ; "projection", `String filter.projection
    ; "selection", Keeper_tasks_list_query.to_yojson filter.selection
    ]
;;

let to_yojson cursor =
  `Assoc
    [ ( "after"
      , `Assoc
          [ "priority", `Int cursor.after.priority
          ; "created_at", `String cursor.after.created_at
          ; "id", `String cursor.after.id
          ] )
    ; "filter", filter_to_yojson cursor.filter
    ]
;;

let to_string cursor =
  Base64.encode_string
    ~pad:false
    ~alphabet:Base64.uri_safe_alphabet
    (Yojson.Safe.to_string (to_yojson cursor))
;;

let filter_of_yojson = function
  | `Assoc fields ->
    (match List.sort (fun (left, _) (right, _) -> String.compare left right) fields with
     | ["lifecycle", lifecycle; "projection", `String projection; "selection", selection] ->
       (match Keeper_tasks_list_query.lifecycle_filter_of_yojson lifecycle,
              Keeper_tasks_list_query.of_args selection with
        | Some lifecycle, Ok selection -> Some { lifecycle; projection; selection }
        | None, _ | _, Error _ -> None)
     | _ -> None)
  | _ -> None
;;

let page_key_of_yojson json =
  match
    Json_util.assoc_member_opt "priority" json,
    Json_util.assoc_member_opt "created_at" json,
    Json_util.assoc_member_opt "id" json
  with
  | Some (`Int priority), Some (`String created_at), Some (`String id) ->
    Some { priority; created_at; id }
  | _ -> None
;;

let filter_equal left right =
  Keeper_tasks_list_query.lifecycle_filter_equal left.lifecycle right.lifecycle
  && String.equal left.projection right.projection
  && Keeper_tasks_list_query.equal left.selection right.selection
;;

let parse_filter = function
  | None -> Error Cursor_unparseable
  | Some json ->
    (match Json_util.assoc_member_opt "lifecycle" json with
     | Some (`Assoc ["kind", `String "status"]) -> Error Cursor_missing_lifecycle_status
     | _ ->
       match filter_of_yojson json with
       | Some filter -> Ok filter
       | None -> Error Cursor_unparseable)
;;

let of_string ~call raw =
  let decoded =
    match Base64.decode ~pad:false ~alphabet:Base64.uri_safe_alphabet raw with
    | Ok text -> (try Some (Yojson.Safe.from_string text) with Yojson.Json_error _ -> None)
    | Error (`Msg _) -> None
  in
  match decoded with
  | None -> Error Cursor_unparseable
  | Some json ->
    (match
       Option.bind (Json_util.assoc_member_opt "after" json) page_key_of_yojson,
       parse_filter (Json_util.assoc_member_opt "filter" json)
     with
     | Some after, Ok filter ->
       if filter_equal filter call
       then Ok { after; filter }
       else Error (Cursor_filter_mismatch { cursor = filter; call })
     | Some _, Error error -> Error error
     | None, _ -> Error Cursor_unparseable)
;;

let error_kind_to_string = function
  | Cursor_unparseable | Cursor_missing_lifecycle_status -> "cursor_unparseable"
  | Cursor_filter_mismatch _ -> "cursor_filter_mismatch"
;;

let rejection_json error =
  `Assoc
    ([ "ok", `Bool false
     ; "field", `String "cursor"
     ; "error_kind", `String (error_kind_to_string error)
     ]
     @
     match error with
     | Cursor_unparseable -> []
     | Cursor_missing_lifecycle_status -> [ "detail", `String "missing filter.lifecycle.status" ]
     | Cursor_filter_mismatch { cursor; call } ->
       [ "cursor_filter", filter_to_yojson cursor; "call_filter", filter_to_yojson call ])
;;

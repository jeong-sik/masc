open Keeper_msg_async_types
open Result.Syntax

let record_schema_version = 6

let opened_to_string = function
  | Queued -> "queued"
  | Running -> "running"
;;

let ending_to_string = function
  | Answered { disposition = Tool_result.Completed (); output = _ } -> "done"
  | Answered { disposition = Tool_result.Deferred (); output = _ } -> "deferred"
  | Answered { disposition = Tool_result.Failed (); output = _ } -> "error"
  | Never_started _ -> "never_started"
  | Cut_off _ -> "cut_off"
;;

let access_rejection_to_json = function
  | Invalid_base_path { reason } ->
    `Assoc
      [ "error", `String "invalid_base_path"
      ; "message", `String reason
      ]
  | Invalid_caller ->
    `Assoc
      [ "error", `String "invalid_caller"
      ; ( "message"
        , `String "caller identity must be non-empty and free of surrounding whitespace" )
      ]
  | Invalid_request_id ->
    `Assoc
      [ "error", `String "invalid_request_id"
      ; "message", `String "request_id contains invalid characters or length"
      ]
  | Caller_mismatch ->
    `Assoc
      [ "error", `String "request_caller_mismatch"
      ; "message", `String "request does not belong to the authenticated caller"
      ]
;;

let submit_error_to_json = function
  | Submit_lane_unavailable { lane; wait_budget_sec } ->
    `Assoc
      [ "error", `String "lane_unavailable"
      ; "lane", `String lane
      ; "wait_budget_sec", `Float wait_budget_sec
      ; ( "message"
        , `String
            (Printf.sprintf
               "keeper_msg %s lane admission exceeded the %.3fs budget; a prior durable write is still in progress or hung"
               lane
               wait_budget_sec) )
      ]
  | Submit_rejected rejection -> access_rejection_to_json rejection
  | Submit_invalid_keeper_name { reason } ->
    `Assoc
      [ "error", `String "invalid_keeper_name"
      ; "message", `String reason
      ]
  | Submit_invalid_request_context { reason } ->
    `Assoc
      [ "error", `String "invalid_request_context"
      ; "message", `String reason
      ]
  | Initial_persistence_failed { reason } ->
    `Assoc
      [ "error", `String "request_persistence_failed"
      ; "message", `String reason
      ]
  | Background_switch_unavailable { reason } ->
    `Assoc
      [ "error", `String "background_switch_unavailable"
      ; "message", `String reason
      ]
  | Background_fork_failed { reason } ->
    `Assoc
      [ "error", `String "request_background_start_failed"
      ; "message", `String reason
      ]
;;

let common_fields ~status (record : _ record) =
  [ "schema_version", `Int record_schema_version
  ; "request_id", `String record.request_id
  ; "keeper_name", `String (Keeper_id.Keeper_name.to_string record.keeper_name)
  ; "base_path", `String record.base_path
  ; "submitted_by", `String record.submitted_by
  ; ( "request_context"
    , Option.fold ~none:`Null ~some:(fun fields -> `Assoc fields) record.request_context )
  ; "status", `String status
  ; "submitted_at", `Float record.submitted_at
  ]
;;

let opened_to_json (record : opened record) : Yojson.Safe.t =
  `Assoc (common_fields ~status:(opened_to_string record.state) record)
;;

(* [ok] says again what the status says. The records written so far have it. *)
let answered_ok : (unit, unit, unit) Tool_result.disposition -> bool = function
  | Tool_result.Completed () | Tool_result.Deferred () -> true
  | Tool_result.Failed () -> false
;;

(* An output that is text is in [body], any other one is in [data]. *)
let ending_fields = function
  | Answered { disposition; output } ->
    let output =
      match output with
      | `String text -> "body", `String text
      | ( `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null ) as data ->
        "data", data
    in
    [ "ok", `Bool (answered_ok disposition); output ]
  | Never_started { reason } | Cut_off { reason } -> [ "reason", `String reason ]
;;

let ended_to_json (record : ended record) : Yojson.Safe.t =
  let { ending; completed_at } = record.state in
  `Assoc
    (common_fields ~status:(ending_to_string ending) record
     @ [ "completed_at", `Float completed_at ]
     @ ending_fields ending)
;;

let normalize_request_context request_context =
  let rec normalize_json path (json : Yojson.Safe.t) =
    match json with
    | `Assoc fields ->
      let* fields = normalize_fields path fields in
      Ok (`Assoc fields)
    | `List values ->
      let rec normalize_values index normalized = function
        | [] -> Ok (`List (List.rev normalized))
        | value :: rest ->
          let* value = normalize_json (string_of_int index :: path) value in
          normalize_values (index + 1) (value :: normalized) rest
      in
      normalize_values 0 [] values
    | `Intlit literal ->
      (match Yojson.Safe.from_string literal with
       | (`Int _ | `Intlit _) as value -> Ok value
       | _ -> Error "request_context Intlit must contain a JSON integer"
       | exception Yojson.Json_error _ ->
         Error "request_context Intlit must contain a JSON integer")
    | `Float value when Float.is_finite value -> Ok (`Float value)
    | `Float _ -> Error "request_context float must be finite"
    | (`Null | `Bool _ | `Int _ | `String _) as value ->
      Ok value
  and normalize_fields path fields =
    let rec normalize seen normalized = function
      | [] ->
        Ok (List.sort (fun (left, _) (right, _) -> String.compare left right) normalized)
      | (name, value) :: rest ->
        if List.mem name seen
        then
          Error
            (Printf.sprintf
               "request_context contains duplicate field %S at %s"
               name
               (String.concat "." (List.rev path)))
        else
          let* value = normalize_json (name :: path) value in
          normalize (name :: seen) ((name, value) :: normalized) rest
    in
    normalize [] [] fields
  in
  match request_context with
  | None -> Ok None
  | Some fields ->
    let* fields = normalize_fields [ "request_context" ] fields in
    Ok (Some fields)
;;

let same_run (left : _ record) (right : _ record) =
  String.equal left.request_id right.request_id
  && Keeper_id.Keeper_name.equal left.keeper_name right.keeper_name
  && String.equal left.base_path right.base_path
  && String.equal left.submitted_by right.submitted_by
  && left.request_context = right.request_context
  && Float.equal left.submitted_at right.submitted_at
;;

let string_member name json =
  match Json_util.assoc_member_opt name json with
  | Some (`String value) -> Some value
  | _ -> None
;;

let float_member name json =
  match Json_util.assoc_member_opt name json with
  | Some (`Float value) -> Some value
  | Some (`Int value) -> Some (float_of_int value)
  | _ -> None
;;

let bool_member name json =
  match Json_util.assoc_member_opt name json with
  | Some (`Bool value) -> Some value
  | _ -> None
;;

let int_member name json =
  match Json_util.assoc_member_opt name json with
  | Some (`Int value) -> Some value
  | _ -> None
;;

let required_string name json =
  match string_member name json with
  | Some value -> Ok value
  | None -> Error (Printf.sprintf "record is missing required string field %S" name)
;;

let required_float name json =
  match float_member name json with
  | Some value -> Ok value
  | None -> Error (Printf.sprintf "record is missing required numeric field %S" name)
;;

let required_bool name json =
  match bool_member name json with
  | Some value -> Ok value
  | None -> Error (Printf.sprintf "record is missing required boolean field %S" name)
;;

let validate_record_fields ~state_fields json =
  let allowed =
    [ "schema_version"
    ; "request_id"
    ; "keeper_name"
    ; "base_path"
    ; "submitted_by"
    ; "request_context"
    ; "status"
    ; "submitted_at"
    ]
    @ state_fields
  in
  match json with
  | `Assoc fields ->
    let rec loop seen = function
      | [] -> Ok ()
      | (name, _) :: rest ->
        if List.mem name seen
        then Error (Printf.sprintf "record contains duplicate field %S" name)
        else if not (List.mem name allowed)
        then Error (Printf.sprintf "record contains unsupported field %S" name)
        else loop (name :: seen) rest
    in
    loop [] fields
  | _ -> Error "record must be a JSON object"
;;

(* [state_of_status] reads the state that the status names, and says which
   fields of the record belong to that state. *)
let record_of_json ~state_of_status ~base_path ~request_id:expected_request_id json =
  let* schema_version =
    match int_member "schema_version" json with
    | Some version -> Ok version
    | None -> Error "record is missing required integer field \"schema_version\""
  in
  let* () =
    if Int.equal schema_version record_schema_version
    then Ok ()
    else
      Error
        (Printf.sprintf
           "unsupported keeper_msg request schema_version=%d (expected: %d)"
           schema_version
           record_schema_version)
  in
  let* request_id = required_string "request_id" json in
  let* () =
    if String.equal request_id expected_request_id
    then Ok ()
    else
      Error
        (Printf.sprintf
           "record request_id %S does not match filename request_id %S"
           request_id
           expected_request_id)
  in
  let* keeper_name = required_string "keeper_name" json in
  let* keeper_name = Keeper_id.Keeper_name.of_string keeper_name in
  let* persisted_base_path = required_string "base_path" json in
  let* submitted_by = required_string "submitted_by" json in
  let* request_context =
    match Json_util.assoc_member_opt "request_context" json with
    | Some `Null -> Ok None
    | Some (`Assoc fields) -> normalize_request_context (Some fields)
    | Some _ -> Error "record request_context must be an object or null"
    | None -> Error "record is missing required field \"request_context\""
  in
  let* () =
    let trimmed = String.trim submitted_by in
    if String.equal trimmed "" || not (String.equal submitted_by trimmed)
    then Error "record submitted_by is not a canonical caller identity"
    else Ok ()
  in
  let* () =
    if String.equal persisted_base_path base_path
    then Ok ()
    else Error "record base_path identity does not match request store root"
  in
  let* status = required_string "status" json in
  let* submitted_at = required_float "submitted_at" json in
  let* state, state_fields = state_of_status status json in
  let* () = validate_record_fields ~state_fields json in
  Ok
    { request_id
    ; keeper_name
    ; base_path = persisted_base_path
    ; submitted_by
    ; request_context
    ; submitted_at
    ; state
    }
;;

let opened_of_status status (_ : Yojson.Safe.t) =
  match status with
  | "queued" -> Ok (Queued, [])
  | "running" -> Ok (Running, [])
  | other -> Error (Printf.sprintf "status %S is not one of an open run" other)
;;

let ended_of_status status json =
  let* completed_at = required_float "completed_at" json in
  let answered disposition =
    let* ok = required_bool "ok" json in
    let* () =
      if Bool.equal ok (answered_ok disposition)
      then Ok ()
      else Error (Printf.sprintf "record status %S disagrees with ok=%b" status ok)
    in
    let* output =
      match Json_util.assoc_member_opt "data" json with
      | Some data -> Ok data
      | None -> required_string "body" json |> Result.map (fun text -> `String text)
    in
    Ok
      ( { ending = Answered { disposition; output }; completed_at }
      , [ "completed_at"; "ok"; "body"; "data" ] )
  in
  let unanswered ending =
    let* reason = required_string "reason" json in
    Ok ({ ending = ending reason; completed_at }, [ "completed_at"; "reason" ])
  in
  match status with
  | "done" -> answered (Tool_result.Completed ())
  | "deferred" -> answered (Tool_result.Deferred ())
  | "error" -> answered (Tool_result.Failed ())
  | "never_started" -> unanswered (fun reason -> Never_started { reason })
  | "cut_off" -> unanswered (fun reason -> Cut_off { reason })
  | other -> Error (Printf.sprintf "status %S is not an end of a run" other)
;;

let opened_of_json ~base_path ~request_id json =
  record_of_json ~state_of_status:opened_of_status ~base_path ~request_id json
;;

let ended_of_json ~base_path ~request_id json =
  record_of_json ~state_of_status:ended_of_status ~base_path ~request_id json
;;

let background_context_key = "execute_background"
let background_origin_field = "origin"

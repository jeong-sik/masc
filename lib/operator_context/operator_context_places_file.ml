(* See the interface. *)

type error =
  | Rejected of Operator_context_places.error
  | Store_failed of { path : string; detail : string }

let key_text = function
  | Operator_context_places.Name -> "name"
  | Operator_context_places.Latitude -> "latitude"
  | Operator_context_places.Longitude -> "longitude"
  | Operator_context_places.Radius_m -> "radius_m"
;;

let rejection_to_string = function
  | Operator_context_places.Not_toml { parser_message } -> "not TOML: " ^ parser_message
  | Operator_context_places.Unknown_top_level_key { key } ->
    Printf.sprintf "unknown top-level key %S" key
  | Operator_context_places.Not_a_place_list -> "place is not a list of tables"
  | Operator_context_places.Unknown_key { entry; key } ->
    Printf.sprintf "place %d: unknown key %S" entry key
  | Operator_context_places.Missing_key { entry; key } ->
    Printf.sprintf "place %d: missing %s" entry (key_text key)
  | Operator_context_places.Wrong_type { entry; key } ->
    Printf.sprintf "place %d: %s has the wrong type" entry (key_text key)
  | Operator_context_places.Empty_name { entry } -> Printf.sprintf "place %d: empty name" entry
  | Operator_context_places.Duplicate_name { name } -> Printf.sprintf "two places named %S" name
  | Operator_context_places.Out_of_range { entry; key } ->
    Printf.sprintf "place %d: %s is out of range" entry (key_text key)
;;

let error_to_string = function
  | Rejected rejection -> "places file refused: " ^ rejection_to_string rejection
  | Store_failed { path; detail } ->
    Printf.sprintf "places file %s could not be read or written: %s" path detail
;;

(* The transaction's value, or why it failed: a folder or file that cannot be
   opened raises, and those come back as values too. *)
let run ~path decide =
  match Fs_compat.update_private_file_durable_locked_result path decide with
  | exception Sys_error detail -> Error (Store_failed { path; detail })
  | exception Unix.Unix_error (code, operation, argument) ->
    Error
      (Store_failed
         { path
         ; detail = Printf.sprintf "%s(%s): %s" operation argument (Unix.error_message code)
         })
  | Fs_compat.Private_file_succeeded value -> value
  | Fs_compat.Private_file_succeeded_with_cleanup_failure { value; cleanup_failure } ->
    Log.Misc.warn "places file %s: descriptor cleanup failed: %s" path
      (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure);
    value
  | Fs_compat.Private_file_failed error ->
    Error (Store_failed { path; detail = Fs_compat.durable_append_error_to_string error })
  | Fs_compat.Private_file_failed_with_cleanup_failure { error; cleanup_failure } ->
    Error
      (Store_failed
         { path
         ; detail =
             Fs_compat.durable_append_error_to_string error ^ "; "
             ^ Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure
         })
;;

let parsed existing = Result.map_error (fun error -> Rejected error) (Operator_context_places.parse existing)

let list ~path = run ~path (fun existing -> None, parsed existing)

let save ~path place =
  run ~path (fun existing ->
    match parsed existing with
    | Error error -> None, Error error
    | Ok places ->
      let places, replaced = Operator_context_places.upsert place places in
      Some (Operator_context_places.encode places), Ok replaced)
;;

let delete ~path ~name =
  run ~path (fun existing ->
    match parsed existing with
    | Error error -> None, Error error
    | Ok places -> (
      match Operator_context_places.remove ~name places with
      | None -> None, Ok false
      | Some places -> Some (Operator_context_places.encode places), Ok true))
;;

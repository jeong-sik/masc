type t = {keeper:string; revision:Agent_core_sha256.t}
open Result.Syntax
let protect f = try f () with
  | Sys_error message -> Error message
  | Unix.Unix_error (error, call, _) -> Error (call ^ ": " ^ Unix.error_message error)
  | Yojson.Json_error message -> Error message
let canonical path = Filename.concat (Unix.realpath (Filename.dirname path)) (Filename.basename path)
let dirname = "declaration-owners"

let identity ~root ~source_path =
  let root = canonical root and source_path = canonical source_path in
  let path = Filename.concat root (Filename.concat dirname
    (Lane_addon_store.digest source_path ^ ".jsonl")) in
  root, source_path, path
let admits owner ~source_revision = Agent_core_sha256.equal owner.revision source_revision
let permits owner ~keeper ~source_revision =
  String.equal owner.keeper keeper && admits owner ~source_revision
let digest = function
  | `String value ->
      Agent_core_sha256.of_hex value |> Result.map_error (fun (_ : Agent_core_sha256.hex_error) ->
        "invalid declaration ownership source revision")
  | _ -> Error "invalid declaration ownership source revision"
(* One row is the whole decision: the owner it names, or nobody. *)
let encode ~root ~source_path owner =
  let keeper, revision = match owner with
    | Some owner -> `String owner.keeper, `String (Agent_core_sha256.to_hex owner.revision)
    | None -> `Null, `Null in
  Yojson.Safe.to_string (`Assoc ["root",`String root; "source_path",`String source_path;
    "keeper",keeper; "revision",revision]) ^ "\n"
let decode_row ~root ~source_path row = match Yojson.Safe.from_string row with
  | exception Yojson.Json_error message -> Error message
  | `Assoc fields when List.sort String.compare (List.map fst fields)
      = ["keeper";"revision";"root";"source_path"] ->
      if List.assoc "root" fields <> `String root
         || List.assoc "source_path" fields <> `String source_path
      then Error "a row names another declaration"
      else (match List.assoc "keeper" fields, List.assoc "revision" fields with
       | `Null, `Null -> Ok None
       | `String keeper, revision when String.trim keeper <> "" ->
           let* revision = digest revision in Ok (Some {keeper;revision})
       | _ -> Error "a row names neither an owner nor nobody")
  | _ -> Error "a row has another shape than this build writes"
let incomplete = "the last row is incomplete"
let unreadable ~path message =
  Printf.sprintf "declaration ownership record %s: %s" path message
let decode ~path ~root ~source_path bytes =
  let rec loop owner = function
    | [""] -> Ok owner
    | [] -> Error incomplete
    | row :: rest -> let* owner = decode_row ~root ~source_path row in loop owner rest in
  (if bytes = "" then Ok None else loop None (String.split_on_char '\n' bytes))
  |> Result.map_error (unreadable ~path)
let cleanup failure = Fs_compat.private_jsonl_operation_failure_to_string failure
let read ~root ~source_path = protect (fun () ->
  let root, source_path, path = identity ~root ~source_path in
  match Fs_compat.read_private_jsonl_rows_locked_result path with
  | Fs_compat.Private_file_succeeded Fs_compat.Private_jsonl_rows.Rows_missing -> Ok None
  | Private_file_succeeded (Rows_present {rows;rows_end;end_offset}) ->
      if rows_end <> end_offset then Error (unreadable ~path incomplete)
      else decode ~path ~root ~source_path rows
  | Private_file_failed error -> Error (Fs_compat.Private_jsonl_rows.error_to_string error)
  | Private_file_succeeded_with_cleanup_failure {cleanup_failure;_}
  | Private_file_failed_with_cleanup_failure {cleanup_failure;_} -> Error (cleanup cleanup_failure))
(* The row to append so that the ledger says [next], or none when it does. *)
let append ~path ~root ~source_path next bytes =
  match decode ~path ~root ~source_path bytes with
  | Error message -> None, Error message
  | Ok current ->
      (if current = next then None else Some (encode ~root ~source_path next)), Ok ()
let assign ~root ~source_path ~keeper ~source_revision = protect (fun () ->
  let root, source_path, path = identity ~root ~source_path in
  let transaction = Fs_compat.update_private_file_durable_locked_result path
    (append ~path ~root ~source_path (Some {keeper;revision=source_revision})) in
  match transaction with
  | Fs_compat.Private_file_succeeded result -> result
  | Private_file_failed error -> Error (Fs_compat.durable_append_error_to_string error)
  | Private_file_succeeded_with_cleanup_failure {cleanup_failure;_}
  | Private_file_failed_with_cleanup_failure {cleanup_failure;_} -> Error (cleanup cleanup_failure))
let revoke ~root ~source_path = protect (fun () ->
  let root, source_path, path = identity ~root ~source_path in
  let transaction = Fs_compat.update_existing_private_file_durable_locked_result path
    (append ~path ~root ~source_path None) in
  match transaction with
  | Fs_compat.Private_file_succeeded None -> Ok ()
  | Private_file_succeeded (Some result) -> result
  | Private_file_failed error -> Error (Fs_compat.private_jsonl_transaction_error_to_string error)
  | Private_file_succeeded_with_cleanup_failure {cleanup_failure;_}
  | Private_file_failed_with_cleanup_failure {cleanup_failure;_} -> Error (cleanup cleanup_failure))

open Workspace_utils

let sequence = function
  | `Assoc fields -> String_assoc.find "message_seq" fields
  | _ -> String_assoc.Missing

let repeated = "workspace state repeats message_seq"
let unreadable = "workspace message_seq is not a representable integer"

let decode document =
  match sequence document with
  | Duplicate -> Error repeated
  | One (`Int n) when n < 0 -> Error "workspace message_seq is negative"
  | Missing | One (`Int _) -> Masc_domain.workspace_state_of_yojson document
  | One _ -> Error unreadable

let recover_sequence ~floor document =
  match sequence document with
  | One (`Int n) -> max floor n
  | Missing | Duplicate | One _ -> floor

let require_writable document =
  match sequence document with
  | Duplicate -> raise (Sys_error repeated)
  | Missing | One (`Int _) -> ()
  | One _ -> raise (Sys_error unreadable)

let commit config path document =
  match commit_under_held_lease config path (fun () ->
    write_json_commit_result config path document) with
  | Error refusal -> raise (Sys_error (lease_commit_refusal_to_string refusal))
  | Ok (Error detail) -> raise (Sys_error detail)
  | Ok (Ok {mirror_error}) ->
      note_workspace_state_written ();
      Option.iter (fun detail ->
        Log.Workspace.warn "workspace state committed but local mirror failed: %s" detail)
        mirror_error

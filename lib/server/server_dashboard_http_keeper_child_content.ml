module Journal = Keeper_child_content_journal
module Read = Keeper_child_content_read
open Result.Syntax

module Route = Server_keeper_journal_route

let permission = Masc_domain.CanAdmin

let route = Route.of_path ~journal:"child-content"

let error status code = status, Read.failure code

let store_error error_value =
  let code = Read.error_code_of_journal error_value in
  let status = match code with
    | Read.Store_missing -> `Not_found
    | Invalid_scope | Invalid_observation | Invalid_query | Invalid_keeper -> `Bad_request
    | Cursor_store_mismatch | Cursor_ahead | Conflicting_observation -> `Conflict
    | Store_corrupt | Sequence_exhausted | Io_failed | Directory_prepare_failed
    | Store_unavailable | Commit_unconfirmed -> `Service_unavailable in
  error status code

let records_query fields =
  match List.assoc_opt "receiver_generation" fields,
        List.assoc_opt "session_id" fields, List.assoc_opt "client_uuid" fields with
  | Some receiver_generation, Some session_id, Some client_uuid
      when receiver_generation <> "" && session_id <> "" && client_uuid <> "" ->
      let* after = Route.after_cursor ~cursor:Keeper_receiver_journal.cursor fields in
      Ok (receiver_generation, session_id, client_uuid, after)
  | _ -> Error ()

let records_response ~base_path ~keeper_name request =
  let fields = Route.strict_query request
    ["receiver_generation"; "session_id"; "client_uuid"; "store_id"; "after_sequence"] in
  match Result.bind fields records_query with
  | Error () -> error `Bad_request Read.Invalid_query
  | Ok (receiver_generation, session_id, client_uuid, after) ->
      let receiver : Read.receiver = {receiver_generation; session_id; client_uuid} in
      match Journal.open_reader ~base_path ~keeper_name receiver with
      | Error e -> store_error e
      | Ok reader ->
          let result = Journal.read ?after reader in
          match result.result with
          | Error e -> store_error e
          | Ok snapshot ->
              let redact_text = Keeper_secret_redaction.redact_text
                (Keeper_secret_redaction.snapshot ~base_path ~keeper_name) in
              let scope : Read.scope = {keeper_name; receiver} in
              `OK, Read.records_of_journal ~redact_text ~scope ~snapshot
                ~cleanup_failures:result.cleanup_failure

let receivers_response ~base_path ~keeper_name request =
  match Route.strict_query request [] with
  | Error () -> error `Bad_request Read.Invalid_query
  | Ok _ ->
      let result = Journal.discover ~base_path ~keeper_name in
      match result.result with
      | Error e -> store_error e
      | Ok entries -> `OK, Read.receivers_of_journal ~keeper_name ~entries
          ~cleanup_failures:result.cleanup_failure

let hints_response ~base_path ~keeper_name request =
  match Route.strict_query request [] with
  | Error () -> error `Bad_request Read.Invalid_query
  | Ok _ ->
      let result = Journal.discover_hints ~base_path ~keeper_name in
      match result.result with
      | Error e -> store_error e
      | Ok entries -> `OK, Read.hints_of_journal ~keeper_name ~entries
          ~cleanup_failures:result.cleanup_failure

let response state request route =
  (* The journal hex-encodes the name into one path component, so the name
     must pass the canonical parser, including its length bound, before I/O. *)
  match Keeper_id.Keeper_name.of_string (Route.keeper_name route) with
  | Error _ -> `Bad_request, Read.to_json (Read.failure Read.Invalid_keeper)
  | Ok name ->
    let keeper_name = (name :> string) in
    let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
    let status, body = match route with
      | Route.Receivers _ -> receivers_response ~base_path ~keeper_name request
      | Records _ -> records_response ~base_path ~keeper_name request
      | Hints _ -> hints_response ~base_path ~keeper_name request in
    status, Read.to_json body

(* The journal is a store of its own files and the records are redacted one by
   one, so a worker opens it, redacts and writes the answer. *)
let handle_get state request reqd route =
  Http_server_eio.Response.json_value_of_work ~request
    ~extra_headers:(Server_auth.admitted_cors_headers request)
    (Pool_work.cpu ~name:__FUNCTION__ (fun () -> response state request route))
    reqd

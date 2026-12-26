module Journal = Keeper_native_task_journal
module Read = Keeper_native_task_read

module Route = Server_keeper_journal_route

let permission = Masc_domain.CanAdmin

let route = Route.of_path ~journal:"native-tasks"

(* Build the read result first, then attach the actual process-health snapshot
   once. No placeholder coverage or fallback is used to construct a response. *)
let error status code = status, (fun health -> Read.failure ~health code)

let store_error error_value =
  let code = Read.error_code_of_journal error_value in
  let status = match code with
    | Read.Store_missing -> `Not_found
    | Invalid_scope | Invalid_observation | Invalid_query | Invalid_keeper -> `Bad_request
    | Cursor_store_mismatch | Cursor_ahead | Conflicting_uuid -> `Conflict
    | Store_corrupt | Sequence_exhausted | Io_failed | Directory_prepare_failed
    | Store_unavailable | Commit_unconfirmed -> `Service_unavailable in
  error status code

let records_query fields =
  match List.assoc_opt "receiver_generation" fields, List.assoc_opt "session_id" fields with
  | Some generation, Some session when generation <> "" && session <> "" ->
      Route.after_cursor ~cursor:Keeper_receiver_journal.cursor fields
      |> Result.map (fun after -> generation, session, after)
  | _ -> Error ()

let records_response ~base_path ~keeper_name request =
  match Route.strict_query request ["receiver_generation"; "session_id"; "store_id"; "after_sequence"] with
  | Error () -> error `Bad_request Read.Invalid_query
  | Ok fields ->
      match records_query fields with
      | Error () -> error `Bad_request Read.Invalid_query
      | Ok (receiver_generation, session_id, after) ->
          let receiver : Read.receiver = {receiver_generation; session_id} in
          match Journal.open_reader ~base_path ~keeper_name receiver with
          | Error e -> store_error e
          | Ok reader ->
              let result = Journal.read ?after reader in
              match result.result with
              | Error e -> store_error e
              | Ok snapshot ->
                  let redact_text = Keeper_secret_redaction.redact_text
                    (Keeper_secret_redaction.snapshot ~base_path ~keeper_name) in
                  let scope : Read.scope = {keeper_name;receiver} in
                  `OK, (fun health -> Read.records_of_journal ~redact_text ~scope
                    ~snapshot ~cleanup_failures:result.cleanup_failure ~health)

let receivers_response ~base_path ~keeper_name request =
  match Route.strict_query request [] with
  | Error () -> error `Bad_request Read.Invalid_query
  | Ok _ ->
      let result = Journal.discover ~base_path ~keeper_name in
      match result.result with
      | Error e -> store_error e
      | Ok entries ->
          `OK, (fun health -> Read.receivers_of_journal ~keeper_name ~entries
            ~cleanup_failures:result.cleanup_failure ~health)

let hints_response ~base_path ~keeper_name request =
  match Route.strict_query request [] with
  | Error () -> error `Bad_request Read.Invalid_query
  | Ok _ ->
      let result=Journal.discover_hints ~base_path ~keeper_name in
      match result.result with
      | Error e -> store_error e
      | Ok entries -> `OK, (fun health -> Read.hints_of_journal ~keeper_name ~entries
          ~cleanup_failures:result.cleanup_failure ~health)

let response state request route =
  (* The journal hex-encodes the name into one path component, so the name
     must pass the canonical parser, including its length bound, before I/O. *)
  match Keeper_id.Keeper_name.of_string (Route.keeper_name route) with
  | Error _ -> `Bad_request, Read.to_json (Read.failure Read.Invalid_keeper)
  | Ok parsed ->
    let keeper_name = (parsed :> string) in
    let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
    let status, build = match route with
      | Route.Receivers _ -> receivers_response ~base_path ~keeper_name request
      | Records _ -> records_response ~base_path ~keeper_name request
      | Hints _ -> hints_response ~base_path ~keeper_name request in
    let health = Read.health_of_journal (Journal.issue_snapshot ~base_path ~keeper_name) in
    status, Read.to_json (build health)

(* The journal is a store of its own files and the records are redacted one by
   one, so a worker opens it, redacts and writes the answer. *)
let handle_get state request reqd route =
  Http_server_eio.Response.json_value_of_work ~request
    ~extra_headers:(Server_auth.admitted_cors_headers request)
    (Pool_work.cpu ~name:__FUNCTION__ (fun () -> response state request route))
    reqd

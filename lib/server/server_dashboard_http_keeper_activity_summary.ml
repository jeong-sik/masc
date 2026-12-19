module Http = Http_server_eio

let ( let* ) = Result.bind

type failure =
  | Invalid_window of string
  | Rows_setting_below_one of int
  | Ledger of Keeper_tool_call_view.error
  | Turn_log of Keeper_activity_turns.error

let window_of_request req =
  let bound key =
    match Server_utils.query_param req key with
    | None -> Error (key ^ " is missing")
    | Some raw ->
      (match float_of_string_opt (String.trim raw) with
       | Some value when Float.is_finite value && value >= 0.0 -> Ok value
       | Some _ | None -> Error (key ^ " must be Unix seconds"))
  in
  let* from_ = bound "from" in
  let* until = bound "until" in
  if until < from_ then Error "until is before from" else Ok (from_, until)
;;

let turn_log_path ~config ~keeper_name =
  Keeper_turn_log_store.path_for_keepers_dir
    ~keepers_dir:(Workspace.keepers_runtime_dir config)
    ~keeper_id:keeper_name
;;

let summary ~config ~keeper_name ~from_ ~until =
  let limit = Env_config_runtime.Dashboard.activity_summary_rows () in
  let ledger read = Result.map_error (fun error -> Ledger error) read in
  if limit < 1
  then Error (Rows_setting_below_one limit)
  else
    let* window =
      ledger (Keeper_tool_call_view.read_between ~keeper_name ~from:from_ ~until ~limit)
    in
    let count ~before ~logged =
      Keeper_activity_summary.count ~keeper:keeper_name ~from_ ~until ~window ~before ~logged
    in
    match Keeper_activity_summary.calls window.entries with
    | [] -> Ok (count ~before:[] ~logged:[])
    | (oldest : Keeper_tool_call_view.row) :: (_ : Keeper_tool_call_view.row list) as calls ->
      (* The rows before the window's oldest call hold the previous turn of
         its first one, so a loop that began before the window counts as
         repeated. A truncated window lost its oldest rows; reading up to
         [from_] would skip the turn they belong to. *)
      let* before =
        ledger
          (Keeper_tool_call_view.read_between ~keeper_name ~from:0.0 ~until:oldest.ts ~limit)
      in
      let* logged =
        Keeper_activity_turns.read
          ~path:(turn_log_path ~config ~keeper_name)
          ~since:oldest.ts
          ~until
          ~turns:(List.filter_map (fun (row : Keeper_tool_call_view.row) -> row.turn_ref) calls)
        |> Result.map_error (fun error -> Turn_log error)
      in
      Ok (count ~before:before.entries ~logged)
;;

let refusal code detail =
  Server_refusal.Code.default_status code, Server_refusal.json ~code detail
;;

let answer = function
  | Ok summary -> `OK, Keeper_activity_summary_json.to_json summary
  | Error (Invalid_window detail) | Error (Ledger (Keeper_tool_call_view.Invalid_request detail)) ->
    refusal Server_refusal.Code.(Keeper_read Invalid_activity_window) detail
  | Error (Rows_setting_below_one value) ->
    refusal
      Server_refusal.Code.(Keeper_read Activity_summary_rows_invalid)
      (Printf.sprintf "%s is %d; it must be at least 1"
         Env_config_runtime.Dashboard.activity_summary_rows_toml_key value)
  | Error (Ledger (Keeper_tool_call_view.Store_unavailable detail)) ->
    refusal Server_refusal.Code.(Keeper_read Tool_call_store_unavailable) detail
  | Error (Ledger (Keeper_tool_call_view.Row_unreadable detail)) ->
    refusal Server_refusal.Code.(Keeper_read Tool_call_row_unreadable) detail
  | Error (Turn_log ((Keeper_activity_turns.Log_unread _ | Keeper_activity_turns.Log_moved) as error))
    ->
    refusal
      Server_refusal.Code.(Keeper_read Turn_log_unavailable)
      (Keeper_activity_turns.error_to_string error)
  | Error (Turn_log (Keeper_activity_turns.Line_undecodable _ as error)) ->
    refusal
      Server_refusal.Code.(Keeper_read Turn_log_line_undecodable)
      (Keeper_activity_turns.error_to_string error)
;;

let handle_get state req reqd name =
  let status, json =
    if not (Keeper_config.validate_name name)
    then
      refusal
        Server_refusal.Code.(Memory_cleanup Invalid_keeper_name)
        (Printf.sprintf "invalid keeper name: %s" name)
    else (
      match window_of_request req with
      | Error detail -> answer (Error (Invalid_window detail))
      | Ok (from_, until) ->
        Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          answer
            (summary
               ~config:(Mcp_server.workspace_config state)
               ~keeper_name:name
               ~from_
               ~until)))
  in
  Http.Response.json_value ~status ~compress:true ~request:req json reqd
;;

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
    (* The rows before the window hold the previous turn of the window's
       first one, so a loop that began before [from] counts as repeated. *)
    let* before =
      ledger (Keeper_tool_call_view.read_between ~keeper_name ~from:0.0 ~until:from_ ~limit)
    in
    let* logged =
      match window.entries with
      | [] -> Ok []
      | (first : Keeper_tool_call_view.row) :: (_ : Keeper_tool_call_view.row list) ->
        Keeper_activity_turns.read ~path:(turn_log_path ~config ~keeper_name) ~since:first.ts
        |> Result.map_error (fun error -> Turn_log error)
    in
    Ok
      (Keeper_activity_summary.count
         ~keeper:keeper_name
         ~from_
         ~until
         ~window
         ~before:before.entries
         ~logged)
;;

let refusal ~kind detail = `Assoc [ "error_kind", `String kind; "error", `String detail ]

let answer = function
  | Ok summary -> `OK, Keeper_activity_summary_json.to_json summary
  | Error (Invalid_window detail) -> `Bad_request, refusal ~kind:"invalid_window" detail
  | Error (Rows_setting_below_one value) ->
    ( `Internal_server_error
    , refusal
        ~kind:"activity_summary_rows_below_one"
        (Printf.sprintf "dashboard.activity_summary_rows is %d" value) )
  | Error (Ledger (Keeper_tool_call_view.Invalid_request detail)) ->
    `Bad_request, refusal ~kind:"invalid_window" detail
  | Error (Ledger (Keeper_tool_call_view.Store_unavailable detail)) ->
    `Service_unavailable, refusal ~kind:"tool_call_store_unavailable" detail
  | Error (Ledger (Keeper_tool_call_view.Row_unreadable detail)) ->
    `Internal_server_error, refusal ~kind:"tool_call_row_unreadable" detail
  | Error (Turn_log ((Keeper_activity_turns.Log_unread _ | Keeper_activity_turns.Log_moved) as error))
    ->
    `Service_unavailable, refusal ~kind:"turn_log_unavailable" (Keeper_activity_turns.error_to_string error)
  | Error (Turn_log (Keeper_activity_turns.Line_undecodable _ as error)) ->
    ( `Internal_server_error
    , refusal ~kind:"turn_log_line_undecodable" (Keeper_activity_turns.error_to_string error) )
;;

let handle_get state req reqd name =
  if not (Keeper_config.validate_name name)
  then
    Http.Response.json_value
      ~status:`Bad_request
      (refusal ~kind:"invalid_keeper_name" (Printf.sprintf "invalid keeper name: %s" name))
      reqd
  else (
    let status, json =
      match window_of_request req with
      | Error detail -> answer (Error (Invalid_window detail))
      | Ok (from_, until) ->
        Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          answer
            (summary
               ~config:(Mcp_server.workspace_config state)
               ~keeper_name:name
               ~from_
               ~until))
    in
    Http.Response.json_value ~status ~compress:true ~request:req json reqd)
;;

(* See server_dashboard_http_keeper_tool_calls.mli. *)

module Http = Http_server_eio

let handle_stats_get state req reqd name =
  if not (Keeper_config.validate_name name) then
    Http.Response.json_value ~status:`Bad_request
      (`Assoc
         [("error", `String (Printf.sprintf "invalid keeper name: %s" name))])
      reqd
  else
    match
      Server_utils.int_query_param req "window_hours"
        ~default:Keeper_tool_stats.default_window_hours
    with
    | Error detail ->
      Http.Response.json_value ~status:`Bad_request (`Assoc [ "error", `String detail ]) reqd
    | Ok window_hours ->
    let config = (Mcp_server.workspace_config state) in
    let masc_root = Workspace.masc_dir config in
    let window_hours = Keeper_tool_stats.clamp_window_hours window_hours in
    Http.Response.json_value_of_work ~request:req
      (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
         ( `OK
         , Keeper_tool_stats.read ~masc_root ~keeper_name:name ~window_hours
           |> Keeper_tool_stats.to_json )))
      reqd
;;

let handle_result_get state req reqd keeper =
  let status,json = Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    Server_keeper_tool_result.response ~config:(Mcp_server.workspace_config state) ~keeper req) in
  Http.Response.json_value ~status:(status :> Httpun.Status.t)
    ~compress:true ~request:req json reqd
;;

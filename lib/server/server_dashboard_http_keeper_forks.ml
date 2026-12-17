module Http = Http_server_eio
module Auth = Server_auth_gate_wrappers
module Report = Keeper_fork_report

let route path =
  let prefix = Server_dashboard_http_keeper_api_types.keeper_api_prefix in
  if not (String.starts_with ~prefix path) then None
  else
    let rest = String.sub path (String.length prefix) (String.length path - String.length prefix) in
    match String.split_on_char '/' rest with
    | [name; "forks"] when name <> "" -> Some (Uri.pct_decode name)
    | _ -> None
;;

let query uri =
  let ( let* ) = Result.bind in
  let unique key = match List.filter (fun (k,_) -> String.equal k key) (Uri.query uri) with
    | [] -> Ok None
    | [_,[v]] -> Ok (Some v)
    | _ -> Error "ambiguous_fork_query" in
  let* requested = unique "view" in
  let* view = match requested with
    | None | Some "recent" -> Ok Report.Recent
    | Some "outstanding" -> Ok Report.Outstanding
    | Some _ -> Error "invalid_fork_view" in
  let* before = unique "before" in
  match before with
  | None -> Ok (view,None)
  | Some raw ->
    match Int64.of_string_opt raw with
    | Some n when n > 0L && String.equal raw (Int64.to_string n) -> Ok (view,Some n)
    | Some _ | None -> Error "invalid_fork_cursor"
;;

let handle_get ~reauthorize state ~keeper request reqd =
  let respond ?(headers=[]) status body =
    Http.Response.bytes ~status
      ~headers:(headers @ ["cache-control","no-store"; "referrer-policy","no-referrer";
                "x-content-type-options","nosniff"])
      ~content_type:"application/json; charset=utf-8" (Yojson.Safe.to_string body) reqd in
  let error status code = respond status (`Assoc ["error",`String code]) in
  match Keeper_id.Keeper_name.of_string keeper, query (Uri.of_string request.Httpun.Request.target) with
  | Error _, _ -> error `Bad_request "invalid_keeper_name"
  | Ok _, Error code -> error `Bad_request code
  | Ok name, Ok (view,before) ->
    let module Scope = Server_observer_scope in
    match Scope.capture_or_admit_stream ~state request with
    | Error refusal -> Scope.refuse_stream refusal reqd
    | Ok owner ->
      let config = Scope.stream_config owner in
      match Server_auth.validate_read_workspace_precondition ~config request with
      | Error refusal ->
        let body,status = Server_auth.read_workspace_precondition_error_response refusal in
        respond status body
      | Ok _ ->
      let result = Eio_guard.run_in_systhread ~label:"keeper-fork-observation" (fun () ->
        Keeper_fork_observation.read ~config ~name ~view ~before ~limit:32) in
      match reauthorize () with
      | Error refusal -> Auth.respond_keeper_access_refusal reqd refusal
      | Ok _ when not (Scope.stream_is_current owner) ->
        Scope.refuse_stream Instance_changed reqd
      | Ok _ ->
        match result with
        | Ok body -> respond ~headers:[Sse_wire.instance_header,Scope.stream_instance owner] `OK body
        | Error Identity_changed -> error `Conflict "fork_keeper_changed"
        | Error Journal_unavailable -> error `Service_unavailable "fork_journal_unavailable"
;;

(** Scope and producer authority are checked before each retained read. *)

type tools_response =
  | Tools_json of Yojson.Safe.t
  | Tools_prepared of Dashboard_snapshot.tools_projection

let select_tools_response ?keeper ?timing (config : Workspace.config) =
  let timing_obj =
    match timing with
    | Some t -> t
    | None -> Server_timing.create ()
  in
  match keeper, Dashboard_snapshot.tools_for_config config with
  | None, Some tools ->
    Server_timing.measure
      timing_obj
      (Server_timing.Custom "snapshot_read")
      (fun () -> Tools_prepared tools)
  | _ ->
    Tools_json
      (Server_dashboard_http_runtime_info.dashboard_tools_http_json ?keeper
         ~timing:timing_obj config)
;;

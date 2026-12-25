(* See the interface. *)

open Cmdliner

let run base_path =
  let config = Workspace_utils.default_config base_path in
  match Schedule_service.prune config with
  | Error err ->
      prerr_endline (Schedule_service.service_error_to_string err);
      1
  | Ok (_, count) ->
      Printf.printf "Successfully pruned %d completed schedule(s).\n" count;
      0

let cmd =
  let doc =
    "Prune completed (Succeeded/Failed/Cancelled/Expired) schedules and associated executions."
  in
  let info = Cmd.info "schedule-prune" ~doc in
  Cmd.v info Term.(const run $ Masc_cli_workspace.base_path)

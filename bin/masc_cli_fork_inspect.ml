open Cmdliner

module Report = Keeper_fork_report
module Policy = Masc.Keeper_fork_policy

(* Never print a parser exception containing bytes from the journal. *)
let describe = function
  | Keeper_fork_store.Corrupt _ -> "inconsistent fork journal"
  | Unavailable _ -> "fork journal unavailable"
  | (Invalid _ | Input_conflict | Stale_revision | Invalid_transition | Receipt_mismatch) as e ->
    Keeper_fork_store.describe e
;;

let inspect base_path keeper_name before limit =
  let ( let* ) = Result.bind in
  let* name = Keeper_id.Keeper_name.of_string keeper_name in
  let keeper = Keeper_id.Keeper_name.to_string name in
  let* workspace =
    Workspace_root.resolve_current ~flag:(Some base_path)
    |> Result.map_error Workspace_root.error_message in
  let base_path = workspace.Workspace_root.root in
  let directory = Common.masc_dir_from_base_path ~base_path in
  let uid = Masc.Keeper_storage.current_uid ~base_path name in
  let enrollment = Policy.observe ~base_path ~keeper ~uid in
  let* report = Report.inspect ~directory ~keeper ~enrollment ~before ~limit
      |> Result.map_error describe in
  let identity = match uid with
    | Some uid -> `String (Keeper_id.Uid.to_string uid)
    | None -> `Null in
  match report with
  | `Assoc fields -> Ok (`Assoc (("keeper_id",identity) :: fields))
  | _ -> Error "invalid fork report"
;;

let run base_path keeper_name before limit =
  match inspect base_path keeper_name before limit with
  | Error detail -> prerr_endline ("fork inspection failed: " ^ detail); 1
  | Ok result ->
    Yojson.Safe.to_channel stdout result;
    output_char stdout '\n';
    flush stdout;
    0
;;

let cmd =
  let workspace =
    let doc = "Workspace containing the Keeper fork journal." in
    Arg.(required & opt (some dir) None & info ["base-path"] ~docv:"PATH" ~doc) in
  let keeper =
    let doc = "Include this Keeper's admissions across all lifetimes." in
    Arg.(required & opt (some string) None & info ["keeper"] ~docv:"NAME" ~doc) in
  let before =
    let doc = "Return only admissions older than this ticket. Pass next_before from the previous page." in
    Arg.(value & opt (some int64) None & info ["before"] ~docv:"TICKET" ~doc) in
  let limit =
    let doc = "Number of admissions per page, newest first. Counts always cover all outstanding work." in
    Arg.(value & opt int 50 & info ["limit"] ~docv:"N" ~doc) in
  Cmd.v
    (Cmd.info "inspect-forks" ~doc:"Print Keeper fork progress and timing as JSON without message content.")
    Term.(const run $ workspace $ keeper $ before $ limit)
;;

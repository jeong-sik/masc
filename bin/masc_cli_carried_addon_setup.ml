module Setup = Masc.Carried_addon_setup

let failed_package_exit = 1
let refused_exit = 2
let docker_command = "docker"

let refresh_operator_addons ~base_path =
  let uid = Unix.getuid () in
  if uid = 0 || uid <> Unix.geteuid () || Unix.getgid () <> Unix.getegid () then Ok ()
  else
    match Unix.getpwuid uid with
    | exception Not_found -> Ok ()
    | user -> Setup.refresh_operator_addons
        ~home:user.pw_dir ~executable:Sys.executable_name ~base_path

let run ~base_path ~declared ~host_packages =
  let scope = if declared then Setup.Declared else Setup.Every_carried in
  let host_packages = if host_packages then Setup.Write_host_packages else Setup.Skip_host_packages in
  match Setup.run ~base_path ~docker:docker_command ~scope ~host_packages with
  | Error error ->
    prerr_endline ("masc carried-addon-setup: " ^ Setup.error_message error);
    refused_exit
  | Ok { Setup.reports; not_requested; unread; pruned } ->
    List.iter (fun issue -> prerr_endline ("masc carried-addon-setup: " ^ Setup.unread_line issue)) unread;
    List.iter (fun id -> print_endline (Setup.not_requested_line id)) not_requested;
    List.iter (fun (report : Setup.report) ->
        match report.result with
        | Ok _ -> print_endline (Setup.report_line report)
        | Error _ -> prerr_endline (Setup.report_line report))
      reports;
    List.iter (fun path -> print_endline (Setup.pruned_line path)) pruned;
    let refreshed = refresh_operator_addons ~base_path in
    Result.iter_error
      (fun message -> prerr_endline ("masc carried-addon-setup: " ^ message)) refreshed;
    if Result.is_ok refreshed &&
       List.for_all (fun (report : Setup.report) -> Result.is_ok report.result) reports
    then 0
    else failed_package_exit

module Setup = Masc.Carried_addon_setup
module Mac_apps = Masc.Mac_apps_addon_setup

let failed_package_exit = 1
let refused_exit = 2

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
  match Setup.run ~base_path ~scope ~host_packages with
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
    let declared = Mac_apps.declare ~host:Masc.Sandbox_readiness.(detect_host ~run:system_runner) ~base_path in
    (match Mac_apps.note declared with
     | None -> ()
     | Some (Mac_apps.Routine line) -> print_endline line
     | Some (Trouble line) -> prerr_endline ("masc carried-addon-setup: " ^ line));
    let refreshed = refresh_operator_addons ~base_path in
    Result.iter_error
      (fun message -> prerr_endline ("masc carried-addon-setup: " ^ message)) refreshed;
    if Result.is_ok declared && Result.is_ok refreshed &&
       List.for_all (fun (report : Setup.report) -> Result.is_ok report.result) reports
    then 0
    else failed_package_exit

open Cmdliner

let cmd =
  Cmd.v
    (Cmd.info
       "carried-addon-setup"
       ~doc:"Install the Lane Add-on packages this masc carries."
       ~man:
         [ `S Manpage.s_description
         ; `P
             "For each package this masc carries, it writes the package to \
              .masc/packages/<name>-<revision>-<digest> when that folder does not exist, \
              where <digest> names its contents. An existing folder is never \
              rewritten; one that holds other files is reported."
         ; `P
             "Every package runs on the host. dos-machine-host and msx-machine-host are \
              written only with --host-packages, which an install passes when it put \
              their workers beside this masc. candle-appraiser, webhook, camera, \
              operator-quiz, signal-triggers, trpg-table, vst-phrase, music-studio, \
              design-studio, theme-studio, mac-apps and madeof are written without it: \
              their worker, masc-addon-worker, is installed with every masc. \
              A declaration that names one finds its worker beside masc."
         ; `P
             "A declaration uses one of these packages with package = \"<name>\". This \
              starts nothing. A package that fails does not stop the others, and the \
              exit status is 1 when any failed."
         ; `P
             "On a Mac it also declares mac-apps when no declaration names that package. \
              Only the Keepers whose settings turn mac_apps on get its tools. It writes \
              no other declaration."
         ; `P
             "--declared installs the packages the workspace's Lane declarations name \
              with package, and always the ones masc-addon-worker runs, so a module \
              made in the Dashboard finds its package. The release installer runs it \
              so on every install."
         ; `P
             "After package setup, an operator who installed masc in their own \
              .local/bin can opt one workspace into a separate refresh. The owner-only \
              masc-operator-addon-setup.workspace file selects that absolute path. \
              The adjacent owner-only masc-operator-addon-setup executable receives \
              --base-path and that path. See the Lane Add-on guide."
         ])
    Term.(
      const (fun base_path declared host_packages ->
        run
          ~base_path
          ~declared ~host_packages)
      $ Masc_cli_workspace.base_path
      $ Arg.(
          value
          & flag
          & info [ "declared" ]
              ~doc:"Install the packages the workspace's Lane declarations name with package, \
                    and the ones masc-addon-worker runs.")
      $ Arg.(
          value
          & flag
          & info [ "host-packages" ]
              ~doc:"Also write the DOS and MSX packages, which run on the host. Pass it only \
                    when their workers are installed beside this masc."))

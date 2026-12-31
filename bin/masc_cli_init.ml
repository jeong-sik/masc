open Cmdliner

type init_scope = All | Config_only | Skills_only

type init_work = Seed of init_scope | Record_only

type init_tally = { written : int; skipped : int; failed : int }

(* [masc init] prints one line per file, per Skill and per Add-on package.
   [masc setup] runs the same work as one step of a longer install, where
   hundreds of routine lines bury the ones that need a look, so it asks for
   [Summary]: routine lines are left out and the closing count line, failures
   and Skills kept for operator review are still printed. *)
type init_report = Every_line | Summary

let seed_one ~report ~target_root ~force tally rel =
  match Embedded_config.read rel with
  | None ->
    Printf.eprintf "init: missing embedded asset: %s\n" rel;
    { tally with failed = tally.failed + 1 }
  | Some content ->
    let dest = Filename.concat target_root rel in
    Fs_compat.mkdir_p (Filename.dirname dest);
    if Fs_compat.file_exists dest && not force then begin
      (match report with
       | Every_line -> Printf.printf "skip   %s (exists, --force to overwrite)\n" dest
       | Summary -> ());
      { tally with skipped = tally.skipped + 1 }
    end else
      try
        Fs_compat.save_file dest content;
        (match report with
         | Every_line -> Printf.printf "wrote  %s (%d bytes)\n" dest (String.length content)
         | Summary -> ());
        { tally with written = tally.written + 1 }
      with Sys_error msg ->
        Printf.eprintf "init: %s: %s\n" dest msg;
        { tally with failed = tally.failed + 1 }

type init_skills = { changed : int; skill_failed : bool }

(* The two outcomes a healthy install repeats on every run. Anything else is
   news to the operator, so a report this list does not name is printed. *)
let routine_skill_report = function
  | Builtin_skill_package.Bundled
      { result = Ok (Builtin_skill_package.Up_to_date
                    | Builtin_skill_package.Install_missing); _ } -> true
  | Builtin_skill_package.Bundled { result = Ok (Builtin_skill_judgement.Adopt_identical | (Builtin_skill_judgement.Adopt_with_release_permissions | (Builtin_skill_judgement.Permissions_pending _ | (Builtin_skill_judgement.Replace_recorded _ | (Builtin_skill_judgement.Replace_pending _ | (Builtin_skill_judgement.Keep_modified _ | (Builtin_skill_judgement.Keep_untracked_different _ | Builtin_skill_judgement.Keep_uninspectable _)))))));_}
  | Builtin_skill_package.Bundled { result = Error _;_} | Builtin_skill_package.Interrupted _
  | Builtin_skill_package.Retired _ | Builtin_skill_package.Unfinished _ -> false

let print_skill_report ~report skill_report =
  match report with
  | Every_line -> Printf.printf "%s\n" (Builtin_skill_package.report_to_string skill_report)
  | Summary ->
    if not (routine_skill_report skill_report)
    then Printf.printf "%s\n" (Builtin_skill_package.report_to_string skill_report)

(* Every package's verdict is printed, except that [Summary] leaves out the
   routine ones. A package that was not reconciled
   fails the command; packages kept for operator review do not, and neither
   does a leftover staging directory that could not be removed, which the next
   installation tries again. *)
let init_builtin_skills_reconcile ~report = function
  | Error error ->
    Printf.eprintf "init: builtin Skills were not reconciled: %s\n"
      (Builtin_skill_package.error_message error);
    { changed = 0; skill_failed = true }
  | Ok reports ->
    List.fold_left (fun tally skill_report ->
      print_skill_report ~report skill_report;
      match skill_report with
      | Builtin_skill_package.Bundled
          { result = Ok (Builtin_skill_package.Install_missing
                        | Builtin_skill_package.Adopt_identical
                        | Builtin_skill_package.Adopt_with_release_permissions
                        | Builtin_skill_package.Replace_recorded _); _ }
      | Builtin_skill_package.Retired
          { result = Ok (Builtin_skill_package.Retire_recorded _); _ }
      | Builtin_skill_package.Interrupted
          { result = Ok (Builtin_skill_package.Move_finished _); _ } ->
        { tally with changed = tally.changed + 1 }
      | Builtin_skill_package.Bundled
          { result = Ok (Builtin_skill_package.Up_to_date
                        | Builtin_skill_package.Permissions_pending _
                        | Builtin_skill_package.Replace_pending _
                        | Builtin_skill_package.Keep_modified _
                        | Builtin_skill_package.Keep_untracked_different _
                        | Builtin_skill_package.Keep_uninspectable _); _ }
      | Builtin_skill_package.Retired
          { result = Ok (Builtin_skill_package.Retire_pending _
                        | Builtin_skill_package.Keep_retired_modified _
                        | Builtin_skill_package.Keep_retired_uninspectable _); _ }
      | Builtin_skill_package.Interrupted
          { result = Ok (Builtin_skill_package.Move_never_started
                        | Builtin_skill_package.Move_completed); _ }
      | Builtin_skill_package.Unfinished _ -> tally
      | Builtin_skill_package.Bundled { result = Error _; _ }
      | Builtin_skill_package.Retired { result = Error _; _ }
      | Builtin_skill_package.Interrupted { result = Error _; _ } ->
        { tally with skill_failed = true })
      { changed = 0; skill_failed = false } reports

(* Says once which lock the installer waits for, so an installation stopped
   while holding it shows up instead of a silent pause. Standard error, because
   the installer script keeps standard output for its own summary. *)
let print_skill_lock_wait lock =
  Printf.eprintf "waiting for another Skill installation to release %s\n%!" lock

module Packages = Masc.Carried_addon_setup

(* The Add-on packages this binary carries. The Dashboard offers the ones whose
   folder is in the workspace, and an installer writes them only into a
   workspace that is there when it runs, so the command that makes a workspace
   writes them too. As in the installers, a package that is not written is
   named and fails nothing: the rest of the workspace works without it. The
   answer is how many were written. *)
let init_carried_packages ~report ~base_path =
  let routine line =
    match report with
    | Every_line -> print_endline line
    | Summary -> ()
  in
  let trouble line = prerr_endline ("init: " ^ line) in
  let say_what_tries_again () =
    trouble
      (Printf.sprintf
         "masc carried-addon-setup --declared --base-path %s tries the Add-on packages again"
         (Filename.quote base_path))
  in
  match
    Packages.run ~base_path ~scope:Packages.Declared
      ~host_packages:Packages.Skip_host_packages
  with
  | Error error ->
    trouble (Packages.error_message error);
    say_what_tries_again ();
    0
  | Ok { Packages.reports; not_requested; unread; pruned } ->
    List.iter (fun issue -> trouble (Packages.unread_line issue)) unread;
    List.iter (fun id -> routine (Packages.not_requested_line id)) not_requested;
    let written, missing =
      List.fold_left (fun (written, missing) (package : Packages.report) ->
        let line = Packages.report_line package in
        match package.result with
        | Ok { Packages.folder = Masc.Lane_addon_carried.Written; _ } ->
          routine line;
          written + 1, missing
        | Ok { Packages.folder = Masc.Lane_addon_carried.Already_installed; _ } ->
          routine line;
          written, missing
        | Error (Packages.Folder _ | Packages.Manifest_unloadable _) ->
          trouble line;
          written, true)
        (0, false) reports
    in
    List.iter (fun path -> routine (Packages.pruned_line path)) pruned;
    let declared =
      Masc.Mac_apps_addon_setup.declare
        ~host:Masc.Sandbox_readiness.(detect_host ~run:system_runner)
        ~base_path
    in
    let undeclared =
      match Masc.Mac_apps_addon_setup.note declared with
      | None -> false
      | Some (Masc.Mac_apps_addon_setup.Routine line) -> routine line; false
      | Some (Trouble line) -> trouble line; true
    in
    if missing || undeclared then say_what_tries_again ();
    written

(* Prints what became of the record. Whether later commands find [base_path]. *)
let record_workspace base_path =
  match Env_config.record_default_base_path base_path with
  | Env_config.Recorded path ->
    Printf.printf "default workspace recorded: %s\n" path;
    true
  | Env_config.No_record_location ->
    Printf.printf
      "default workspace not recorded: no absolute XDG_CONFIG_HOME and no HOME are set; \
       pass --base-path to later commands\n";
    false
  | Env_config.Record_failed { record; reason } ->
    Printf.printf
      "default workspace not recorded: could not write %s (%s); pass --base-path \
       to later commands\n"
      record reason;
    false
  | Env_config.Not_a_workspace { path } ->
    Printf.printf
      "default workspace not recorded: %s holds no .masc/config; pass --base-path \
       to later commands\n"
      path;
    false
  | Env_config.Refused_under_test ->
    (* Says so rather than staying silent: a suite that expected a default
       to exist should fail on the missing default, not on its absence
       being invisible. *)
    Printf.printf
      "default workspace not recorded: a test executable does not write the \
       operator's default\n";
    false

let init_cmd_exit_with ~report base_path force scope record_default =
  (* [init] seeds the explicitly requested workspace. *)
  let target_root =
    Config_dir_resolver.base_path_config_root
      ~cwd:(Config_dir_resolver.current_working_dir ())
      base_path
  in
  let result =
    if scope = Skills_only then { written = 0; skipped = 0; failed = 0 }
    else (
      Fs_compat.mkdir_p target_root;
      Fs_compat.mkdir_p (Filename.concat target_root Common.config_keepers_dirname);
      List.fold_left
        (seed_one ~report ~target_root ~force)
        { written = 0; skipped = 0; failed = 0 }
        (List.filter Common.seeds_into_fresh_config_root Embedded_config.file_list))
  in
  let skills = match scope with
    | Config_only -> { changed = 0; skill_failed = false }
    | All | Skills_only ->
      init_builtin_skills_reconcile ~report
        (Server_runtime_config_root_bootstrap.install_builtin_skills
           ~on_wait:print_skill_lock_wait ~base_path) in
  let packages = match scope with
    | Config_only | Skills_only -> 0
    | All -> init_carried_packages ~report ~base_path in
  Printf.printf "init: %d written, %d skipped, %d failed, %d builtin Skill package(s) changed, \
                 %d Add-on package(s) written (root=%s)\n"
    result.written result.skipped result.failed skills.changed packages target_root;
  (* A seeded workspace is the one thing a later bare `masc` needs to know
     about, and until now nothing wrote it down: the operator had to re-supply
     --base-path on every command. Recorded on success only,
     and never fatal -- a workspace that seeded is worth more than a record of
     it.

     Off unless asked. `init` is what suites and scripts call to make a
     throwaway workspace, and a default recorded from one of those points the
     next process at a directory that is about to vanish. Only a person asks:
     the installer and `masc setup` on a terminal, and the setup journey. *)
  if record_default && result.failed = 0 && not skills.skill_failed then
    ignore (record_workspace base_path : bool);
  if result.failed > 0 || skills.skill_failed then 1 else 0

let init_cmd_exit base_path force work record_default =
  match work with
  | Seed scope -> init_cmd_exit_with ~report:Every_line base_path force scope record_default
  | Record_only when force ->
    prerr_endline "--force overwrites config files, and --record-only writes nothing in the workspace. Use one of them.";
    Cmd.Exit.cli_error
  | Record_only -> if record_workspace base_path then 0 else 1

let init_for_setup ~base_path ~record_default =
  init_cmd_exit_with ~report:Summary base_path false All record_default

let init_cmd =
  (* Made here, after the caller's [base_path] term exists: Cmdliner lists
     completion candidates in the order their infos were created, and this
     keeps [--base-path] first as it was when these lived beside it. *)
  let init_force =
    let doc = "Overwrite existing config files instead of skipping them" in
    Arg.(value & flag & info ["force"] ~doc)
  in
  let init_record_default =
    let doc =
      "Record this workspace as the default for later commands (in \
       XDG_CONFIG_HOME/masc/default-base-path, else ~/.config). Off by default: \
       a throwaway workspace must not become the machine's default. The installer \
       and `masc setup` pass it only when run on a terminal, and the setup journey \
       passes it for the workspace chosen there."
    in
    Arg.(value & flag & info [ "record-default" ] ~doc)
  in
  let init_work =
    Arg.(value & vflag (Seed All) [
      Seed Skills_only, info ["skills-only"]
        ~doc:"Install or update unmodified builtin Skills without changing runtime config files";
      Seed Config_only, info ["config-only"]
        ~doc:"Seed runtime config without publishing builtin Skill or Add-on packages";
      Record_only, info ["record-only"]
        ~doc:"Record an existing workspace as the default, as --record-default does, and \
              write nothing in it";
    ])
  in
  let doc =
    "Seed default .masc/config/ from binary-embedded assets. Writes runtime \
     settings, prompts, tool definitions, connector declarations and first-party \
     Skills in .masc/skills/. \
     The same split the server makes when it creates a config root itself. \
     Existing config files are kept unless --force. Builtin Skill packages are \
     reconciled with this binary: missing ones are installed, unmodified recorded \
     ones are updated or, when no longer shipped, moved aside, and packages whose \
     files already match are recorded, with their permissions set to the \
     release's when only those differ. Server start only installs missing \
     packages and records matching ones; the rest waits for this command. \
     Operator edits and other packages without installation receipts are kept, \
     and each package's result is printed. The Add-on packages this masc carries \
     are written to .masc/packages/ the way `masc carried-addon-setup --declared` \
     writes them, so the Dashboard can register them, and on a Mac mac-apps is \
     declared. One that is not written is named and does not fail the command."
  in
  let info = Cmd.info "init" ~doc in
  Cmd.v info
    Term.(
      const init_cmd_exit $ Masc_cli_workspace.base_path_or_new $ init_force $ init_work
      $ init_record_default)

(* A person copies the revision from what this command printed. A copy that was
   cut is not a package that changed. *)
let reviewed_revision ~option text =
  match Agent_core_sha256.of_hex text with
  | Ok digest -> Ok (Agent_core_sha256.to_hex digest)
  | Error error ->
    Error
      (Printf.sprintf "%s is not a revision as this command prints it: %s" option
         (Agent_core_sha256.hex_error_to_string error))

let skills_refresh_exit base_path name apply expected_revision expected_bundle_revision export_to =
  match List.find_opt (fun package -> Builtin_skill_package.name package = name)
          (Server_runtime_config_root_bootstrap.builtin_skills ()) with
  | None -> Printf.eprintf "Unknown builtin Skill package: %s\n" name; 1
  | Some package ->
    if Option.is_some export_to then
      match apply, expected_revision, expected_bundle_revision, export_to with
      | false, None, None, Some destination ->
        (match Builtin_skill_package.export ~destination package with
         | Ok () ->
           Printf.printf "Bundled package exported to %s\nbundled revision: %s\n"
             destination (Builtin_skill_package.bundled_revision package); 0
         | Error error -> prerr_endline (Builtin_skill_package.error_message error); 1)
      | (true, _, _, _) | (false, Some _, _, _) | (false, None, Some _, _) | (false, None, None, None) ->
        prerr_endline "--export-to cannot be combined with --apply or expected revisions"; 1
    else if apply then
      match expected_revision, expected_bundle_revision with
      | (None, _) | (Some _, None) ->
        prerr_endline "--apply requires --expected-revision and --expected-bundle-revision from a reviewed package"; 1
      | Some installed, Some bundled ->
        match
          reviewed_revision ~option:"--expected-revision" installed,
          reviewed_revision ~option:"--expected-bundle-revision" bundled
        with
        | Error why, (Ok _ | Error _) | Ok _, Error why -> prerr_endline why; 1
        | Ok installed_revision, Ok bundled_revision ->
        (match Builtin_skill_package.replace_reviewed ~on_wait:print_skill_lock_wait ~base_path
                 ~installed_revision ~bundled_revision package with
         | Ok (Builtin_skill_package.Replaced { backup }) ->
           Printf.printf "Updated %s; previous package: %s\nThe next replacement or retirement of %s, including masc init, replaces that backup; copy it elsewhere to keep your changes.\nRefresh the running Skill catalog before a new instruction invocation.\n" name backup name; 0
         | Ok Builtin_skill_package.Already_current -> print_endline "Package is current"; 0
         | Error error -> prerr_endline (Builtin_skill_package.error_message error); 1)
    else if Option.is_some expected_revision || Option.is_some expected_bundle_revision then (
      prerr_endline "Expected revisions require --apply"; 1)
    else
      match Builtin_skill_package.inspect ~base_path package with
      | Error error -> prerr_endline (Builtin_skill_package.error_message error); 1
      | Ok Builtin_skill_package.Missing -> print_endline "Package is missing; masc init --skills-only installs it"; 0
      | Ok (Builtin_skill_package.Present { revision; bundled_revision; ownership }) ->
        let ownership = match ownership with
          | Builtin_skill_package.Recorded -> "recorded, unchanged since installation"
          | Builtin_skill_package.Untracked -> "untracked; review operator changes before replacement"
          | Builtin_skill_package.Modified -> "modified since installation; review operator changes before replacement"
        in
        Printf.printf "package: %s\ninstalled revision: %s\nbundled revision: %s\nownership: %s\nReview the complete package, then use --apply --expected-revision %s --expected-bundle-revision %s.\n" name revision bundled_revision ownership revision bundled_revision;
        0

let skills_refresh_cmd =
  let name = Arg.(required & pos 0 (some string) None & info [] ~docv:"PACKAGE") in
  let apply = Arg.(value & flag & info [ "apply" ] ~doc:"Replace the reviewed package and retain its complete previous directory") in
  let expected = Arg.(value & opt (some string) None & info [ "expected-revision" ] ~docv:"SHA256"
    ~doc:"Reviewed whole-package revision; edits after inspection reject the update") in
  let expected_bundle = Arg.(value & opt (some string) None & info [ "expected-bundle-revision" ] ~docv:"SHA256"
    ~doc:"Reviewed bundled package revision; a different executable bundle rejects the update") in
  let export_to = Arg.(value & opt (some string) None & info [ "export-to" ] ~docv:"NEW_DIRECTORY"
    ~doc:"Export the bundled package to a new directory so its complete changes can be reviewed with diff") in
  Cmd.v (Cmd.info "skills-refresh" ~doc:"Inspect or explicitly replace one installed builtin Skill package")
    Term.(const skills_refresh_exit $ Masc_cli_workspace.base_path $ name $ apply $ expected $ expected_bundle $ export_to)

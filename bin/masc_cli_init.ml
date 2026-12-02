open Cmdliner

type init_scope = All | Config_only | Skills_only | Account_mode_only

type init_tally = { written : int; skipped : int; failed : int }

(* [masc init] prints one line per file and per Skill. [masc setup] runs the
   same work as one step of a longer install, where hundreds of routine lines
   bury the ones that need a look, so it asks for [Summary]: routine lines are
   left out and the closing count line, failures and Skills kept for operator
   review are still printed. *)
type init_report = Every_line | Summary

(* [rel] keys the embedded tree and [dest_rel] names where it lands. They are
   the same string for every asset but the fresh-install roster, which is
   authored under [keepers-default/] and seeds as [keepers/]. *)
let seed_one ~report ~target_root ~force tally (rel, dest_rel) =
  match Embedded_config.read rel with
  | None ->
    Printf.eprintf "init: missing embedded asset: %s\n" rel;
    { tally with failed = tally.failed + 1 }
  | Some content ->
    let dest = Filename.concat target_root dest_rel in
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

let seed ~report ~host_roster base_path force scope record_default =
  let base_path = Env_config.normalize_masc_base_path_input base_path in
  (* [init] seeds the explicitly requested workspace; runtime resolution may
     honor [MASC_CONFIG_DIR], but bootstrap materialization must not. *)
  let target_root =
    Config_dir_resolver.base_path_config_root
      ~cwd:(Config_dir_resolver.current_working_dir ())
      base_path
  in
  let result =
    if scope = Skills_only then { written = 0; skipped = 0; failed = 0 }
    else (
      Fs_compat.mkdir_p target_root;
      Fs_compat.mkdir_p (Filename.concat target_root Common.keepers_runtime_dirname);
      List.fold_left
        (seed_one ~report ~target_root ~force)
        { written = 0; skipped = 0; failed = 0 }
        (List.filter_map
           (fun rel ->
             if Common.seeds_into_fresh_config_root rel
             then Some (rel, rel)
             else if host_roster then
               Common.fresh_config_root_keeper_seed_target rel
               |> Option.map (fun dest_rel -> rel, dest_rel)
             else None)
           Embedded_config.file_list))
  in
  let skills = match scope with
    | Config_only | Account_mode_only -> { changed = 0; skill_failed = false }
    | All | Skills_only ->
      init_builtin_skills_reconcile ~report
        (Server_runtime_config_root_bootstrap.install_builtin_skills
           ~on_wait:print_skill_lock_wait ~base_path) in
  Printf.printf "init: %d written, %d skipped, %d failed, %d builtin Skill package(s) changed (root=%s)\n"
    result.written result.skipped result.failed skills.changed target_root;
  (* A seeded workspace is the one thing a later bare `masc` needs to know
     about, and until now nothing wrote it down: the operator had to re-supply
     --base-path or MASC_BASE_PATH on every command. Recorded on success only,
     and never fatal -- a workspace that seeded is worth more than a record of
     it.

     Off unless asked. `init` is what suites and scripts call to make a
     throwaway workspace, and a default recorded from one of those points the
     next process at a directory that is about to vanish. Only a person asks:
     the installer and `masc setup` on a terminal, and the setup journey. *)
  if record_default && result.failed = 0 && not skills.skill_failed then (
    match Env_config.record_default_base_path base_path with
    | Env_config.Recorded path ->
      Printf.printf "default workspace recorded: %s\n" path
    | Env_config.No_record_location ->
      Printf.printf
        "default workspace not recorded: no absolute XDG_CONFIG_HOME and no HOME are set; \
         pass --base-path to later commands\n"
    | Env_config.Record_failed { record; reason } ->
      Printf.printf
        "default workspace not recorded: could not write %s (%s); pass --base-path \
         to later commands\n"
        record reason
    | Env_config.Not_a_workspace { path } ->
      Printf.printf
        "default workspace not recorded: %s holds no .masc/config; pass --base-path \
         to later commands\n"
        path
    | Env_config.Refused_under_test ->
      (* Says so rather than staying silent: a suite that expected a default
         to exist should fail on the missing default, not on its absence
         being invisible. *)
      Printf.printf
        "default workspace not recorded: a test executable does not write the \
         operator's default\n");
  if result.failed > 0 || skills.skill_failed then 1 else 0

let init_cmd_exit_with ~report base_path force scope record_default single_user =
  let base_path = Env_config.normalize_masc_base_path_input base_path in
    (match Authz_workspace_setup.prepare ~base_path
             ~config_dir:(Env_config_core.masc_config_dir_opt ()) ~single_user with
     | Error reason -> Printf.eprintf "init: %s\n" reason; 1
     | Ok Existing_authorization ->
       prerr_endline "init: existing authorization state requires the workspace boot judgment; config and Keepers were preserved.";
       if scope = Account_mode_only then (print_endline "existing_authorization"; 0)
       else if scope = Skills_only then seed ~report ~host_roster:false base_path force scope record_default
       else 1
     | Ok (Single_user | Account_installation as mode) ->
       let host_roster = mode = Single_user in
       if scope = Account_mode_only then
         (print_endline (if host_roster then "single_user" else "account_installation"); 0)
       else (
         if not host_roster then
           prerr_endline (Authz_boot_mode_read.account_installation_line ~base_path);
         seed ~report ~host_roster base_path force scope record_default))

let init_cmd_exit = init_cmd_exit_with ~report:Every_line

let init_for_setup ~base_path ~record_default =
  let base_path = Env_config.normalize_masc_base_path_input base_path in
  match Authz_workspace_setup.for_single_user_setup ~base_path
          ~config_dir:(Env_config_core.masc_config_dir_opt ()) with
  | Error reason -> prerr_endline reason; 1
  | Ok () -> seed ~report:Summary ~host_roster:true base_path false All record_default

let init_cmd ~base_path =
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
  let single_user =
    Arg.(value & flag & info ["single-user"]
      ~doc:"Choose host-operated single-user mode for a new workspace. Existing accounts and their records cannot be downgraded.")
  in
  let init_scope =
    Arg.(value & vflag All [
      Account_mode_only, info ["account-mode-only"]
        ~doc:"Prepare only the initial mode and print single_user, account_installation or existing_authorization. Existing configuration is read without seeding assets.";
      Skills_only, info ["skills-only"]
        ~doc:"Install or update builtin Skills. A new workspace records its initial account mode; existing runtime settings are kept.";
      Config_only, info ["config-only"]
        ~doc:"Seed runtime config without publishing builtin Skill packages";
    ])
  in
  let doc =
    "Seed default .masc/config/ from binary-embedded assets. Writes runtime \
     settings, prompts, tool definitions, connector declarations and first-party \
     Skills in .masc/skills/. New workspaces request multi-account use. Choose \
     --single-user at first initialization to seed one host Keeper \
     -- it does not autoboot, so it waits until a model and a sandbox exist. \
     The same split the server makes when it creates a config root itself. \
     Existing config files are kept unless --force. Builtin Skill packages are \
     reconciled with this binary: missing ones are installed, unmodified recorded \
     ones are updated or, when no longer shipped, moved aside, and packages whose \
     files already match are recorded, with their permissions set to the \
     release's when only those differ. Server start only installs missing \
     packages and records matching ones; the rest waits for this command. \
     Operator edits and other packages without installation receipts are kept, \
     and each package's result is printed."
  in
  let info = Cmd.info "init" ~doc in
  Cmd.v info
    Term.(
      const init_cmd_exit $ base_path $ init_force $ init_scope
      $ init_record_default $ single_user)

let skills_refresh_exit base_path name apply expected_revision expected_bundle_revision export_to =
  let base_path = Env_config.normalize_masc_base_path_input base_path in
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
      | Some installed_revision, Some bundled_revision ->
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

let skills_refresh_cmd ~base_path =
  let name = Arg.(required & pos 0 (some string) None & info [] ~docv:"PACKAGE") in
  let apply = Arg.(value & flag & info [ "apply" ] ~doc:"Replace the reviewed package and retain its complete previous directory") in
  let expected = Arg.(value & opt (some string) None & info [ "expected-revision" ] ~docv:"SHA256"
    ~doc:"Reviewed whole-package revision; edits after inspection reject the update") in
  let expected_bundle = Arg.(value & opt (some string) None & info [ "expected-bundle-revision" ] ~docv:"SHA256"
    ~doc:"Reviewed bundled package revision; a different executable bundle rejects the update") in
  let export_to = Arg.(value & opt (some string) None & info [ "export-to" ] ~docv:"NEW_DIRECTORY"
    ~doc:"Export the bundled package to a new directory so its complete changes can be reviewed with diff") in
  Cmd.v (Cmd.info "skills-refresh" ~doc:"Inspect or explicitly replace one installed builtin Skill package")
    Term.(const skills_refresh_exit $ base_path $ name $ apply $ expected $ expected_bundle $ export_to)

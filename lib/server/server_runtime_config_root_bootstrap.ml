let project_root_from_executable () =
  let raw_exe = Sys.executable_name in
  let exe =
    if String.equal raw_exe ""
    then ""
    else (
      try Unix.realpath raw_exe with
      | Unix.Unix_error _ | Sys_error _ | Invalid_argument _ -> raw_exe)
  in
  if String.equal exe ""
  then None
  else (
    let rec walk_up dir =
      let parent = Filename.dirname dir in
      if String.equal parent dir
      then None
      else if String.equal (Filename.basename dir) "_build"
      then Some parent
      else walk_up parent
    in
    walk_up (Filename.dirname exe))
;;

let config_root_from_ancestor start_dir =
  let rec walk_up dir =
    let config_root = Filename.concat dir "config" in
    let runtime_config =
      Filename.concat config_root Config_dir_resolver.runtime_toml_filename
    in
    if Sys.file_exists runtime_config
    then Some config_root
    else (
      let parent = Filename.dirname dir in
      if String.equal parent dir then None else walk_up parent)
  in
  walk_up start_dir
;;

let versioned_config_root_candidates () =
  let cwd = Config_dir_resolver.current_working_dir () in
  let cwd_candidate = Filename.concat cwd "config" in
  let cwd_ancestor_candidate = config_root_from_ancestor cwd in
  let exe_candidate =
    match project_root_from_executable () with
    | Some root -> Some (Filename.concat root "config")
    | None -> None
  in
  [ Some cwd_candidate; cwd_ancestor_candidate; exe_candidate ]
  |> List.filter_map (fun x -> x)
  |> Json_util.dedupe_keep_order
  |> List.filter Fs_compat.is_directory
;;

(* Matches [Fs_compat_base_io.save_file_mode] (0o644) used by [Fs_compat.save_file]
   prior to atomic [rename_noreplace] staging; [publish_runtime_toml] keeps 0o600
   for account-workspace [runtime.toml] placements. *)
let seeded_config_file_mode = 0o644

(* Stage into a sibling temp file, apply [seeded_config_file_mode], and publish
   with [rename_noreplace] so concurrent bootstraps or operator edits are never
   overwritten or observed partially written. Per-file [fsync] is intentionally
   omitted here because fresh roots seed hundreds of distribution assets that
   are idempotently re-seeded on the next boot (and per-file fsync + parent
   sync added >5s to fresh startup); [publish_runtime_toml] retains explicit
   [fsync] and directory sync for single-file account-workspace placement.
   Returns [true] when published, [false] when an entry already existed at
   [path]. *)
let write_file_if_missing_atomic ~path content =
  if Sys.file_exists path
  then false
  else (
    Fs_compat.mkdir_p (Filename.dirname path);
    let staged, channel =
      Fs_compat.open_atomic_temp_file ~temp_dir:(Filename.dirname path) ()
    in
    Fun.protect
      ~finally:(fun () ->
        close_out_noerr channel;
        try Unix.unlink staged with
        | Unix.Unix_error _ -> ())
      (fun () ->
        let descriptor = Unix.descr_of_out_channel channel in
        Unix.fchmod descriptor seeded_config_file_mode;
        output_string channel content;
        flush channel;
        close_out channel;
        match Fs_compat.rename_noreplace staged path with
        | () -> true
        | exception Unix.Unix_error (Unix.EEXIST, _, _) -> false))
;;

let copy_file_if_missing ~src ~dst =
  if Sys.file_exists dst
  then ()
  else ignore (write_file_if_missing_atomic ~path:dst (Fs_compat.load_file src) : bool)
;;

let existing_directory = Fs_compat.is_directory

let rec copy_missing_tree_count ~src ~dst =
  if Sys.is_directory src
  then
    if Env_config_core.existing_file dst
    then (
      Log.Server.warn
        "config bootstrap: refusing to replace file with directory (%s -> %s)"
        src
        dst;
      0)
    else (
      Fs_compat.mkdir_p dst;
      Sys.readdir src
      |> Array.fold_left
           (fun count name ->
             count
             + copy_missing_tree_count
                 ~src:(Filename.concat src name)
                 ~dst:(Filename.concat dst name))
           0)
  else if Sys.file_exists dst
  then 0
  else if write_file_if_missing_atomic ~path:dst (Fs_compat.load_file src)
  then 1
  else 0
;;

let rec copy_missing_tree ~src ~dst =
  if Sys.is_directory src
  then (
    if Env_config_core.existing_file dst
    then
      Log.Server.warn
        "config bootstrap: refusing to replace file with directory (%s -> %s)"
        src
        dst
    else (
      Fs_compat.mkdir_p dst;
      Sys.readdir src
      |> Array.iter (fun name ->
        copy_missing_tree
          ~src:(Filename.concat src name)
          ~dst:(Filename.concat dst name))))
  else if Sys.file_exists dst
  then ()
  else copy_file_if_missing ~src ~dst
;;

let copy_missing_prompt_seed ~src_config_root ~dst_config_root =
  let src = Filename.concat src_config_root "prompts" in
  let dst = Filename.concat dst_config_root "prompts" in
  if Fs_compat.is_directory src
  then copy_missing_tree_count ~src ~dst
  else 0
;;

let config_bootstrap_mode () =
  match Sys.getenv_opt "MASC_CONFIG_BOOTSTRAP" |> Env_config_core.trim_opt with
  | None | Some ("auto" | "AUTO") -> `Auto
  | Some ("empty" | "EMPTY") -> `Empty
  | Some ("skip" | "SKIP") -> `Skip
  | Some raw ->
    (* A misspelled mode must not silently seed a config root: refuse to
       bootstrap (the [Skip] arm) and say so, instead of reading a typo
       like [emptyy] as [Auto]. *)
    Log.Server.error
      "MASC_CONFIG_BOOTSTRAP=%S is not a known bootstrap mode \
       (auto|empty|skip); refusing to seed the config root"
      raw;
    `Skip
;;

let ensure_config_root_scaffold config_root =
  Fs_compat.mkdir_p config_root;
  [ "prompts"; "keepers" ]
  |> List.iter (fun name -> Fs_compat.mkdir_p (Filename.concat config_root name))
;;

(* The roster a fresh root starts with, from [keepers-default/] on disk into
   [keepers/]. Separate from the loop below because the directory is the one
   config entry that does not keep its name. *)
let copy_missing_default_keeper_seed ~src ~dst =
  let src_dir = Filename.concat src Common.default_keepers_dirname in
  if existing_directory src_dir
  then
    Sys.readdir src_dir
    |> Array.to_list
    |> List.filter_map (fun name ->
      Common.fresh_config_root_keeper_seed_target
        (Filename.concat Common.default_keepers_dirname name)
      |> Option.map (fun target -> name, target))
    |> List.iter (fun (name, target) ->
      copy_file_if_missing
        ~src:(Filename.concat src_dir name)
        ~dst:(Filename.concat dst target))
;;

(* Explicit base-path workspaces should inherit shared config defaults
   without silently importing repo keeper manifests into the live root. *)
let copy_missing_config_root_seed ~src ~dst =
  Fs_compat.mkdir_p dst;
  Sys.readdir src
  |> Array.iter (fun name ->
    if Common.seeds_into_fresh_config_root name
    then
      copy_missing_tree
        ~src:(Filename.concat src name)
        ~dst:(Filename.concat dst name));
  Fs_compat.mkdir_p (Filename.concat dst Common.keepers_runtime_dirname);
  copy_missing_default_keeper_seed ~src ~dst
;;

(* Write the named embedded assets that [dst] does not already hold, and answer
   how many were written. Never overwrites: a file already on disk is the
   operator's, whichever caller asked. *)
let write_missing_embedded ~dst rels =
  List.fold_left
    (fun written rel ->
       let target = Filename.concat dst rel in
       if Sys.file_exists target
       then written
       else (
         match Embedded_config.read rel with
         | None -> written
         | Some content ->
           if write_file_if_missing_atomic ~path:target content
           then written + 1
           else written))
    0
    rels
;;

(* The binary embeds the repo's [config/] tree ([Embedded_config], built by
   ocaml-crunch), and a release install has no [config/] on disk beside it:
   [versioned_config_root_candidates] finds nothing, so before this fallback a
   fresh base path got a scaffold with no runtime.toml and startup died on "no
   runtime config path". Measured 2026-09-05 with the v0.31.0 binary run outside
   its repo. Same distribution/operator split as the filesystem seed above. *)
(* Like [write_missing_embedded] for assets whose destination name differs from
   their key in the embedded tree. *)
let write_missing_embedded_renamed ~dst pairs =
  List.fold_left
    (fun written (rel, target_rel) ->
       let target = Filename.concat dst target_rel in
       if Sys.file_exists target
       then written
       else (
         match Embedded_config.read rel with
         | None -> written
         | Some content ->
           if write_file_if_missing_atomic ~path:target content
           then written + 1
           else written))
    0
    pairs
;;

let seed_missing_from_embedded ~dst =
  Fs_compat.mkdir_p dst;
  let verbatim =
    Embedded_config.file_list
    |> List.filter Common.seeds_into_fresh_config_root
    |> write_missing_embedded ~dst
  in
  let roster =
    Embedded_config.file_list
    |> List.filter_map (fun rel ->
      Common.fresh_config_root_keeper_seed_target rel
      |> Option.map (fun target -> rel, target))
    |> write_missing_embedded_renamed ~dst
  in
  verbatim + roster
;;

(* An existing config root is operator-owned and is deliberately not refilled.
   runtime.toml is the exception, because its absence is not a preference: the
   server refuses to start without it. This only adds a source for hosts that
   have no repo to copy from. *)
let backfill_startup_required_from_embedded ~config_root =
  [ Config_dir_resolver.runtime_toml_filename ] |> write_missing_embedded ~dst:config_root
;;

type runtime_toml_placement =
  | Embedded_written
  | Existing_kept

type runtime_toml_placement_error =
  | Not_published of string
  | Not_synced of string

(* Owner only, as the stores of an account workspace are. *)
let runtime_toml_permissions = 0o600

let unix_failure error operation argument =
  Printf.sprintf "%s(%s): %s" operation argument (Unix.error_message error)
;;

(* [lstat]: a link whose target is gone is an entry too. *)
let entry_at path =
  match Unix.lstat path with
  | (_ : Unix.stats) -> Ok true
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok false
  | exception Unix.Unix_error (error, operation, argument) ->
    Error (unix_failure error operation argument)
;;

(* The file is staged beside [path], synced, and published by a rename that
   replaces nothing. [path] then holds the whole file or the entry that was
   there, and never a part of the file. *)
let publish_runtime_toml ~path content =
  let staged, channel =
    Fs_compat.open_atomic_temp_file ~temp_dir:(Filename.dirname path) ()
  in
  Fun.protect
    ~finally:(fun () ->
      close_out_noerr channel;
      (* Gone already when the rename published it. *)
      try Unix.unlink staged with
      | Unix.Unix_error _ -> ())
    (fun () ->
      let descriptor = Unix.descr_of_out_channel channel in
      (* Said here: the staging promises no mode, and the umask can take bits
         from the one it gives. *)
      Unix.fchmod descriptor runtime_toml_permissions;
      output_string channel content;
      flush channel;
      Unix.fsync descriptor;
      close_out channel;
      match Fs_compat.rename_noreplace staged path with
      | () -> Embedded_written
      | exception Unix.Unix_error (Unix.EEXIST, _, _) -> Existing_kept
      (* The rename names the staged file, which is removed before its
         failure is read. *)
      | exception Unix.Unix_error (error, operation, (_ : string)) ->
        raise (Unix.Unix_error (error, operation, path)))
;;

(* The directories on the way to [directory] that are not there, innermost
   first. *)
let rec absent_directories directory =
  match entry_at directory with
  | Error reason -> Error reason
  | Ok true -> Ok []
  | Ok false ->
    let above = Filename.dirname directory in
    if String.equal above directory
    then Ok []
    else Result.map (fun absent -> directory :: absent) (absent_directories above)
;;

(* Innermost first. One that holds an entry by now stays: it is not empty. *)
let remove_directories directories =
  List.iter
    (fun directory ->
      try Unix.rmdir directory with
      | Unix.Unix_error _ -> ())
    directories
;;

(* [Fs_compat.sync_file_and_parent_strict] syncs what the path names, opened
   for reading, and then the directory it is in. Given a directory it syncs
   the entries in it and its own entry. *)
let sync_directories directories placement =
  let rec sync = function
    | [] -> Ok placement
    | directory :: rest ->
      (match Fs_compat.sync_file_and_parent_strict directory with
       | Ok () -> sync rest
       | Error reason -> Error (Not_synced reason))
  in
  sync directories
;;

(* [masc auth bootstrap] names the path the account server reads and says
   what happened there. An entry at the path is kept without a write, so a
   directory the operator made read-only keeps its file. The directory of the
   path is synced either way: a run after one that could not sync it syncs it
   before it answers. *)
let place_embedded_runtime_toml ~path =
  let directory = Filename.dirname path in
  match entry_at path with
  | Error reason -> Error (Not_published reason)
  | Ok true -> sync_directories [ directory ] Existing_kept
  | Ok false ->
    (match Embedded_config.read Config_dir_resolver.runtime_toml_filename with
     | None -> Error (Not_published "this build embeds no runtime.toml")
     | Some content ->
       (match absent_directories directory with
        | Error reason -> Error (Not_published reason)
        | Ok absent ->
          let publish () =
            Fs_compat.mkdir_p directory;
            publish_runtime_toml ~path content
          in
          let not_published reason =
            remove_directories absent;
            Error (Not_published reason)
          in
          (match publish () with
           | exception Unix.Unix_error (error, operation, argument) ->
             not_published (unix_failure error operation argument)
           | exception Sys_error reason -> not_published reason
           | (Embedded_written | Existing_kept) as placement ->
             (* The directory of the path is the innermost one made, when
                any was. *)
             sync_directories
               (match absent with
                | [] -> [ directory ]
                | _ :: _ -> absent)
               placement)))
;;

let builtin_skills () =
  Embedded_skills.file_list
  |> List.filter_map (fun path ->
    match String.split_on_char '/' path with
    | [ package; "SKILL.md" ] -> Some package
    | [] | _ :: _ -> None)
  |> List.sort_uniq String.compare
  |> List.map (fun name ->
    let prefix = name ^ "/" in
    let files = Embedded_skills.file_list
      |> List.filter (String.starts_with ~prefix)
      |> List.map (fun path ->
        let content = match Embedded_skills.read path with
          | Some value -> value
          | None -> invalid_arg ("missing embedded Skill asset: " ^ path)
        in
        String.sub path (String.length prefix) (String.length path - String.length prefix), content)
    in
    match Builtin_skill_package.make ~name ~files with
    | Ok package -> package
    | Error reason -> invalid_arg reason)
;;

let install_builtin_skills ~on_wait ~base_path =
  Eio_guard.run_in_systhread ~label:"builtin-skill-install" (fun () ->
    Builtin_skill_package.install ~on_wait ~base_path (builtin_skills ()))
;;

let reconcile_builtin_skills_at_startup ~base_path =
  Eio_guard.run_in_systhread ~label:"builtin-skill-reconcile" (fun () ->
    Builtin_skill_package.reconcile_at_startup ~base_path (builtin_skills ()))
;;

type builtin_skill_log_level =
  | Unchanged
  | Changed
  | Needs_operator

let builtin_skill_log_level = function
  | Builtin_skill_package.Bundled { result = Ok Builtin_skill_package.Up_to_date; _ } ->
    Unchanged
  | Builtin_skill_package.Bundled
      { result =
          Ok
            ( Builtin_skill_package.Install_missing
            | Builtin_skill_package.Adopt_identical
            | Builtin_skill_package.Adopt_with_release_permissions
            | Builtin_skill_package.Replace_recorded _ )
      ; _
      }
  | Builtin_skill_package.Retired
      { result = Ok (Builtin_skill_package.Retire_recorded _); _ }
  | Builtin_skill_package.Interrupted
      { result =
          Ok
            ( Builtin_skill_package.Move_never_started
            | Builtin_skill_package.Move_completed
            | Builtin_skill_package.Move_finished _ )
      ; _
      }
  | Builtin_skill_package.Unfinished { result = Ok (); _ } -> Changed
  | Builtin_skill_package.Bundled
      { result =
          Ok
            ( Builtin_skill_package.Permissions_pending _
            | Builtin_skill_package.Replace_pending _
            | Builtin_skill_package.Keep_modified _
            | Builtin_skill_package.Keep_untracked_different _
            | Builtin_skill_package.Keep_uninspectable _ )
      ; _
      }
  | Builtin_skill_package.Retired
      { result =
          Ok
            ( Builtin_skill_package.Retire_pending _
            | Builtin_skill_package.Keep_retired_modified _
            | Builtin_skill_package.Keep_retired_uninspectable _ )
      ; _
      }
  | Builtin_skill_package.Bundled { result = Error _; _ }
  | Builtin_skill_package.Retired { result = Error _; _ }
  | Builtin_skill_package.Interrupted { result = Error _; _ }
  | Builtin_skill_package.Unfinished { result = Error _; _ } -> Needs_operator
;;

let builtin_skill_report_name = function
  | Builtin_skill_package.Bundled { name; _ }
  | Builtin_skill_package.Retired { name; _ }
  | Builtin_skill_package.Interrupted { name; _ } -> name
  | Builtin_skill_package.Unfinished { path; _ } -> path
;;

(* Startup reconciles on every root it bootstraps, fresh or existing, but only
   adds: a missing package is published and a tree that already equals this
   release gets its receipt. A replacement, a retirement or a permission change
   waits for [masc init], and each one is a warning line naming that command.
   A failure here never stops startup. *)
let log_builtin_skill_reconciliation ~base_path =
  match reconcile_builtin_skills_at_startup ~base_path with
  | Error error ->
    Log.Server.warn
      "builtin Skills were not reconciled: %s"
      (Builtin_skill_package.error_message error)
  | Ok (Builtin_skill_package.Busy { lock }) ->
    Log.Server.warn
      "builtin Skills were not reconciled: another Skill installation holds %s; the next start reconciles them"
      lock
  | Ok (Builtin_skill_package.Reconciled reports) ->
    let unchanged =
      List.filter_map
        (fun report ->
           match builtin_skill_log_level report with
           | Unchanged -> Some (builtin_skill_report_name report)
           | Changed | Needs_operator -> None)
        reports
    in
    if unchanged <> []
    then
      Log.Server.info
        "builtin Skills up to date: %s"
        (String.concat ", " unchanged);
    List.iter
      (fun report ->
         match builtin_skill_log_level report with
         | Unchanged -> ()
         | Changed -> Log.Server.info "%s" (Builtin_skill_package.report_to_string report)
         | Needs_operator ->
           Log.Server.warn "%s" (Builtin_skill_package.report_to_string report))
      reports
;;

type config_root_bootstrap =
  | Config_dir_overridden
  | Bootstrap_skipped
  | Refill_existing_root
  | Existing_root_not_a_directory
  | Scaffold_empty_root
  | Seed_new_root

let base_path_config_root ~base_path =
  Config_dir_resolver.base_path_config_root
    ~cwd:(Config_dir_resolver.current_working_dir ())
    base_path
;;

(* A root this caller just created holds nothing but the runtime.toml lock, and
   is seeded as new; any other root that exists is the operator's. *)
let existing_root_or ~config_root ~created fresh =
  match Sys.is_directory config_root with
  | exception Sys_error (_ : string) -> fresh
  | false -> Existing_root_not_a_directory
  | true ->
    if created
       && Array.for_all
            (String.equal (Config_dir_resolver.runtime_toml_filename ^ ".lock"))
            (Sys.readdir config_root)
    then fresh
    else Refill_existing_root
;;

let config_root_bootstrap_in_mode ~mode ~config_root ~created =
  match Config_dir_resolver.current_env_config_dir_opt () with
  | Some (_ : string) -> Config_dir_overridden
  | None ->
    (match mode with
     | `Skip -> Bootstrap_skipped
     | `Empty -> existing_root_or ~config_root ~created Scaffold_empty_root
     | `Auto -> existing_root_or ~config_root ~created Seed_new_root)
;;

let config_root_bootstrap ~base_path ~created =
  config_root_bootstrap_in_mode
    ~mode:(config_bootstrap_mode ())
    ~config_root:(base_path_config_root ~base_path)
    ~created
;;

type missing_runtime_toml =
  | Written_at_boot
  | Left_missing of string

(* Both writers of a whole root copy runtime.toml, and a refill writes it from
   the embedded assets ([backfill_startup_required_from_embedded]). *)
let missing_runtime_toml_at_boot ~base_path =
  match config_root_bootstrap ~base_path ~created:false with
  | Refill_existing_root | Seed_new_root -> Written_at_boot
  | Config_dir_overridden ->
    Left_missing "MASC_CONFIG_DIR is set, and boot writes nothing into it"
  | Bootstrap_skipped -> Left_missing "MASC_CONFIG_BOOTSTRAP=skip"
  | Existing_root_not_a_directory ->
    Left_missing "the base-path config root is not a directory"
  | Scaffold_empty_root ->
    Left_missing "MASC_CONFIG_BOOTSTRAP=empty starts a new config root without one"
;;

let bootstrap_initial_config_root ~base_path ~created =
  let config_root = base_path_config_root ~base_path in
  let base_path = Env_config_core.normalize_masc_base_path_input base_path in
  let mode = config_bootstrap_mode () in
  let finish () =
    if mode = `Auto then log_builtin_skill_reconciliation ~base_path;
    Config_dir_resolver.reset ()
  in
  match config_root_bootstrap_in_mode ~mode ~config_root ~created with
  | Config_dir_overridden -> ()
  | Bootstrap_skipped ->
    Log.Server.info "config bootstrap skipped via MASC_CONFIG_BOOTSTRAP=skip";
    finish ()
  | Refill_existing_root ->
    ensure_config_root_scaffold config_root;
    let backfilled_prompts =
      match versioned_config_root_candidates () |> List.find_opt Sys.file_exists with
      | Some source ->
        copy_missing_prompt_seed ~src_config_root:source ~dst_config_root:config_root
      | None -> 0
    in
    (* Last resort for a root that exists but cannot start: no repo to copy
       from, so the required runtime configuration comes out of the binary. *)
    let backfilled_from_embedded =
      backfill_startup_required_from_embedded ~config_root
    in
    if backfilled_prompts > 0
    then
      Log.Server.info
        "backfilled %d missing prompt seed file(s) into base-path config root: %s"
        backfilled_prompts
        config_root;
    if backfilled_from_embedded > 0
    then
      Log.Server.info
        "backfilled %d startup-required config file(s) from binary-embedded assets into base-path config root: %s"
        backfilled_from_embedded
        config_root;
    if backfilled_prompts + backfilled_from_embedded > 0
    then Config_dir_resolver.reset ()
    else
      Log.Server.info
        "preserved existing base-path config root without refilling operator-owned entries: %s"
        config_root;
    finish ()
  | Existing_root_not_a_directory ->
    Log.Server.warn
      "base-path config root exists but is not a directory; skipping bootstrap: %s"
      config_root;
    finish ()
  | Scaffold_empty_root ->
    ensure_config_root_scaffold config_root;
    Log.Server.info
      "bootstrapped empty config root (MASC_CONFIG_BOOTSTRAP=empty): %s"
      config_root;
    finish ()
  | Seed_new_root ->
    let source_root =
      versioned_config_root_candidates () |> List.find_opt Sys.file_exists
    in
    (match source_root with
     | Some source ->
       copy_missing_config_root_seed ~src:source ~dst:config_root;
       Log.Server.info "bootstrapped base-path config root: %s <- %s" config_root source
     | None ->
       ensure_config_root_scaffold config_root;
       let seeded = seed_missing_from_embedded ~dst:config_root in
       if seeded > 0
       then
         Log.Server.info
           "bootstrapped base-path config root from binary-embedded assets (%d file(s)): %s"
           seeded
           config_root
       else
         Log.Server.warn
           "bootstrapped minimal base-path config root without versioned source \
            and no embedded assets: %s"
           config_root);
    finish ()
;;

let bootstrap_base_path_config_root ~base_path =
  bootstrap_initial_config_root ~base_path ~created:false
;;

let startup_config_resolution ~base_path =
  Config_dir_resolver.resolve_for_base_path ~base_path
;;

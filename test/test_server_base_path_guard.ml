open Alcotest

(* Workspace_root.resolve is pure: these observations name every input it reads,
   so no case depends on the machine's HOME, cwd or recorded default. *)
let observation ?flag ?cwd ?(recorded = Workspace_root.No_record)
    ?(workspaces = []) ?(links = []) () =
  { Workspace_root.flag
  ; cwd
  ; recorded
  ; is_folder = (fun dir -> List.mem dir workspaces)
  ; is_workspace = (fun dir -> List.mem dir workspaces)
  ; realpath = (fun path -> List.assoc_opt path links)
  }

let source_label = function
  | Ok root | Error (Workspace_root.Not_created root) ->
    Workspace_root.source_label root.Workspace_root.source
  | Error (Workspace_root.No_workspace _) -> "no_workspace"
  | Error (Workspace_root.Unanchored _) -> "unanchored"

let root_of = function
  | Ok root | Error (Workspace_root.Not_created root) -> root.Workspace_root.root
  | Error (Workspace_root.No_workspace _ | Workspace_root.Unanchored _) -> "(none)"

let resolves label ~source ~root observed =
  let resolved = Workspace_root.resolve observed in
  check string (label ^ ": source") source (source_label resolved);
  check string (label ^ ": root") root (root_of resolved)

let a_record = Workspace_root.Record { record = "/cfg/default-base-path"; path = "/recorded" }

let flag_wins_over_everything () =
  resolves "flag" ~source:"explicit_cli" ~root:"/from-flag"
    (observation ~flag:"/from-flag" ~cwd:"/ws"
       ~recorded:a_record ~workspaces:[ "/ws"; "/recorded" ] ())

(* Measured on 0.35.16: inside a workspace, `masc init`, `masc` and `masc start`
   exited 1 saying no base path was set, right after logging the cwd. *)
let a_workspace_cwd_wins_over_the_record () =
  resolves "cwd" ~source:"current_directory" ~root:"/ws"
    (observation ~cwd:"/ws" ~recorded:a_record ~workspaces:[ "/ws"; "/recorded" ] ())

let a_cwd_without_config_falls_to_the_record () =
  resolves "record" ~source:"persisted_default" ~root:"/recorded"
    (observation ~cwd:"/home/me" ~recorded:a_record ~workspaces:[ "/recorded" ] ())

let blank_named_values_count_as_absent () =
  resolves "blank" ~source:"current_directory" ~root:"/ws"
    (observation ~flag:"  " ~cwd:"/ws" ~workspaces:[ "/ws" ] ())

let a_stale_record_is_named_in_the_error () =
  match
    Workspace_root.resolve
      (observation ~cwd:"/elsewhere" ~recorded:a_record ~workspaces:[] ())
  with
  | Ok root | Error (Workspace_root.Not_created root) ->
    failf "a record without .masc/config resolved to %s" root.Workspace_root.root
  | Error (Workspace_root.Unanchored { requested; _ }) ->
    failf "an absolute cwd and record cannot be unanchored (%s)" requested
  | Error (Workspace_root.No_workspace { cwd; stale_record } as error) ->
    check (option string) "cwd" (Some "/elsewhere") cwd;
    check (option (pair string string)) "stale record"
      (Some ("/cfg/default-base-path", "/recorded")) stale_record;
    let message = Workspace_root.error_message error in
    check bool "message names the ignored record" true
      (String_util.contains_substring message "/recorded");
    check bool "message offers --base-path" true
      (String_util.contains_substring message "--base-path")

let a_relative_record_is_stale () =
  let relative = Workspace_root.Record { record = "/cfg/r"; path = "ws" } in
  check string "relative record" "no_workspace"
    (source_label
       (Workspace_root.resolve
          (observation ~recorded:relative ~workspaces:[ "ws" ] ())))

let named_roots_are_absolute_and_canonical () =
  resolves "relative flag" ~source:"explicit_cli" ~root:"/cwd/ws"
    (observation ~flag:"ws" ~cwd:"/cwd" ());
  resolves "flag naming .masc" ~source:"explicit_cli" ~root:"/cwd/ws"
    (observation ~flag:"/cwd/ws/.masc" ~cwd:"/cwd" ());
  resolves "linked flag" ~source:"explicit_cli" ~root:"/private/tmp/ws"
    (observation ~flag:"/tmp/ws" ~links:[ "/tmp/ws", "/private/tmp/ws" ] ())

(* Commands work beside [.masc], and the name of the install record is taken
   from the root, so one folder must not have two roots. *)
let one_folder_has_one_root () =
  resolves "a link to the .masc folder" ~source:"explicit_cli" ~root:"/ws"
    (observation ~flag:"/state" ~links:[ "/state", "/ws/.masc" ] ());
  resolves "a folder still to be made below a link" ~source:"explicit_cli"
    ~root:"/private/tmp/new/ws"
    (observation ~flag:"/tmp/new/ws" ~links:[ "/tmp", "/private/tmp" ] ())

(* Reported by review of #36447: with an unreadable cwd a relative flag used to
   come back as a relative root, although the interface promises an absolute one. *)
let a_relative_named_value_without_a_cwd_is_unanchored () =
  check string "relative flag" "unanchored"
    (source_label (Workspace_root.resolve (observation ~flag:"ws" ())));
  check string "absolute flag needs no cwd" "explicit_cli"
    (source_label (Workspace_root.resolve (observation ~flag:"/ws" ())));
  (match Sys.getenv_opt "HOME" with
   | Some home when String.trim home <> "" && not (Filename.is_relative (String.trim home)) ->
     check string "a bare tilde names HOME"
       (Env_config_core.normalize_masc_base_path_input (String.trim home))
       (root_of (Workspace_root.resolve (observation ~cwd:"/unrelated/cwd" ~flag:"~" ())));
     let expected = Filename.concat (String.trim home) "ws-tilde-check" in
     check string "tilde flag expands against HOME instead of cwd"
       expected
       (root_of (Workspace_root.resolve (observation ~cwd:"/unrelated/cwd" ~flag:"~/ws-tilde-check" ())))
   | Some _ | None -> ())

let with_temp_dir prefix f =
  let dir = Filename.temp_file prefix "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () -> f dir)

(* observe is the only reader of the process; its workspace test is the one a
   real directory decides. *)
let observe_requires_masc_config () =
  with_temp_dir "masc-workspace-root-" @@ fun dir ->
  let masc = Filename.concat dir ".masc" in
  Unix.mkdir masc 0o755;
  let observed = Workspace_root.observe ~flag:None () in
  check bool ".masc alone is not a workspace" false
    (observed.Workspace_root.is_workspace dir);
  Unix.mkdir (Filename.concat masc "config") 0o755;
  check bool ".masc/config is a workspace" true
    (observed.Workspace_root.is_workspace dir)

(* `masc login` made a workspace in a mistyped folder and said "ok". The judge
   tells a folder that is there from a name, and the name keeps its root. *)
let a_named_folder_has_to_be_there () =
  with_temp_dir "masc-workspace-root-" @@ fun dir ->
  let named = Filename.concat dir "ws" in
  let root = Filename.concat (Unix.realpath dir) "ws" in
  let not_there label =
    match Workspace_root.resolve_current ~flag:(Some named) with
    | Error (Workspace_root.Not_created workspace) ->
      check string label root workspace.Workspace_root.root
    | Ok _ | Error (Workspace_root.No_workspace _ | Workspace_root.Unanchored _) ->
      failf "%s: %s was taken for a folder that is there" label named
  in
  not_there "nothing has the name";
  close_out (open_out named);
  not_there "a file has the name";
  Sys.remove named;
  Unix.mkdir named 0o755;
  match Workspace_root.resolve_current ~flag:(Some named) with
  | Ok workspace -> check string "a folder has the name" root workspace.Workspace_root.root
  | Error error -> fail (Workspace_root.error_message error)

(* macOS shows its data volume under two names, and [realpath] keeps the one it
   is asked. This case runs where the volume is. *)
let the_macos_data_volume_adds_no_second_root () =
  let volume = "/System/Volumes/Data" in
  if not (Sys.file_exists volume) then skip ();
  with_temp_dir "masc-workspace-root-" @@ fun dir ->
  let dir = Unix.realpath dir in
  if not (Sys.file_exists (volume ^ dir)) then skip ();
  let named flag = root_of (Workspace_root.resolve_current ~flag:(Some flag)) in
  check string "the folder" dir (named (volume ^ dir));
  check string "a folder still to be made in it" (Filename.concat dir "new")
    (named (Filename.concat (volume ^ dir) "new"))

let test_canonicalize_existing_freezes_symlink_target () =
  with_temp_dir "masc-canonical-path-" @@ fun dir ->
  let target = Filename.concat dir "target" in
  let alias = Filename.concat dir "alias" in
  Unix.mkdir target 0o755;
  Unix.symlink target alias;
  Fun.protect
    ~finally:(fun () -> if Sys.file_exists alias then Sys.remove alias)
    (fun () ->
       match Server_base_path_guard.canonicalize_existing alias with
       | Ok canonical ->
         check string "canonical target" (Unix.realpath target) canonical
       | Error error ->
         fail
           (Server_base_path_guard.format_canonicalization_error error))

let test_canonicalize_existing_retains_failure () =
  with_temp_dir "masc-canonical-missing-" @@ fun dir ->
  let missing = Filename.concat dir "missing" in
  match Server_base_path_guard.canonicalize_existing missing with
  | Error { base_path; cause = _; backtrace = _ } ->
    check string "failed path" missing base_path
  | Ok canonical ->
    failf "missing BasePath unexpectedly resolved to %s" canonical

(* A server is often launched from a git worktree that is removed while it
   runs (#49545). Once it has entered its workspace, removing the launch
   directory leaves its working directory readable. *)
let test_enter_outlives_a_removed_launch_directory () =
  with_temp_dir "masc-enter-" @@ fun dir ->
  let original = Sys.getcwd () in
  Fun.protect ~finally:(fun () ->
    Sys.chdir original;
    Config_dir_resolver.pin_working_dir "";
    Config_dir_resolver.reset ()) @@ fun () ->
  let launch = Filename.concat dir "launch" in
  let workspace = Filename.concat dir "workspace" in
  Unix.mkdir launch 0o755;
  Unix.mkdir workspace 0o755;
  let workspace = Unix.realpath workspace in
  Sys.chdir launch;
  (match Server_base_path_guard.enter workspace with
   | Ok () -> ()
   | Error message -> fail message);
  Unix.rmdir launch;
  check string "working directory" workspace (Sys.getcwd ())

let test_enter_refuses_a_missing_workspace () =
  with_temp_dir "masc-enter-missing-" @@ fun dir ->
  let before = Sys.getcwd () in
  let missing = Filename.concat dir "missing" in
  (match Server_base_path_guard.enter missing with
   | Error (_ : string) -> ()
   | Ok () -> failf "entered the missing workspace %s" missing);
  check string "working directory unchanged" before (Sys.getcwd ())

let () =
  Alcotest.run "Server_base_path_guard"
    [ ( "workspace root order"
      , [ test_case "flag wins over everything" `Quick flag_wins_over_everything
        ; test_case "a workspace cwd wins over the record" `Quick
            a_workspace_cwd_wins_over_the_record
        ; test_case "a cwd without .masc/config falls to the record" `Quick
            a_cwd_without_config_falls_to_the_record
        ; test_case "blank named values count as absent" `Quick
            blank_named_values_count_as_absent
        ; test_case "a stale record is named in the error" `Quick
            a_stale_record_is_named_in_the_error
        ; test_case "a relative record is stale" `Quick a_relative_record_is_stale
        ; test_case "named roots are absolute and canonical" `Quick
            named_roots_are_absolute_and_canonical
        ; test_case "one folder has one root" `Quick one_folder_has_one_root
        ; test_case "a relative named value without a cwd is unanchored" `Quick
            a_relative_named_value_without_a_cwd_is_unanchored
        ; test_case "observe requires .masc/config" `Quick
            observe_requires_masc_config
        ; test_case "a named folder has to be there" `Quick
            a_named_folder_has_to_be_there
        ; test_case "the macOS data volume adds no second root" `Quick
            the_macos_data_volume_adds_no_second_root
        ] )
    ; ( "canonicalization"
      , [ test_case "existing symlink target is frozen" `Quick
            test_canonicalize_existing_freezes_symlink_target
        ; test_case "canonicalization failure is retained" `Quick
            test_canonicalize_existing_retains_failure
        ] )
    ; ( "working directory"
      , [ test_case "entering the workspace outlives a removed launch directory" `Quick
            test_enter_outlives_a_removed_launch_directory
        ; test_case "a missing workspace is refused and the directory kept" `Quick
            test_enter_refuses_a_missing_workspace
        ] )
    ]

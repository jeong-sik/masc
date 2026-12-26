(** Build identity for the running server process. *)

type t =
  { release_version : string
  ; binary_version : string
  ; repo_version : string option [@default None]
  ; commit : string option [@default None]
  ; commit_source : string option [@default None]
  ; binary_commit : string option [@default None]
  ; binary_commit_source : string option [@default None]
  ; source_fingerprint : string option [@default None]
  ; provenance_source : string [@default "absent"]
  ; executable_sha256 : string option [@default None]
  ; executable_provenance_path : string option [@default None]
  ; executable_provenance_sha256 : string option [@default None]
  ; binary_commit_unix_ts : float option [@default None]
  ; binary_commit_age_seconds : int option [@default None]
  ; repo_head_commit : string option [@default None]
  ; repo_head_commit_source : string option [@default None]
  ; repo_head_commit_unix_ts : float option [@default None]
  ; repo_head_commit_age_seconds : int option [@default None]
  ; executable_path : string [@default ""]
  ; executable_dir : string [@default ""]
  ; executable_in_worktree : bool [@default false]
  ; repo_root : string option [@default None]
  ; runtime_instance_id : string
  ; started_at : string
  ; uptime_seconds : int
  }
[@@deriving yojson { strict = false }]

let rec find_git_root dir =
  let git_marker = Filename.concat dir ".git" in
  if Sys.file_exists git_marker
  then Some dir
  else (
    let parent = Filename.dirname dir in
    if String.equal parent dir then None else find_git_root parent)
;;

let runtime_cwd () = Config_dir_resolver.current_working_dir ()

(** The path to try for the running binary, given what the process knows.

    A relative [argv0] is not relative to the current directory. POSIX says a
    name with no slash is looked up in [PATH], so joining "masc" to the cwd
    builds a path that does not exist -- ".../masc/masc" for a checkout named
    masc -- and every probe below then falls back to the cwd. That is not just
    a warning: {!pick_repo_candidates} exists to let the binary's own source
    tree outrank the cwd, and it cannot when the two are the same string.

    [Sys.executable_name] is what the runtime resolved at start-up, through
    _NSGetExecutablePath on macOS and /proc/self/exe on Linux, so it is the
    real binary even for a PATH launch. It is preferred, and joined to the cwd
    only when it carries a directory of its own.

    Pure -- exposed for unit testing. *)
let executable_candidate ~cwd ~executable_name ~argv0 =
  let cwd_relative name =
    (* Only a name that already carries a directory is cwd-relative. *)
    if Filename.is_relative name && String.contains name '/'
    then Some (Filename.concat cwd name)
    else if Filename.is_relative name
    then None
    else Some name
  in
  match cwd_relative executable_name with
  | Some path -> path
  | None ->
    (match cwd_relative argv0 with
     | Some path -> path
     | None ->
       (* Both are bare names resolved through PATH, which this cannot
          reproduce. Answer the name itself rather than a cwd-joined path
          that is certainly wrong. *)
       executable_name)
;;

let executable_path () =
  let cwd = runtime_cwd () in
  let argv0 = if Array.length Sys.argv > 0 then Sys.argv.(0) else cwd in
  let path =
    executable_candidate ~cwd ~executable_name:Sys.executable_name ~argv0
  in
  try Unix.realpath path with
  | exn -> (* cancel-guard-ok: Unix.realpath performs no Eio operation. *)
    Log.Identity.warn
      "build_identity: Unix.realpath failed for %s: %s"
      path
      (Printexc.to_string exn);
    path
;;

let executable_dir () = Filename.dirname (executable_path ())

let git_capture_output_result ~repo_root args =
  let argv = [ "git"; "-C"; repo_root ] @ args in
  match
    Process_eio.run_argv_with_status argv
  with
  | Unix.WEXITED 0, output -> Ok output
  | ((Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) as status), _ ->
    Error status
;;

let git_capture_output ~repo_root args =
  match git_capture_output_result ~repo_root args with
  | Ok output -> Some output
  | Error _ -> None
;;

let git_probe_from_root repo_root =
  let output =
    try git_capture_output ~repo_root [ "rev-parse"; "--short"; "HEAD" ] with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | Sys_error msg ->
      Log.Identity.warn "git_probe_from_root read failed: %s" msg;
      None
    | Unix.Unix_error (code, fn, arg) ->
      Log.Identity.warn
        "git_probe_from_root unix error: %s (%s %s)"
        (Unix.error_message code)
        fn
        arg;
      None
    | exn ->
      Log.Identity.warn "git_probe_from_root unexpected: %s" (Printexc.to_string exn);
      None
  in
  Option.bind output String_util.trim_nonempty
;;

let observe_probe_failure ~site exn =
  match exn with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
    Otel_metric_store.inc_counter
      Otel_metric_store.metric_build_identity_probe_failures
      ~labels:[ "site", site ]
      ();
    Log.Identity.warn "build_identity %s failed: %s" site (Printexc.to_string exn)
;;

(** Pick the ordered list of directories to probe for a git repo,
    executable_dir first so the binary's own source tree wins over
    whatever cwd the user started the process from.

    Rationale: running the binary from inside another repository
    (`cd <other-repo> && <masc>/_build/.../main_eio.exe`) used to report
    that repository's git HEAD instead of masc's because the old
    implementation sorted candidates with [List.sort_uniq String.compare]
    and cwd happened to sort first alphabetically.

    Pure — exposed for unit testing. *)
let pick_repo_candidates ~exe_dir ~cwd =
  if String.equal exe_dir cwd then [ exe_dir ] else [ exe_dir; cwd ]
;;

let probe_git_commit candidates =
  candidates |> List.find_map (fun dir ->
    match find_git_root dir with
    | Some root -> git_probe_from_root root
    | None -> None)
;;

let probe_repo_root candidates = List.find_map find_git_root candidates
;;

let parse_dune_project_version raw =
  raw
  |> String.split_on_char '\n'
  |> List.find_map (fun line ->
    let line = String.trim line in
    let prefix = "(version " in
    if String.starts_with ~prefix line && String.ends_with ~suffix:")" line
    then
      String.sub
        line
        (String.length prefix)
        (String.length line - String.length prefix - String.length ")")
      |> String_util.trim_nonempty
    else None)
;;

let read_file path =
  try
    let ic = open_in path in
    Fun.protect
      ~finally:(fun () -> close_in_noerr ic)
      (fun () -> really_input_string ic (in_channel_length ic))
    |> fun contents -> Some contents
  with
  | Sys_error _ -> None
  | exn -> (* cancel-guard-ok: In_channel and Fun.protect perform no Eio operation *)
    Log.Identity.warn "build_identity read_file %s failed: %s" path (Printexc.to_string exn);
    None
;;

let probe_repo_version repo_root =
  let dune_project = Filename.concat repo_root "dune-project" in
  Option.bind (read_file dune_project) parse_dune_project_version
;;

let decimal_digits_only s =
  String.length s > 0 && String.for_all (fun c -> c >= '0' && c <= '9') s
;;

(* 2100-01-01T00:00:00Z.  This keeps obviously corrupt/far-future git
   output out of /health while leaving enough workspace for normal source history
   and reproducible-build timestamps. *)
let max_reasonable_commit_unix_ts = 4_102_444_800L

let parse_commit_unix_ts_output raw =
  match String_util.trim_nonempty raw with
  | None -> None
  | Some s when not (decimal_digits_only s) -> None
  | Some s ->
    (match Int64.of_string_opt s with
     | Some ts
       when Int64.compare ts 0L >= 0
            && Int64.compare ts max_reasonable_commit_unix_ts <= 0 ->
       Some (Int64.to_float ts)
     | _ -> None)
;;

(** Observe a runtime checkout commit's timestamp. The embedded binary's
    timestamp comes from its build stamp instead. Missing repositories,
    failed Git commands and invalid timestamp output remain [None]. *)
let probe_commit_unix_ts_from_candidates candidates commit_hash_opt =
  match commit_hash_opt with
  | None -> None
  | Some commit_hash ->
    let repo_roots =
      candidates |> List.filter_map find_git_root
      |> List.fold_left
           (fun roots repo_root ->
              if List.exists (String.equal repo_root) roots
              then roots
              else repo_root :: roots)
           []
      |> List.rev
    in
    let probe_one repo_root =
      let raw_opt =
        try
          match
            git_capture_output_result
              ~repo_root
              [ "log"; "-1"; "--format=%ct"; commit_hash ]
          with
          | Ok raw -> Some raw
          | Error status ->
            observe_probe_failure
              ~site:"commit_ts_git_status"
              (Failure
                 (Printf.sprintf
                    "git log failed with %s"
                    (Process_exit_text.short status)));
            None
        with
        | exn -> (* cancel-guard-ok: the git capture is a Unix process call, no Eio operation *)
          observe_probe_failure ~site:"commit_ts_git_capture" exn;
          None
      in
      match raw_opt with
      | None -> None
      | Some raw ->
        (match parse_commit_unix_ts_output raw with
         | Some ts -> Some ts
         | None ->
           observe_probe_failure
             ~site:"commit_ts_parse"
             (Failure (Printf.sprintf "invalid commit timestamp output %S" raw));
           None)
    in
    List.find_map probe_one repo_roots
;;

let probe_commit_unix_ts commit =
  probe_commit_unix_ts_from_candidates
    (pick_repo_candidates ~exe_dir:(executable_dir ()) ~cwd:(runtime_cwd ()))
    commit
;;

type commit_resolution =
  { commit : string option
  ; commit_source : string option
  ; binary_commit : string option
  ; binary_commit_source : string option
  ; repo_head_commit : string option
  ; repo_head_commit_source : string option
  }

let embedded_commit_source = "embedded"
let runtime_repo_head_source = "runtime_repo_head"

let resolve_commit_details ~embedded ~probe =
  (* The binary's own testimony wins: the embedded hash is stamped by the
     build rule from the checkout being compiled, while the repo-head probe
     describes the source tree next to the process, which moves
     independently of the binary. *)
  let binary_commit, binary_commit_source =
    match Option.bind embedded String_util.trim_nonempty with
    | Some commit -> Some commit, Some embedded_commit_source
    | None -> None, None
  in
  let repo_head_commit = probe () in
  let commit, commit_source =
    match binary_commit, repo_head_commit with
    | Some commit, _ -> Some commit, binary_commit_source
    | None, Some commit -> Some commit, Some runtime_repo_head_source
    | None, None -> None, None
  in
  { commit
  ; commit_source
  ; binary_commit
  ; binary_commit_source
  ; repo_head_commit
  ; repo_head_commit_source = Option.map (fun _ -> runtime_repo_head_source) repo_head_commit
  }
;;

let age_seconds ~now ts_opt =
  match ts_opt with
  | None -> None
  | Some ts ->
    let age = now -. ts in
    if Float.is_finite age then Some (max 0 (int_of_float age)) else None
;;

let started_at_unix = Unix.gettimeofday ()
let started_at_iso = Masc_domain.iso8601_of_unix_seconds started_at_unix
let runtime_instance_id = Random_id.uuid_v7 ()
let resolved_executable_path = executable_path ()
let resolved_executable_dir = Filename.dirname resolved_executable_path
let runtime_repository_candidates =
  pick_repo_candidates ~exe_dir:resolved_executable_dir ~cwd:(runtime_cwd ())
;;

(* Worktrees live under <repo>/.worktrees/ by workspace convention;
   an executable resolved from inside one is
   a working tree's build serving live traffic, which operators repeatedly
   mistook for the root binary (2026-08-27: two restarts in one evening kept
   an old-generation worktree exe on the live port). Path convention is the
   SSOT here — there is no git probe that answers "was this exe built from a
   worktree" after the fact. *)
let path_is_in_worktree path =
  let marker = Filename.dir_sep ^ ".worktrees" ^ Filename.dir_sep in
  String_util.contains_substring path marker
;;

let resolved_executable_in_worktree = path_is_in_worktree resolved_executable_path

let embedded_commit =
  Option.bind Build_commit_generated.commit String_util.trim_nonempty
;;

let binary_commit_unix_ts =
  Option.bind Build_commit_generated.commit_unix_ts (fun timestamp ->
    if Int64.compare timestamp 0L >= 0
       && Int64.compare timestamp max_reasonable_commit_unix_ts <= 0
    then Some (Int64.to_float timestamp)
    else None)
;;

type runtime_repository_observation =
  { commits : commit_resolution
  ; repo_head_unix_ts : float option
  }

let runtime_repository_observation : runtime_repository_observation option Atomic.t =
  Atomic.make None
;;

(* Process_eio may yield, and current() also supports synchronous callers.
   Compute outside any lock and publish only a completed immutable snapshot.
   A cancelled observation leaves the cache uninitialized. Concurrent first
   readers may observe independently; every reader returns the published winner. *)
let rec observe_runtime_repository () =
  match Atomic.get runtime_repository_observation with
  | Some observation -> observation
  | None ->
    let commits =
      resolve_commit_details
        ~embedded:embedded_commit
        ~probe:(fun () -> probe_git_commit runtime_repository_candidates)
    in
    let repo_head_unix_ts =
      probe_commit_unix_ts_from_candidates runtime_repository_candidates commits.repo_head_commit
    in
    let observation = { commits; repo_head_unix_ts } in
    if Atomic.compare_and_set runtime_repository_observation None (Some observation)
    then observation
    else observe_runtime_repository ()
;;

type source_root_invalid_reason =
  | Source_root_unreadable
  | Source_root_not_canonical
  | Source_root_not_directory
  | Source_root_owner_differs
  | Source_root_device_differs
  | Source_root_inode_differs

type launch_source_root_state =
  | Unbound
  | Bound_valid of string
  | Bound_invalid of source_root_invalid_reason

type dashboard_asset_invalid_reason =
  | Dashboard_source_root_invalid of source_root_invalid_reason
  | Dashboard_snapshot_unreadable
  | Dashboard_snapshot_not_canonical
  | Dashboard_snapshot_metadata_differs
  | Dashboard_asset_metadata_differs

type dashboard_asset_resolution =
  | Dashboard_assets_unbound
  | Dashboard_assets_invalid of dashboard_asset_invalid_reason
  | Dashboard_assets_unavailable
  | Dashboard_asset_not_manifested
  | Dashboard_asset_bound of
      { path : string
      ; launch_source_root : string
      ; launch_source_device : int
      ; launch_source_inode : int
      ; expected_size : int
      ; expected_sha256 : string
      ; snapshot_root : string
      ; snapshot_device : int
      ; snapshot_inode : int
      }


let sha256_channel ic =
  let buffer = Bytes.create Sys.io_buffer_size in
  let rec loop context =
    match input ic buffer 0 (Bytes.length buffer) with
    | 0 -> Agent_core_sha256.(get context |> to_hex)
    | count -> Agent_core_sha256.feed_bytes context ~off:0 ~len:count buffer |> loop
  in
  loop Agent_core_sha256.empty
;;

(* The hash of the binary that is running, read from its own path.

   Not the same claim as the launcher's. run-local.sh rebuilds, hashes the
   link result, and refuses to exec if anything moved between the two -- its
   number says "this is the binary that build produced". This one says only
   "this is the binary answering you". Both are worth having and they must
   not arrive under one name, which is what [provenance_source] is for.

   Failure is absence, not a guess: an unreadable executable leaves the field
   out rather than reporting a hash of nothing. *)
(* Memoised per path, because [current ()] is called on every render frame and
   the executable does not change under a running process. Hashing a 60 MB
   binary each frame put the TUI at 88% of a core, all of it in
   sha256_do_chunk. *)
let self_observed_cache : (string * string option) option Atomic.t =
  Atomic.make None
;;

let self_observed_executable_sha256_uncached path =
  match open_in_bin path with
  | exception Sys_error _ -> None
  | ic ->
    Fun.protect ~finally:(fun () -> close_in_noerr ic) (fun () ->
      match sha256_channel ic with
      | digest -> Some digest
      | exception Sys_error _ -> None)
;;

let self_observed_executable_sha256 path =
  match Atomic.get self_observed_cache with
  | Some (cached_path, digest) when String.equal cached_path path -> digest
  | _ ->
    let digest = self_observed_executable_sha256_uncached path in
    Atomic.set self_observed_cache (Some (path, digest));
    digest
;;

let validate_source_root_identity (source_root : Executable_provenance.directory) =
  try
    let canonical = Unix.realpath source_root.path in
    let stat = Unix.stat canonical in
    if not (String.equal canonical source_root.path)
    then Bound_invalid Source_root_not_canonical
    else if stat.st_kind <> Unix.S_DIR
    then Bound_invalid Source_root_not_directory
    else if stat.st_uid <> Unix.geteuid ()
    then Bound_invalid Source_root_owner_differs
    else if stat.st_dev <> source_root.device
    then Bound_invalid Source_root_device_differs
    else if stat.st_ino <> source_root.inode
    then Bound_invalid Source_root_inode_differs
    else Bound_valid source_root.path
  with
  | Sys_error _ | Unix.Unix_error _ -> Bound_invalid Source_root_unreadable
;;

let validate_dashboard_snapshot_identity (snapshot : Executable_provenance.directory) =
  try
    let canonical = Unix.realpath snapshot.path in
    let stat = Unix.stat canonical in
    if not (String.equal canonical snapshot.path)
    then Error Dashboard_snapshot_not_canonical
    else if stat.st_kind <> Unix.S_DIR
            || stat.st_uid <> Unix.geteuid ()
            || stat.st_perm <> 0o700
            || stat.st_dev <> snapshot.device
            || stat.st_ino <> snapshot.inode
    then Error Dashboard_snapshot_metadata_differs
    else Ok canonical
  with
  | Sys_error _ | Unix.Unix_error _ -> Error Dashboard_snapshot_unreadable
;;

let source_root_is_valid source_root =
  let refused reason = Error ("executable provenance source root " ^ reason) in
  match validate_source_root_identity source_root with
  | Bound_valid _ -> Ok ()
  | Unbound -> refused "is unbound"
  | Bound_invalid Source_root_unreadable -> refused "is unreadable"
  | Bound_invalid Source_root_not_canonical -> refused "is not canonical"
  | Bound_invalid Source_root_not_directory -> refused "is not a directory"
  | Bound_invalid Source_root_owner_differs -> refused "owner differs"
  | Bound_invalid Source_root_device_differs -> refused "device differs"
  | Bound_invalid Source_root_inode_differs -> refused "inode differs"
;;

let dashboard_snapshot_is_valid : Executable_provenance.dashboard option -> _ = function
  | None -> Ok ()
  | Some { snapshot; _ } ->
    (match validate_dashboard_snapshot_identity snapshot with
     | Ok _ -> Ok ()
     | Error _ -> Error "executable provenance dashboard snapshot differs")
;;

(* The bytes of the sidecar, from a descriptor that is checked to be the file
   the launcher named. *)
let read_sidecar ~path ~sha256 ~device ~inode =
  try
    let ic = open_in_bin path in
    Fun.protect
      ~finally:(fun () -> close_in_noerr ic)
      (fun () ->
         let stat = Unix.fstat (Unix.descr_of_in_channel ic) in
         if stat.st_kind <> Unix.S_REG
            || stat.st_uid <> Unix.geteuid ()
            || stat.st_perm <> 0o400
            || stat.st_nlink <> 1
            || stat.st_dev <> device
            || stat.st_ino <> inode
         then Error "executable provenance sidecar metadata differs"
         else
           let raw = really_input_string ic (in_channel_length ic) in
           if String.equal (Agent_core_sha256.hex raw) sha256
           then Ok raw
           else Error "executable provenance sidecar digest differs")
  with
  | Sys_error _ | Unix.Unix_error _ -> Error "executable provenance sidecar is unreadable"
;;

let validate_executable_provenance_binding
      ~path
      ~expected_sidecar_sha256
      ~expected_sidecar_device
      ~expected_sidecar_inode
      ~binary_commit
      ~executable
  =
  let open Result.Syntax in
  if Filename.is_relative path
  then Error "executable provenance path is not absolute"
  else if not (String_util.is_lowercase_sha256_hex expected_sidecar_sha256)
  then Error "executable provenance sidecar digest is invalid"
  else
    let* raw =
      read_sidecar
        ~path
        ~sha256:expected_sidecar_sha256
        ~device:expected_sidecar_device
        ~inode:expected_sidecar_inode
    in
    let* provenance = Executable_provenance.parse ~binary_commit ~executable raw in
    let* () = source_root_is_valid provenance.source_root in
    let+ () = dashboard_snapshot_is_valid provenance.dashboard in
    provenance
;;

module String_map = Map.Make (String)

type bound_executable_provenance =
  { path : string
  ; sidecar_sha256 : string
  ; provenance : Executable_provenance.t
  ; dashboard_asset_index : Executable_provenance.asset String_map.t
  }

let executable_provenance_binding : bound_executable_provenance option Atomic.t =
  Atomic.make None
;;

let dashboard_asset_index (provenance : Executable_provenance.t) =
  match provenance.dashboard with
  | None -> String_map.empty
  | Some dashboard ->
    List.fold_left
      (fun index (asset : Executable_provenance.asset) ->
         String_map.add asset.relative_path asset index)
      String_map.empty
      dashboard.files
;;

let bind_executable_provenance ~path ~sha256 ~device ~inode =
  let open Result.Syntax in
  let* binary_commit =
    match embedded_commit with
    | Some value -> Ok value
    | None -> Error "running executable has no embedded commit"
  in
  let* executable =
    try
      let ic = open_in_bin resolved_executable_path in
      Fun.protect
        ~finally:(fun () -> close_in_noerr ic)
        (fun () ->
          let stat = Unix.fstat (Unix.descr_of_in_channel ic) in
          if stat.st_kind <> Unix.S_REG
             || stat.st_uid <> Unix.geteuid ()
             || stat.st_perm <> 0o500
             || stat.st_nlink <> 1
          then Error "running executable metadata differs"
          else
            Ok
              ({ sha256 = sha256_channel ic; device = stat.st_dev; inode = stat.st_ino }
               : Executable_provenance.executable))
    with
    | Sys_error _ | Unix.Unix_error _ ->
      Error "running executable cannot be inspected"
  in
  let* provenance =
    validate_executable_provenance_binding
      ~path
      ~expected_sidecar_sha256:sha256
      ~expected_sidecar_device:device
      ~expected_sidecar_inode:inode
      ~binary_commit
      ~executable
  in
  let dashboard_asset_index = dashboard_asset_index provenance in
  let binding = { path; sidecar_sha256 = sha256; provenance; dashboard_asset_index } in
  let rec publish () =
    match Atomic.get executable_provenance_binding with
    | Some existing when existing = binding -> Ok ()
    | Some _ -> Error "executable provenance was already bound to another identity"
    | None ->
      if Atomic.compare_and_set executable_provenance_binding None (Some binding)
      then Ok ()
      else publish ()
  in
  publish ()
;;

let resolved_repo_root = probe_repo_root runtime_repository_candidates

let launch_source_root_state () =
  match Atomic.get executable_provenance_binding with
  | None -> Unbound
  | Some binding -> validate_source_root_identity binding.provenance.source_root
;;

let repo_root () =
  match launch_source_root_state () with
  | Unbound -> resolved_repo_root
  | Bound_valid source_root -> Some source_root
  | Bound_invalid _ -> None
;;

(* A file of the snapshot is named by its digest. *)
let bound_asset
      ~(source_root : Executable_provenance.directory)
      ~(snapshot : Executable_provenance.directory)
      ~snapshot_root
      (asset : Executable_provenance.asset)
  =
  let path = Filename.concat snapshot_root asset.sha256 in
  match Unix.lstat path with
  | exception (Sys_error _ | Unix.Unix_error _) ->
    Dashboard_assets_invalid Dashboard_asset_metadata_differs
  | stat
    when stat.st_kind <> Unix.S_REG
         || stat.st_uid <> Unix.geteuid ()
         || stat.st_perm <> 0o600
         || stat.st_nlink <> 1
         || stat.st_size <> asset.size ->
    Dashboard_assets_invalid Dashboard_asset_metadata_differs
  | _ ->
    Dashboard_asset_bound
      { path
      ; launch_source_root = source_root.path
      ; launch_source_device = source_root.device
      ; launch_source_inode = source_root.inode
      ; expected_size = asset.size
      ; expected_sha256 = asset.sha256
      ; snapshot_root
      ; snapshot_device = snapshot.device
      ; snapshot_inode = snapshot.inode
      }
;;

let resolve_dashboard_asset_in_binding { provenance; dashboard_asset_index; _ } relative_path =
  let source_root = provenance.source_root in
  match validate_source_root_identity source_root, provenance.dashboard with
  | Unbound, _ -> Dashboard_assets_unbound
  | Bound_invalid reason, _ ->
    Dashboard_assets_invalid (Dashboard_source_root_invalid reason)
  | Bound_valid _, None -> Dashboard_assets_unavailable
  | Bound_valid _, Some { snapshot; _ } ->
    (match
       ( validate_dashboard_snapshot_identity snapshot
       , String_map.find_opt relative_path dashboard_asset_index )
     with
     | Error reason, _ -> Dashboard_assets_invalid reason
     | Ok _, None -> Dashboard_asset_not_manifested
     | Ok snapshot_root, Some asset ->
       bound_asset ~source_root ~snapshot ~snapshot_root asset)
;;

let resolve_dashboard_asset relative_path =
  match Atomic.get executable_provenance_binding with
  | None -> Dashboard_assets_unbound
  | Some binding -> resolve_dashboard_asset_in_binding binding relative_path
;;

let dashboard_manifest_identity () =
  match Atomic.get executable_provenance_binding with
  | None -> None
  | Some binding -> binding.provenance.dashboard
;;


let embedded_commit_age_seconds ~now = age_seconds ~now binary_commit_unix_ts

let current () =
  let observation = observe_runtime_repository () in
  let commit_resolution = observation.commits in
  let now = Unix.gettimeofday () in
  let provenance_binding = Atomic.get executable_provenance_binding in
  let active_repo_root = repo_root () in
  let repo_version = Option.bind active_repo_root probe_repo_version in
  let repo_head_commit, repo_head_commit_source, repo_head_commit_unix_ts =
    match provenance_binding with
    | Some binding ->
      ( Some binding.provenance.binary_commit
      , Some runtime_repo_head_source
      , binary_commit_unix_ts )
    | None ->
      ( commit_resolution.repo_head_commit
      , commit_resolution.repo_head_commit_source
      , observation.repo_head_unix_ts )
  in
  { release_version = Build_version.current
  ; binary_version = Build_version.current
  ; repo_version
  ; commit = commit_resolution.commit
  ; commit_source = commit_resolution.commit_source
  ; binary_commit = commit_resolution.binary_commit
  ; binary_commit_source = commit_resolution.binary_commit_source
  ; source_fingerprint =
      Option.map
        (fun binding -> binding.provenance.build_input_fingerprint)
        provenance_binding
  ; provenance_source =
      (match provenance_binding with
       | Some _ -> "launcher_verified"
       | None -> "self_observed")
  ; executable_sha256 =
      (match provenance_binding with
       | Some binding -> Some binding.provenance.executable.sha256
       | None -> self_observed_executable_sha256 resolved_executable_path)
  ; executable_provenance_path = Option.map (fun binding -> binding.path) provenance_binding
  ; executable_provenance_sha256 =
      Option.map (fun binding -> binding.sidecar_sha256) provenance_binding
  ; binary_commit_unix_ts
  ; binary_commit_age_seconds = embedded_commit_age_seconds ~now
  ; repo_head_commit
  ; repo_head_commit_source
  ; repo_head_commit_unix_ts
  ; repo_head_commit_age_seconds = age_seconds ~now repo_head_commit_unix_ts
  ; executable_path = resolved_executable_path
  ; executable_dir = resolved_executable_dir
  ; executable_in_worktree = resolved_executable_in_worktree
  ; repo_root = active_repo_root
  ; runtime_instance_id
  ; started_at = started_at_iso
  ; uptime_seconds = max 0 (int_of_float (now -. started_at_unix))
  }
;;

module For_testing = struct
  let validate_executable_provenance_binding = validate_executable_provenance_binding
  let observe_probe_failure = observe_probe_failure
  let probe_commit_unix_ts = probe_commit_unix_ts
  let runtime_cwd = runtime_cwd
  let resolve_dashboard_asset provenance relative_path =
    resolve_dashboard_asset_in_binding
      { path = "<test>"
      ; sidecar_sha256 = ""
      ; provenance
      ; dashboard_asset_index = dashboard_asset_index provenance
      }
      relative_path
end

(* [to_yojson] is generated by [ppx_deriving_yojson] from the type definition. *)
